package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

func securityDB(t *testing.T) *store.Store {
	t.Helper()
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		t.Skip("set TEST_DATABASE_URL to an isolated PostgreSQL")
	}
	db, err := store.Open(raw)
	must(t, err)
	t.Cleanup(func() { db.DB.Close() })
	must(t, db.Migrate(context.Background()))
	return db
}
func persistentLogin(t *testing.T, f *fixture) map[string]any {
	t.Helper()
	var email string
	must(t, f.s.DB.QueryRow("SELECT email FROM users WHERE id=$1", f.owner).Scan(&email))
	return decode[map[string]any](t, f.request("POST", "/api/auth/login", map[string]any{"email": email, "password": "music-password-123", "persistent": true}, false, 200))
}
func TestPersistentSessionRefreshRevocationAndHashes(t *testing.T) {
	db := securityDB(t)
	f := setup(t, db)
	login := persistentLogin(t, f)
	token, refresh := login["token"].(string), login["refresh_token"].(string)
	if len(refresh) < 32 || refresh == token {
		t.Fatal("invalid independent refresh secret")
	}
	var digest string
	must(t, db.DB.QueryRow("SELECT refresh_digest FROM auth_sessions WHERE digest=$1", security.Digest(token)).Scan(&digest))
	if digest != security.Digest(refresh) || digest == refresh {
		t.Fatal("refresh secret stored cleartext")
	}
	_, err := db.DB.Exec("UPDATE auth_sessions SET expires_at=$1 WHERE digest=$2", time.Now().Add(-time.Minute), security.Digest(token))
	must(t, err)
	f.token = token
	f.request("GET", "/api/auth/me", nil, true, 401)
	refreshed := f.request("POST", "/api/auth/refresh", map[string]string{"refresh_token": refresh}, false, 200)
	if refreshed.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("credentials cacheable")
	}
	next := decode[map[string]any](t, refreshed)
	f.token = next["token"].(string)
	if f.token == token {
		t.Fatal("access token not rotated")
	}
	f.request("GET", "/api/auth/me", nil, true, 200)
	f.request("POST", "/api/auth/revoke", map[string]string{"refresh_token": refresh}, false, 200)
	f.request("GET", "/api/auth/me", nil, true, 401)
	f.request("POST", "/api/auth/refresh", map[string]string{"refresh_token": refresh}, false, 401)
	f.request("POST", "/api/auth/revoke", map[string]string{"refresh_token": refresh}, false, 200)
	logoutSession := persistentLogin(t, f)
	f.token = logoutSession["token"].(string)
	f.request("POST", "/api/auth/logout", nil, true, 200)
	f.request("POST", "/api/auth/refresh", map[string]string{"refresh_token": logoutSession["refresh_token"].(string)}, false, 401)
	another := persistentLogin(t, f)
	_, err = db.DB.Exec("UPDATE users SET disabled=true WHERE id=$1", f.owner)
	must(t, err)
	f.request("POST", "/api/auth/refresh", map[string]string{"refresh_token": another["refresh_token"].(string)}, false, 401)
}
func TestPasswordResetRevokesRefreshAndPrivilegePayloadsAreIgnored(t *testing.T) {
	db := securityDB(t)
	boss, user, junior := setup(t, db), setup(t, db), setup(t, db)
	_, err := db.DB.Exec("UPDATE users SET role='admin' WHERE id=$1", boss.owner)
	must(t, err)
	_, err = db.DB.Exec("UPDATE users SET role='junior_admin' WHERE id=$1", junior.owner)
	must(t, err)
	login := persistentLogin(t, user)
	boss.request("PUT", "/api/admin/users/"+user.owner+"/password", map[string]string{"password": "changed-password-for-fixture"}, true, 200)
	user.request("POST", "/api/auth/refresh", map[string]string{"refresh_token": login["refresh_token"].(string)}, false, 401)
	me := junior.request("GET", "/api/admin/users", nil, true, 200)
	if strings.Contains(me.Body.String(), boss.owner) || strings.Contains(me.Body.String(), `"email"`) || strings.Contains(me.Body.String(), `"settings"`) {
		t.Fatal("junior can enumerate private admin data")
	}
	newEmail := domain.ID() + "@example.com"
	account := decode[struct {
		User  domain.User `json:"user"`
		Token string      `json:"token"`
	}](t, user.request("POST", "/api/auth/register", map[string]any{"email": newEmail, "password": "new-fixture-password", "display_name": "Новый", "role": "admin", "disabled": false, "settings": map[string]any{"role": "admin"}}, false, 201))
	t.Cleanup(func() {
		_, err := db.DB.Exec("DELETE FROM users WHERE id=$1", account.User.ID)
		if err != nil {
			t.Error(err)
		}
	})
	if account.User.Role != "user" {
		t.Fatal("mass assignment privilege escalation")
	}
	var hash string
	must(t, db.DB.QueryRow("SELECT password_hash FROM users WHERE id=$1", account.User.ID).Scan(&hash))
	if !strings.HasPrefix(hash, "$argon2id$") || !security.PasswordMatches("new-fixture-password", hash) {
		t.Fatal("new passwords not Argon2id")
	}
	var raw map[string]any
	must(t, json.Unmarshal(me.Body.Bytes(), &raw))
}

