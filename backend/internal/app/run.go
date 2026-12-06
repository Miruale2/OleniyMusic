package app

import (
	"context"
	"errors"
	"fmt"
	"github.com/Miruale2/OleniyMusic/backend/internal/config"
	"github.com/Miruale2/OleniyMusic/backend/internal/httpapi"
	"github.com/Miruale2/OleniyMusic/backend/internal/imports"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"github.com/Miruale2/OleniyMusic/backend/internal/recommendations"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
	"github.com/Miruale2/OleniyMusic/backend/internal/telemetry"
	"github.com/Miruale2/OleniyMusic/backend/internal/yandex"
	"io"
	"log"
	"net/http"
	"os"
	"time"
)

func Run(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("usage: oleniy auth|catalog|ingest|stream|all|worker|importer|migrate|healthcheck")
	}
	mode := args[0]
	if mode == "healthcheck" {
		addr := os.Getenv("HTTP_ADDR")
		if addr == "" {
			addr = "127.0.0.1:8000"
		}
		if addr[0] == ':' {
			addr = "127.0.0.1" + addr
		}
		client := http.Client{Timeout: 3 * time.Second}
		resp, err := client.Get("http://" + addr + "/health/ready")
		if err != nil {
			return errors.New("service not ready")
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		if resp.StatusCode != 200 {
			return errors.New("service not ready")
		}
		return nil
	}
	switch mode {
	case "auth", "catalog", "ingest", "stream", "all", "worker", "importer", "migrate":
	default:
		return fmt.Errorf("unknown service: %s", mode)
	}
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	db, err := store.Open(cfg.DatabaseURL)
	if err != nil {
		return err
	}
	defer db.DB.Close()
	if mode == "migrate" {
		for n := 0; n < 90; n++ {
			if db.Migrate(ctx) == nil {
				log.Print("Schema ready.")
				return nil
			}
			if !pause(ctx, 2*time.Second) {
				return ctx.Err()
			}
		}
		return errors.New("could not initialize database schema")
	}
	metrics, err := telemetry.Start(ctx, cfg.MetricsAddress, cfg.MetricsTokenFile, mode, db.DB)
	if err != nil {
		return err
	}
	defer metrics.Close()
	client := yandex.New()
	var cipher *security.Fernet
	if cfg.ImportKey != "" {
		cipher, err = security.NewFernet(cfg.ImportKey)
		if err != nil {
			return err
		}
	}
	if mode == "worker" || mode == "importer" {
		if err = os.MkdirAll(cfg.MediaRoot, 0700); err != nil {
			return err
		}
		transcode := media.Transcoder{Store: db, Root: cfg.MediaRoot}
		importer := imports.Processor{Store: db, Root: cfg.MediaRoot, Cipher: cipher, Yandex: client}
		// SIGTERM stops claiming, while the current durable job finishes.
		for ctx.Err() == nil {
			var id string
			if mode == "worker" {
				var bitrate int
				id, bitrate, err = db.ClaimTrack(ctx)
				if err == nil && id != "" {
					err = transcode.Process(context.Background(), id, bitrate)
					metrics.Operation("transcode", err)
				}
			} else {
				id, err = db.ClaimJob(ctx)
				if err == nil && id != "" {
					err = importer.Process(context.Background(), id)
					metrics.Operation("import", err)
				}
			}
			if err != nil {
				if id == "" {
					metrics.ClaimError()
				}
				log.Print("Worker: database or storage unavailable; retrying.")
				if !pause(ctx, 5*time.Second) {
					break
				}
			} else if id == "" {
				if !pause(ctx, 2*time.Second) {
					break
				}
			}
		}
		return nil
	}
	api := httpapi.Server{Store: db, Config: cfg, Yandex: client, Cipher: cipher}
	if cfg.RecommenderModel != "" && (mode == "all" || mode == "catalog") {
		api.Recommender, err = recommendations.Load(cfg.RecommenderModel, cfg.AllowResearch)
		if err != nil {
			return fmt.Errorf("recommendation model: %w", err)
		}
	}
	server := http.Server{Addr: cfg.Address, Handler: metrics.Wrap(api.Handler(mode)), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 1 << 20}
	finished := make(chan error, 1)
	go func() { finished <- server.ListenAndServe() }()
	select {
	case err = <-finished:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		return server.Shutdown(shutdown)
	}
}
func pause(ctx context.Context, d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}
