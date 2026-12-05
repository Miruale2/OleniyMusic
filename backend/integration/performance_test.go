package integration

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/config"
	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/httpapi"
	"github.com/Miruale2/OleniyMusic/backend/internal/recommendations"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

// Run ONLY against isolated PostgreSQL, never the shared production VPS.
func BenchmarkAuthenticatedAPI(b *testing.B) {
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		b.Skip("set isolated TEST_DATABASE_URL")
	}
	s, err := store.Open(raw)
	if err != nil {
		b.Fatal(err)
	}
	defer s.DB.Close()
	if err = s.Migrate(context.Background()); err != nil {
		b.Fatal(err)
	}
	id, token := domain.ID(), "benchmark-"+domain.ID()
	_, err = s.DB.Exec(`INSERT INTO users(id,email,display_name,password_hash,created_at) VALUES($1,$2,'Benchmark','not-a-login-hash',CURRENT_TIMESTAMP)`, id, id+"@example.com")
	if err != nil {
		b.Fatal(err)
	}
	defer s.DB.Exec("DELETE FROM users WHERE id=$1", id)
	_, err = s.DB.Exec("INSERT INTO auth_sessions(digest,user_id,expires_at) VALUES($1,$2,$3)", security.Digest(token), id, time.Now().Add(time.Hour))
	if err != nil {
		b.Fatal(err)
	}
	for range 600 {
		if err = s.CreateTrack(context.Background(), domain.Track{ID: domain.ID(), OwnerID: id, Title: "Benchmark track", Artist: "Artist", Status: "ready", Bitrate: 96}); err != nil {
			b.Fatal(err)
		}
	}
	api := &httpapi.Server{Store: s, Config: config.Config{MediaRoot: b.TempDir()}}
	if path := os.Getenv("BENCH_MODEL_PATH"); path != "" {
		api.Recommender, err = recommendations.Load(path, true)
		if err != nil {
			b.Fatal(err)
		}
		if _, err = s.DB.Exec("UPDATE users SET settings='{\"recommendations_consent\":true}' WHERE id=$1", id); err != nil {
			b.Fatal(err)
		}
		if _, err = s.DB.Exec("INSERT INTO recommendation_events(user_id,event_id,track_id,artist,kind,seconds) VALUES($1,'bench','track','radiohead','like',0)", id); err != nil {
			b.Fatal(err)
		}
	}
	handler := api.Handler("all")
	candidates := make([]recommendations.Candidate, 100)
	for i := range candidates {
		candidates[i] = recommendations.Candidate{ID: domain.ID(), Artist: "Radiohead"}
	}
	rankBody, _ := json.Marshal(map[string]any{"candidates": candidates})
	for _, path := range []string{"/api/auth/me", "/api/catalog/tracks?limit=200", "/api/recommendations/rank"} {
		b.Run(path, func(b *testing.B) {
			b.ReportAllocs()
			b.SetParallelism(8)
			samples := make([]int64, 0, 10000)
			var mu sync.Mutex
			b.RunParallel(func(pb *testing.PB) {
				for pb.Next() {
					method, body := "GET", ""
					if strings.Contains(path, "rank") {
						method = "POST"
						body = string(rankBody)
					}
					request := httptest.NewRequest(method, path, strings.NewReader(body))
					request.Header.Set("Authorization", "Bearer "+token)
					request.Header.Set("Content-Type", "application/json")
					recorder := httptest.NewRecorder()
					started := time.Now()
					handler.ServeHTTP(recorder, request)
					elapsed := time.Since(started).Microseconds()
					mu.Lock()
					if len(samples) < 10000 {
						samples = append(samples, elapsed)
					}
					mu.Unlock()
					if recorder.Code != http.StatusOK {
						b.Errorf("status %d", recorder.Code)
					}
					var result any
					if err := json.Unmarshal(recorder.Body.Bytes(), &result); err != nil {
						b.Error(err)
					}
				}
			})
			if len(samples) > 0 {
				sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
				b.ReportMetric(float64(samples[(len(samples)-1)*95/100]), "p95-us")
			}
		})
	}
}
