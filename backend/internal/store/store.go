package store

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/migrations"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/stdlib"
)

type Store struct{ DB *sql.DB }

func Open(raw string) (*Store, error) {
	if !strings.HasPrefix(raw, "postgres://") && !strings.HasPrefix(raw, "postgresql://") {
		return nil, errors.New("DATABASE_URL must use postgres:// or postgresql://")
	}
	cfg, err := pgx.ParseConfig(raw)
	if err != nil {
		return nil, errors.New("invalid PostgreSQL DATABASE_URL")
	}
	cfg.ConnectTimeout = 10 * time.Second
	cfg.RuntimeParams["timezone"] = "UTC"
	cfg.RuntimeParams["statement_timeout"] = "30000"
	db := stdlib.OpenDB(*cfg)
	connections := 20
	if value := os.Getenv("DB_MAX_CONNECTIONS"); value != "" {
		connections, err = strconv.Atoi(value)
		if err != nil || connections < 1 || connections > 100 {
			db.Close()
			return nil, errors.New("DB_MAX_CONNECTIONS must be 1..100")
		}
	}
	db.SetMaxOpenConns(connections)
	db.SetMaxIdleConns(min(connections, 5))
	db.SetConnMaxLifetime(3 * time.Minute)
	return &Store{DB: db}, nil
}
func Duplicate(err error) bool { var e *pgconn.PgError; return errors.As(err, &e) && e.Code == "23505" }
func (s *Store) Migrate(ctx context.Context) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, "SELECT pg_advisory_xact_lock(726043321)"); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "CREATE TABLE IF NOT EXISTS schema_migrations(version INTEGER PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP)"); err != nil {
		return err
	}
	for index, migration := range []string{migrations.Baseline, migrations.AccountsRecommendations, migrations.PersistentSessions} {
		version := index + 1
		var applied bool
		if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM schema_migrations WHERE version=$1)", version).Scan(&applied); err != nil {
			return err
		}
		if applied {
			continue
		}
		for _, statement := range strings.Split(migration, ";") {
			if strings.TrimSpace(statement) == "" {
				continue
			}
			if _, err = tx.ExecContext(ctx, statement); err != nil {
				return err
			}
		}
		if _, err = tx.ExecContext(ctx, "INSERT INTO schema_migrations(version) VALUES($1)", version); err != nil {
			return err
		}
	}
	return tx.Commit()
}
func (s *Store) Ready(ctx context.Context) error {
	for _, q := range []string{"SELECT 1", "SELECT role,disabled,settings FROM users LIMIT 1", "SELECT id FROM tracks LIMIT 1", "SELECT event_id FROM recommendation_events LIMIT 1"} {
		rows, err := s.DB.QueryContext(ctx, q)
		if err != nil {
			return err
		}
		rows.Close()
	}
	return nil
}
