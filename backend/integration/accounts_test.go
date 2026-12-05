package integration

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

func TestRolesConsentAndAdministration(t *testing.T) {
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		t.Skip("set TEST_DATABASE_URL to an isolated database")
	}
	db, err := store.Open(raw)
	must(t, err)
	t.Cleanup(func() { db.DB.Close() })
	must(t, db.Migrate(context.Background()))
	boss, junior, user, peer := setup(t, db), setup(t, db), setup(t, db), setup(t, db)
	for role, f := range map[string]*fixture{"admin": boss, "junior_admin": junior} {
		_, err = db.DB.Exec("UPDATE users SET role=$1 WHERE id=$2", role, f.owner)
		must(t, err)
	}
	_, err = db.DB.Exec("UPDATE users SET role='admin' WHERE id=$1", peer.owner)
	must(t, err)
	uri := "/api/admin/users/" + user.owner
	me := user.request("GET", "/api/auth/me", nil, true, 200)
	if !strings.Contains(me.Body.String(), `"role":"user"`) {
		t.Fatal(me.Body)
	}
	user.request("GET", "/api/admin/users", nil, true, 403)
	user.request("POST", "/api/moderation/reports", map[string]string{"user_id": boss.owner, "reason": "x"}, true, 403)
	user.request("PATCH", "/api/auth/settings", map[string]string{"role": "admin"}, true, 422)
	junior.request("GET", "/api/admin/users", nil, true, 200)
	junior.request("PUT", uri+"/role", map[string]string{"role": "admin"}, true, 403)
	junior.request("DELETE", uri, nil, true, 403)
	junior.request("PUT", uri+"/role", map[string]string{"role": "junior_admin"}, true, 200)
	// Existing sessions observe current permissions, not token-cached claims.
	user.request("GET", "/api/admin/users", nil, true, 200)
	user.request("PUT", "/api/admin/users/"+junior.owner+"/role", map[string]string{"role": "user"}, true, 403)
	report := decode[map[string]any](t, junior.request("POST", "/api/moderation/reports", map[string]string{"user_id": user.owner, "reason": "Проверить пользователя"}, true, 201))
	boss.request("GET", "/api/admin/reports", nil, true, 200)
	junior.request("GET", "/api/admin/reports", nil, true, 403)
	boss.request("PATCH", "/api/admin/reports/"+report["id"].(string), map[string]string{"status": "resolved", "resolution": "Проверено"}, true, 200)
	protected := "/api/admin/users/" + peer.owner
	boss.request("PATCH", protected, map[string]string{"display_name": "Нельзя"}, true, 403)
	boss.request("DELETE", protected, nil, true, 403)
	boss.request("PUT", protected+"/role", map[string]string{"role": "user"}, true, 403)
	boss.request("PUT", protected+"/password", map[string]string{"password": "must-not-be-applied"}, true, 403)
	boss.request("DELETE", "/api/admin/users/"+boss.owner, nil, true, 403)
	boss.request("PUT", uri+"/role", map[string]string{"role": "user"}, true, 200)
	user.request("GET", "/api/admin/users", nil, true, 403)
	user.request("POST", "/api/moderation/reports", map[string]string{"user_id": boss.owner, "reason": "Права уже сняты"}, true, 403)
	demoted := decode[map[string]any](t, user.request("GET", "/api/auth/me", nil, true, 200))
	if demoted["role"] != "user" {
		t.Fatal("demotion not reflected in existing session", demoted["role"])
	}
	// Deletion applies to junior admins too, but never to an administrator.
	juniorToDelete := setup(t, db)
	juniorURI := "/api/admin/users/" + juniorToDelete.owner
	boss.request("PUT", juniorURI+"/role", map[string]string{"role": "junior_admin"}, true, 200)
	juniorToDelete.request("GET", "/api/admin/users", nil, true, 200)
	boss.request("DELETE", juniorURI, nil, true, 200)
	juniorToDelete.request("GET", "/api/auth/me", nil, true, 401)
	// Blocking revokes all sessions, even after unblocking.
	boss.request("PATCH", uri, map[string]bool{"disabled": true}, true, 200)
	user.request("GET", "/api/auth/me", nil, true, 401)
	boss.request("PATCH", uri, map[string]bool{"disabled": false}, true, 200)
	user.request("GET", "/api/auth/me", nil, true, 401)
	// Password reset neither returns nor audits the password.
	boss.request("PUT", uri+"/password", map[string]string{"password": "fresh-private-password"}, true, 200)
	audit := boss.request("GET", "/api/admin/audit", nil, true, 200)
	if strings.Contains(audit.Body.String(), "fresh-private-password") {
		t.Fatal("password leaked")
	}
	junior.request("GET", "/api/admin/audit", nil, true, 403)
	track := user.track("Before", "ready")
	must(t, os.WriteFile(filepath.Join(boss.root, track.ID+".opus"), []byte("media"), 0600))
	boss.request("PATCH", "/api/admin/tracks/"+track.ID, map[string]string{"title": "После"}, true, 200)
	updated, err := db.OwnedTrack(context.Background(), track.ID, user.owner)
	must(t, err)
	if updated.Title != "После" {
		t.Fatal(updated)
	}
	peerTrack := peer.track("Protected", "ready")
	boss.request("DELETE", "/api/admin/tracks/"+peerTrack.ID, nil, true, 403)
	boss.request("GET", uri+"/tracks", nil, true, 200)
	boss.request("DELETE", uri, nil, true, 200)
	if _, err = os.Stat(filepath.Join(boss.root, track.ID+".opus")); !os.IsNotExist(err) {
		t.Fatal("account media not removed")
	}
	var count int
	must(t, db.DB.QueryRow("SELECT COUNT(*) FROM tracks WHERE owner_id=$1", user.owner).Scan(&count))
	if count != 0 {
		t.Fatal("tracks not cascaded")
	}
}

