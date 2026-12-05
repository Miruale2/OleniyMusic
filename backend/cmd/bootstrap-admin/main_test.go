package main

import (
	"context"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

func TestBootstrapFirstAdminOnly(t *testing.T) {
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		t.Skip("set TEST_DATABASE_URL to an isolated PostgreSQL")
	}
	parent, err := store.Open(raw)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { parent.DB.Close() })
	schema := "bootstrap_test_" + strings.ReplaceAll(domain.ID(), "-", "")
	if _, err = parent.DB.Exec("CREATE SCHEMA " + schema); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := parent.DB.Exec("DROP SCHEMA " + schema + " CASCADE"); err != nil {
			t.Error(err)
		}
	})
	uri, err := url.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	q := uri.Query()
	q.Set("search_path", schema)
	uri.RawQuery = q.Encode()
	db, err := store.Open(uri.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.DB.Close() })
	if err = db.Migrate(context.Background()); err != nil {
		t.Fatal(err)
	}
	t.Setenv("DATABASE_URL", uri.String())
	t.Setenv("BOOTSTRAP_ADMIN_EMAIL", "first-admin@example.com")
	t.Setenv("BOOTSTRAP_ADMIN_PASSWORD", "isolated-test-password-123")
	if err = bootstrap(); err != nil {
		t.Fatal(err)
	}
	if err = bootstrap(); err == nil {
		t.Fatal("bootstrap replaced an existing administrator")
	}
	var role string
	if err = db.DB.QueryRow("SELECT role FROM users WHERE email='first-admin@example.com'").Scan(&role); err != nil || role != "admin" {
		t.Fatal(role, err)
	}
}
