// migrate-mysql is an explicit, one-time data transfer; it never runs during server startup.
package main

import (
	"context"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
	"github.com/Miruale2/OleniyMusic/backend/internal/transfer"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	if os.Getenv("MYSQL_SOURCE_URL") == "" || os.Getenv("DATABASE_URL") == "" {
		log.Fatal("set MYSQL_SOURCE_URL and PostgreSQL DATABASE_URL; target must be empty")
	}
	signalCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithTimeout(signalCtx, 30*time.Minute)
	defer cancel()
	source, err := transfer.OpenMySQL(os.Getenv("MYSQL_SOURCE_URL"))
	if err != nil {
		log.Fatal("invalid MySQL source configuration")
	}
	defer source.Close()
	target, err := store.Open(os.Getenv("DATABASE_URL"))
	if err != nil {
		log.Fatal("invalid PostgreSQL destination configuration")
	}
	defer target.DB.Close()
	if err = target.Migrate(ctx); err != nil {
		log.Fatal("could not initialize PostgreSQL schema")
	}
	counts, err := transfer.Copy(ctx, source, target.DB)
	if err != nil {
		log.Fatal("transfer refused or failed; no application rows committed to destination")
	}
	log.Printf("Transfer complete: %d users, %d tracks, %d playlists, %d import jobs. Keep MEDIA_ROOT and IMPORT_KEY unchanged.", counts["users"], counts["tracks"], counts["playlists"], counts["import_jobs"])
}
