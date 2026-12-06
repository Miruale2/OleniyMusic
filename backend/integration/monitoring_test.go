package integration

import (
	"context"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/telemetry"
)

func TestPrivateMonitoringSamplesOnlyApplicationDatabase(t *testing.T) {
	db := securityDB(t)
	f := setup(t, db)
	token := strings.Repeat("m", 43)
	path := filepath.Join(t.TempDir(), "metrics-token")
	must(t, os.WriteFile(path, []byte(token), 0600))
	metrics, err := telemetry.Start(context.Background(), "127.0.0.1:0", path, "all", db.DB)
	must(t, err)
	defer metrics.Close()
	client := http.Client{Timeout: 3 * time.Second}
	deadline := time.Now().Add(5 * time.Second)
	for {
		req, err := http.NewRequest("GET", "http://"+metrics.Address()+"/metrics", nil)
		must(t, err)
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := client.Do(req)
		must(t, err)
		data, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		must(t, err)
		body := string(data)
		if strings.Contains(body, "oleniy_database_up 1") {
			for _, expected := range []string{"oleniy_db_connections", `oleniy_import_jobs{status="queued"}`, `oleniy_import_jobs{status="cancelled"}`} {
				if !strings.Contains(body, expected) {
					t.Fatal("missing SQL aggregate", expected)
				}
			}
			for _, private := range []string{f.owner, f.token, token, "music-password-123", os.Getenv("TEST_DATABASE_URL")} {
				if strings.Contains(body, private) {
					t.Fatal("private application data exported")
				}
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("background database sample unavailable")
		}
		time.Sleep(20 * time.Millisecond)
	}
}
