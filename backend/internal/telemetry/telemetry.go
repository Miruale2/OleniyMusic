// Package telemetry exposes bounded, aggregate metrics on a separate private
// listener. It never exports identities, URLs, SQL, credentials or media names.
package telemetry

import (
	"context"
	"crypto/subtle"
	"database/sql"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/felixge/httpsnoop"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

type Metrics struct {
	registry   *prometheus.Registry
	requests   *prometheus.CounterVec
	duration   *prometheus.HistogramVec
	inflight   prometheus.Gauge
	operations *prometheus.CounterVec
	claimError prometheus.Counter
	databaseUp prometheus.Gauge
	jobs       *prometheus.GaugeVec
	listener   net.Listener
	server     *http.Server
	cancel     context.CancelFunc
	wg         sync.WaitGroup
}

// Start is opt-in: an empty address leaves the application's behavior unchanged.
// Production must not publish this listener; additionally a separate random
// bearer secret is required, read from a file rather than command arguments.
func Start(parent context.Context, address, tokenFile, mode string, db *sql.DB) (*Metrics, error) {
	if address == "" {
		return nil, nil
	}
	token, err := readToken(tokenFile)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(parent)
	m := &Metrics{registry: prometheus.NewRegistry(), cancel: cancel}
	m.requests = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "oleniy_http_requests_total", Help: "Requests by registered route, bounded method and status class.",
	}, []string{"route", "method", "status_class"})
	m.duration = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name: "oleniy_http_request_duration_seconds", Help: "Full response duration, including streamed responses.",
		Buckets: []float64{.005, .02, .1, .5, 2, 10},
	}, []string{"route", "method"})
	m.inflight = prometheus.NewGauge(prometheus.GaugeOpts{Name: "oleniy_http_in_flight", Help: "Current API requests."})
	m.operations = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "oleniy_worker_operations_total", Help: "Completed worker executions, not per-user listening statistics.",
	}, []string{"operation", "result"})
	m.claimError = prometheus.NewCounter(prometheus.CounterOpts{Name: "oleniy_worker_claim_errors_total", Help: "Failed queue claims."})
	m.registry.MustRegister(collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}),
		m.requests, m.duration, m.inflight, m.operations, m.claimError)
	if db != nil {
		m.registerDatabase(db, mode)
	}
	mux := http.NewServeMux()
	exposition := promhttp.HandlerFor(m.registry, promhttp.HandlerOpts{
		MaxRequestsInFlight: 2, Timeout: 5 * time.Second,
	})
	mux.Handle("GET /metrics", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		given := r.Header.Get("Authorization")
		if len(given) > 512 || subtle.ConstantTimeCompare([]byte(given), []byte("Bearer "+token)) != 1 {
			w.Header().Set("WWW-Authenticate", "Bearer")
			http.Error(w, "Unauthorized", http.StatusUnauthorized)
			return
		}
		exposition.ServeHTTP(w, r)
	}))
	m.server = &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second,
		IdleTimeout: 15 * time.Second, MaxHeaderBytes: 8192}
	m.listener, err = net.Listen("tcp", address)
	if err != nil {
		cancel()
		return nil, errors.New("could not bind private metrics listener")
	}
	m.wg.Add(1)
	go func() {
		defer m.wg.Done()
		_ = m.server.Serve(m.listener)
	}()
	if db != nil && (mode == "all" || mode == "catalog") {
		m.wg.Add(1)
		go func() {
			defer m.wg.Done()
			m.sampleDatabase(ctx, db)
		}()
	}
	return m, nil
}

func readToken(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", errors.New("metrics secret file unavailable")
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 4097))
	token := strings.TrimSpace(string(data))
	if err != nil || len(data) > 4096 || len(token) < 32 || len(token) > 256 {
		return "", errors.New("invalid metrics secret")
	}
	for _, c := range token {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("-_.", c)) {
			return "", errors.New("invalid metrics secret")
		}
	}
	return token, nil
}

func (m *Metrics) Address() string {
	if m == nil {
		return ""
	}
	return m.listener.Addr().String()
}