func TestLoginRechecksAccountChangesAfterPasswordVerification(t *testing.T) {
	db := securityDB(t)
	for _, change := range []string{"email", "password", "block"} {
		t.Run(change, func(t *testing.T) {
			f := setup(t, db)
			var email string
			must(t, db.DB.QueryRow("SELECT email FROM users WHERE id=$1", f.owner).Scan(&email))
			tx, err := db.DB.Begin()
			must(t, err)
			defer tx.Rollback()
			var id string
			var blocker int
			must(t, tx.QueryRow("SELECT id,pg_backend_pid() FROM users WHERE id=$1 FOR UPDATE", f.owner).Scan(&id, &blocker))

			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			body, err := json.Marshal(map[string]any{"email": email, "password": "music-password-123", "persistent": true})
			must(t, err)
			req := httptest.NewRequest("POST", "/api/auth/login", bytes.NewReader(body)).WithContext(ctx)
			req.Header.Set("Content-Type", "application/json")
			done := make(chan *httptest.ResponseRecorder, 1)
			go func() {
				response := httptest.NewRecorder()
				f.handler.ServeHTTP(response, req)
				done <- response
			}()
			// Wait for the login's locking reread, not a guessed KDF duration.
			// Its initial nonlocking SELECT has already seen the old account.
			deadline := time.Now().Add(10 * time.Second)
			for {
				var waiting bool
				must(t, db.DB.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE $1=ANY(pg_blocking_pids(pid)))", blocker).Scan(&waiting))
				if waiting {
					break
				}
				select {
				case response := <-done:
					t.Fatalf("login returned before locking reread: %d", response.Code)
				default:
				}
				if time.Now().After(deadline) {
					t.Fatal("login did not reach locking reread")
				}
				time.Sleep(5 * time.Millisecond)
			}
			switch change {
			case "email":
				_, err = tx.Exec("UPDATE users SET email=$1 WHERE id=$2", domain.ID()+"@example.com", f.owner)
			case "password":
				hash, hashErr := security.PasswordHash("changed-while-login-waited")
				must(t, hashErr)
				_, err = tx.Exec("UPDATE users SET password_hash=$1 WHERE id=$2", hash, f.owner)
			case "block":
				_, err = tx.Exec("UPDATE users SET disabled=true WHERE id=$1", f.owner)
			}
			must(t, err)
			must(t, tx.Commit())
			select {
			case response := <-done:
				if response.Code != 401 {
					t.Fatalf("stale login accepted after %s change: %d", change, response.Code)
				}
			case <-ctx.Done():
				t.Fatal("login did not finish after account mutation")
			}
			var sessions int
			must(t, db.DB.QueryRow("SELECT count(*) FROM auth_sessions WHERE user_id=$1", f.owner).Scan(&sessions))
			if sessions != 1 {
				t.Fatalf("stale login created a session: got %d, want original 1", sessions)
			}
		})
	}
}
