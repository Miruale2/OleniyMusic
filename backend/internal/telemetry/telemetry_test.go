package telemetry

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func start(t *testing.T) (*Metrics, string) {
	t.Helper()
	token := strings.Repeat("a", 43)
	path := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(path, []byte(token+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	m, err := Start(context.Background(), "127.0.0.1:0", path, "all", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(m.Close)
	return m, token
}

func scrape(t *testing.T, m *Metrics, token string, want int) string {
	t.Helper()
	req, err := http.NewRequest("GET", "http://"+m.Address()+"/metrics", nil)
	if err != nil {
		t.Fatal(err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	client := http.Client{Timeout: 3 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != want {
		t.Fatalf("metrics status %d, want %d", resp.StatusCode, want)
	}
	if resp.Header.Get("Cache-Control") != "no-store" {
		t.Fatal("metrics response must not be cacheable")
	}
	return string(body)
}

func TestPrivateScrapeRequiresIndependentSecret(t *testing.T) {
	m, token := start(t)
	for _, candidate := range []string{"", strings.Repeat("b", 43), strings.Repeat("x", 600)} {
		body := scrape(t, m, candidate, 401)
		if strings.Contains(body, "go_goroutines") || strings.Contains(body, token) {
			t.Fatal("unauthenticated metrics disclosed")
		}
	}
	body := scrape(t, m, token, 200)
	if !strings.Contains(body, "go_goroutines") || !strings.Contains(body, "process_resident_memory_bytes") {
		t.Fatal("missing runtime metrics")
	}
	if strings.Contains(body, token) {
		t.Fatal("secret exported")
	}
}

func TestRegisteredRoutesPreventIdentityAndURLCardinalityLeaks(t *testing.T) {
	m, token := start(t)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /accounts/{id}", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(403)
	})
	handler := m.Wrap(mux)
	for _, id := range []string{"private-admin-id", "another-user-id", "someone@example.com"} {
		req := httptest.NewRequest("GET", "/accounts/"+id+"?password=never-export-this", nil)
		handler.ServeHTTP(httptest.NewRecorder(), req)
	}
	for i := 0; i < 3; i++ {
		handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("PRIVATE-METHOD", "/random-hidden-path", nil))
	}
	body := scrape(t, m, token, 200)
	for _, forbidden := range []string{"private-admin-id", "another-user-id", "someone@example.com", "never-export-this", "random-hidden-path", "PRIVATE-METHOD"} {
		if strings.Contains(body, forbidden) {
			t.Fatalf("raw identity, URL or method leaked: %s", forbidden)
		}
	}
	if !strings.Contains(body, `route="GET /accounts/{id}"`) ||
		!strings.Contains(body, `status_class="4xx"} 3`) ||
		!strings.Contains(body, `method="OTHER"`) {
		t.Fatal("missing aggregate route/status metrics")
	}
}

func TestMiddlewarePreservesRangeAndStreamingInterfaces(t *testing.T) {
	m, token := start(t)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /audio/{id}", func(w http.ResponseWriter, r *http.Request) {
		if _, ok := w.(http.Flusher); !ok {
			t.Error("Flusher lost through instrumentation")
		}
		http.ServeContent(w, r, "test.opus", time.Time{}, strings.NewReader("0123456789"))
	})
	request := httptest.NewRequest("GET", "/audio/local-id", nil)
	request.Header.Set("Range", "bytes=2-7")
	recorder := httptest.NewRecorder()
	m.Wrap(mux).ServeHTTP(recorder, request)
	if recorder.Code != 206 || recorder.Body.String() != "234567" {
		t.Fatalf("range response changed: %d %q", recorder.Code, recorder.Body.String())
	}
	body := scrape(t, m, token, 200)
	if !strings.Contains(body, `route="GET /audio/{id}",status_class="2xx"} 1`) ||
		!strings.Contains(body, "oleniy_http_in_flight 0") {
		t.Fatal("range metrics missing or in-flight leaked")
	}
}

type deadlineRecorder struct {
	*httptest.ResponseRecorder
	deadline time.Time
}

func (r *deadlineRecorder) SetReadDeadline(value time.Time) error {
	r.deadline = value
	return nil
}

func TestMiddlewarePreservesRequestBodySecurityDeadlines(t *testing.T) {
	m, _ := start(t)
	deadline := time.Now().Add(15 * time.Second)
	handler := m.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if err := http.NewResponseController(w).SetReadDeadline(deadline); err != nil {
			t.Error("read deadline lost through metrics wrapper", err)
		}
		w.WriteHeader(204)
	}))
	w := &deadlineRecorder{ResponseRecorder: httptest.NewRecorder()}
	handler.ServeHTTP(w, httptest.NewRequest("POST", "/api/auth/login", nil))
	if !w.deadline.Equal(deadline) || w.Code != 204 {
		t.Fatal("underlying read deadline/response changed")
	}
}

func TestWorkerMetricsUseOnlyBoundedLabels(t *testing.T) {
	m, token := start(t)
	m.Operation("transcode", nil)
	m.Operation("import", errors.New("private-db-error"))
	m.Operation("private-track-title", nil)
	m.ClaimError()
	body := scrape(t, m, token, 200)
	if !strings.Contains(body, `operation="transcode",result="success"} 1`) ||
		!strings.Contains(body, `operation="import",result="error"} 1`) ||
		!strings.Contains(body, "oleniy_worker_claim_errors_total 1") {
		t.Fatal("worker counters incorrect")
	}
	if strings.Contains(body, "private-db-error") || strings.Contains(body, "private-track-title") {
		t.Fatal("unbounded worker data exported")
	}
}

func TestInvalidSecretRejectedWithoutEchoingPathOrContents(t *testing.T) {
	for _, data := range []string{"short", strings.Repeat("a", 4097), strings.Repeat("a", 40) + "\nheader"} {
		path := filepath.Join(t.TempDir(), "private-path")
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		_, err := Start(context.Background(), "127.0.0.1:0", path, "all", nil)
		if err == nil || strings.Contains(err.Error(), path) || strings.Contains(err.Error(), data) {
			t.Fatal("invalid secret accepted or disclosed")
		}
	}
}

func TestDisabledMetricsDoNotBindOrReadSecret(t *testing.T) {
	m, err := Start(context.Background(), "", "/does/not/exist", "all", nil)
	if err != nil || m != nil {
		t.Fatal("disabled metrics changed behavior")
	}
	m.Close()
	m.Operation("transcode", nil)
	m.ClaimError()
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })
	response := httptest.NewRecorder()
	m.Wrap(next).ServeHTTP(response, httptest.NewRequest("GET", "/", nil))
	if response.Code != 204 {
		t.Fatal("disabled wrapper modified response")
	}
}

func BenchmarkHTTPMetricsMiddleware(b *testing.B) {
	path := filepath.Join(b.TempDir(), "token")
	if err := os.WriteFile(path, []byte(strings.Repeat("a", 43)), 0600); err != nil {
		b.Fatal(err)
	}
	metrics, err := Start(context.Background(), "127.0.0.1:0", path, "all", nil)
	if err != nil {
		b.Fatal(err)
	}
	defer metrics.Close()
	mux := http.NewServeMux()
	mux.HandleFunc("GET /tracks/{id}", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })
	for name, handler := range map[string]http.Handler{"plain": mux, "instrumented": metrics.Wrap(mux)} {
		b.Run(name, func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/tracks/test-id", nil))
			}
		})
	}
}