func (m *Metrics) Close() {
	if m == nil {
		return
	}
	m.cancel()
	_ = m.server.Close()
	m.wg.Wait()
}

func (m *Metrics) Wrap(next http.Handler) http.Handler {
	if m == nil {
		return next
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		m.inflight.Inc()
		defer m.inflight.Dec()
		observed := httpsnoop.CaptureMetrics(next, w, r)
		// Go's ServeMux supplies the registered pattern, never the raw URL.
		route := r.Pattern
		if route == "" {
			route = "unmatched"
		}
		method := r.Method
		switch method {
		case "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS":
		default:
			method = "OTHER"
		}
		code := "5xx"
		switch observed.Code / 100 {
		case 1:
			code = "1xx"
		case 2:
			code = "2xx"
		case 3:
			code = "3xx"
		case 4:
			code = "4xx"
		}
		m.requests.WithLabelValues(route, method, code).Inc()
		m.duration.WithLabelValues(route, method).Observe(observed.Duration.Seconds())
	})
}

func (m *Metrics) Operation(operation string, err error) {
	if m == nil || operation != "transcode" && operation != "import" {
		return
	}
	result := "success"
	if err != nil {
		result = "error"
	}
	m.operations.WithLabelValues(operation, result).Inc()
}

func (m *Metrics) ClaimError() {
	if m != nil {
		m.claimError.Inc()
	}
}

func (m *Metrics) registerDatabase(db *sql.DB, mode string) {
	for _, state := range []string{"open", "in_use", "idle", "max"} {
		m.registry.MustRegister(prometheus.NewGaugeFunc(prometheus.GaugeOpts{
			Name: "oleniy_db_connections", Help: "Application SQL pool, not host-wide database statistics.",
			ConstLabels: prometheus.Labels{"state": state},
		}, func() float64 {
			stats := db.Stats()
			switch state {
			case "open":
				return float64(stats.OpenConnections)
			case "in_use":
				return float64(stats.InUse)
			case "idle":
				return float64(stats.Idle)
			default:
				return float64(stats.MaxOpenConnections)
			}
		}))
	}
	m.registry.MustRegister(prometheus.NewCounterFunc(prometheus.CounterOpts{
		Name: "oleniy_db_wait_total", Help: "Application SQL pool waits.",
	}, func() float64 { return float64(db.Stats().WaitCount) }))
	if mode != "all" && mode != "catalog" {
		return
	}
	m.databaseUp = prometheus.NewGauge(prometheus.GaugeOpts{Name: "oleniy_database_up", Help: "Last bounded queue sampling query succeeded."})
	m.jobs = prometheus.NewGaugeVec(prometheus.GaugeOpts{Name: "oleniy_import_jobs", Help: "Aggregate durable job counts; no user data."}, []string{"status"})
	m.registry.MustRegister(m.databaseUp, m.jobs)
}

var jobStatuses = []string{"queued", "running", "waiting", "done", "partial", "failed", "cancelled", "other"}

func (m *Metrics) sampleDatabase(ctx context.Context, db *sql.DB) {
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for {
		m.sampleOnce(ctx, db)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (m *Metrics) sampleOnce(parent context.Context, db *sql.DB) {
	ctx, cancel := context.WithTimeout(parent, time.Second)
	defer cancel()
	rows, err := db.QueryContext(ctx, "SELECT status,count(*) FROM import_jobs GROUP BY status")
	if err != nil {
		m.databaseUp.Set(0)
		return
	}
	defer rows.Close()
	counts := map[string]float64{}
	for rows.Next() {
		var status string
		var count int64
		if err = rows.Scan(&status, &count); err != nil {
			m.databaseUp.Set(0)
			return
		}
		known := false
		for _, candidate := range jobStatuses[:len(jobStatuses)-1] {
			known = known || status == candidate
		}
		if !known {
			status = "other"
		}
		counts[status] += float64(count)
	}
	if rows.Err() != nil {
		m.databaseUp.Set(0)
		return
	}
	for _, status := range jobStatuses {
		m.jobs.WithLabelValues(status).Set(counts[status])
	}
	m.databaseUp.Set(1)
}