func TestRecommendationConsentAndIdempotency(t *testing.T) {
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		t.Skip("set TEST_DATABASE_URL to an isolated database")
	}
	db, err := store.Open(raw)
	must(t, err)
	t.Cleanup(func() { db.DB.Close() })
	must(t, db.Migrate(context.Background()))
	f := setup(t, db)
	event := map[string]any{"event_id": "one", "track_id": "hitmox:123", "artist": "Тестовый артист", "kind": "listen", "seconds": 30}
	f.request("POST", "/api/recommendations/events", event, true, 403)
	f.request("PATCH", "/api/auth/settings", map[string]bool{"recommendations_consent": true}, true, 200)
	for range 2 {
		f.request("POST", "/api/recommendations/events", event, true, 202)
	}
	var count int
	must(t, db.DB.QueryRow("SELECT COUNT(*) FROM recommendation_events WHERE user_id=$1", f.owner).Scan(&count))
	if count != 1 {
		t.Fatal("event not idempotent", count)
	}
	body := map[string]any{"candidates": []map[string]string{{"id": "a", "artist": "Тестовый артист"}, {"id": "b", "artist": "Другой"}}}
	result := f.request("POST", "/api/recommendations/rank", body, true, 200)
	var ranked struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	must(t, json.Unmarshal(result.Body.Bytes(), &ranked))
	if len(ranked.Items) != 2 || ranked.Items[0].ID != "a" {
		t.Fatal(result.Body)
	}
	f.request("POST", "/api/recommendations/rank", map[string]any{"candidates": []map[string]string{{"id": "a", "artist": "X"}, {"id": "a", "artist": "Y"}}}, true, 422)
	f.request("PATCH", "/api/auth/settings", map[string]bool{"recommendations_consent": false}, true, 200)
	must(t, db.DB.QueryRow("SELECT COUNT(*) FROM recommendation_events WHERE user_id=$1", f.owner).Scan(&count))
	if count != 0 {
		t.Fatal("consent revocation did not erase events")
	}
	f.request("POST", "/api/recommendations/events", event, true, 403)
}
