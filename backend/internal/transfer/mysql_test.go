package transfer

import (
	"context"
	"errors"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

func TestMySQLSnapshotToPostgreSQL(t *testing.T) {
	sourceURL, targetURL := os.Getenv("MYSQL_TEST_SOURCE_URL"), os.Getenv("TEST_DATABASE_URL")
	if sourceURL == "" || targetURL == "" {
		t.Skip("set MYSQL_TEST_SOURCE_URL and TEST_DATABASE_URL to isolated test databases")
	}
	ctx := context.Background()
	source, err := OpenMySQL(sourceURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { source.Close() })
	baseline, err := os.ReadFile("testdata/mysql.sql")
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range strings.Split(string(baseline), ";") {
		if strings.TrimSpace(q) != "" {
			if _, err = source.Exec(q); err != nil {
				t.Fatal(err)
			}
		}
	}
	var count int
	if err = source.QueryRow("SELECT COUNT(*) FROM users").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatal("migration test requires an empty MySQL source database")
	}
	owner, track, playlist, job := domain.ID(), domain.ID(), domain.ID(), domain.ID()
	now := time.Now().UTC().Truncate(time.Second)
	expires := now.Add(time.Hour)
	hash := "AAECAwQFBgcICQoLDA0OD2F85MDH0ZOYC/13niHEILpdUPCArI+hz8cMbWP/ynJU"
	cipher, _ := security.NewFernet("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=")
	payload, err := cipher.Encrypt(map[string]string{"token": "LEGACY_SECRET"})
	if err != nil {
		t.Fatal(err)
	}
	statements := []struct {
		q    string
		args []any
	}{
		{"INSERT INTO users(id,email,display_name,password_hash,created_at) VALUES(?,?,?,?,?)", []any{owner, "legacy@example.com", "Слушатель", hash, now}},
		{"INSERT INTO auth_sessions(digest,user_id,expires_at) VALUES(?,?,?)", []any{security.Digest("legacy-session"), owner, expires}},
		{"INSERT INTO tracks(id,owner_id,title,artist,album,status,created_at) VALUES(?,?,?,?,?,?,?)", []any{track, owner, "Песня", "Автор", "Альбом", "ready", now}},
		{"INSERT INTO favorites(user_id,track_id) VALUES(?,?)", []any{owner, track}},
		{"INSERT INTO playlists(id,owner_id,title,source_key,created_at) VALUES(?,?,?,?,?)", []any{playlist, owner, "Музыка", "yandex:likes", now}},
		{"INSERT INTO playlist_items(playlist_id,track_id,position) VALUES(?,?,?)", []any{playlist, track, 4}},
		{"INSERT INTO import_jobs(id,owner_id,kind,status,payload_enc,expires_at,report,created_at) VALUES(?,?,?,?,?,?,?,?)", []any{job, owner, "yandex", "queued", payload, expires, "[]", now}},
		{"INSERT INTO source_tracks(owner_id,provider,external_id,track_id) VALUES(?,?,?,?)", []any{owner, "yandex", "123", track}},
	}
	for _, s := range statements {
		if _, err = source.Exec(s.q, s.args...); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		if _, err := source.Exec("DELETE FROM users WHERE id=?", owner); err != nil {
			t.Error(err)
		}
	})
	admin, err := store.Open(targetURL)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.DB.Close()
	schema := "transfer_" + strings.ReplaceAll(domain.ID(), "-", "")
	if _, err = admin.DB.Exec("CREATE SCHEMA " + schema); err != nil {
		t.Fatal(err)
	}
	defer admin.DB.Exec("DROP SCHEMA " + schema + " CASCADE")
	u, err := url.Parse(targetURL)
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	target, err := store.Open(u.String())
	if err != nil {
		t.Fatal(err)
	}
	defer target.DB.Close()
	if err = target.Migrate(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err = target.DB.Exec("ALTER TABLE tracks ADD CONSTRAINT reject_fixture CHECK (title <> 'Песня')"); err != nil {
		t.Fatal(err)
	}
	if _, err = Copy(ctx, source, target.DB); err == nil {
		t.Fatal("expected transfer to fail")
	}
	if err = target.DB.QueryRow("SELECT COUNT(*) FROM users").Scan(&count); err != nil || count != 0 {
		t.Fatal("failed transfer left partial data", err)
	}
	if _, err = target.DB.Exec("ALTER TABLE tracks DROP CONSTRAINT reject_fixture"); err != nil {
		t.Fatal(err)
	}
	counts, err := Copy(ctx, source, target.DB)
	if err != nil {
		t.Fatal(err)
	}
	for _, table := range tables {
		if counts[table.name] != 1 {
			t.Fatal(table.name, counts)
		}
	}
	var savedHash, savedPayload string
	var savedTime time.Time
	if err = target.DB.QueryRow("SELECT password_hash,created_at FROM users WHERE id=$1", owner).Scan(&savedHash, &savedTime); err != nil {
		t.Fatal(err)
	}
	if !security.PasswordMatches("legacy-password", savedHash) || !savedTime.Equal(now) {
		t.Fatal("password/timestamp changed")
	}
	if err = target.DB.QueryRow("SELECT payload_enc FROM import_jobs WHERE id=$1", job).Scan(&savedPayload); err != nil || savedPayload != payload {
		t.Fatal("encrypted payload changed", err)
	}
	var dest map[string]string
	if err = cipher.Decrypt(savedPayload, &dest); err != nil || dest["token"] != "LEGACY_SECRET" {
		t.Fatal(err)
	}
	if _, err = Copy(ctx, source, target.DB); !errors.Is(err, ErrNotEmpty) {
		t.Fatal("populated target should be refused", err)
	}
	if err = source.QueryRow("SELECT COUNT(*) FROM users WHERE id=?", owner).Scan(&count); err != nil || count != 1 {
		t.Fatal("source changed", err)
	}
}
