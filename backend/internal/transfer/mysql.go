// Package transfer copies a read-only MySQL snapshot into an empty PostgreSQL database.
// The production server itself uses only PostgreSQL.
package transfer

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"net/url"
	"strings"
	"time"

	"github.com/go-sql-driver/mysql"
)

var ErrNotEmpty = errors.New("destination contains application data; transfer refused")

type table struct{ name, columns string }

var tables = []table{
	{"users", "id,email,display_name,password_hash,created_at"},
	{"auth_sessions", "digest,user_id,expires_at"},
	{"tracks", "id,owner_id,title,artist,album,status,bitrate,duration_ms,original_bytes,encoded_bytes,attempts,lease_until,error,created_at"},
	{"favorites", "user_id,track_id"},
	{"playlists", "id,owner_id,title,source_key,created_at"},
	{"playlist_items", "playlist_id,track_id,position"},
	{"import_jobs", "id,owner_id,kind,status,payload_enc,user_code,verification_url,expires_at,next_poll,lease_until,attempts,total,processed,imported,skipped,message,report,created_at"},
	{"source_tracks", "owner_id,provider,external_id,track_id"},
}

func OpenMySQL(raw string) (*sql.DB, error) {
	dsn := raw
	if strings.HasPrefix(raw, "mysql://") || strings.HasPrefix(raw, "mysql+pymysql://") {
		u, err := url.Parse(raw)
		if err != nil || u.User == nil || u.Hostname() == "" {
			return nil, errors.New("invalid MYSQL_SOURCE_URL")
		}
		c := mysql.NewConfig()
		c.User = u.User.Username()
		c.Passwd, _ = u.User.Password()
		port := u.Port()
		if port == "" {
			port = "3306"
		}
		c.Net = "tcp"
		c.Addr = net.JoinHostPort(u.Hostname(), port)
		c.DBName = strings.TrimPrefix(u.Path, "/")
		c.Params = map[string]string{"charset": "utf8mb4"}
		dsn = c.FormatDSN()
	}
	c, err := mysql.ParseDSN(dsn)
	if err != nil {
		return nil, errors.New("invalid MYSQL_SOURCE_URL")
	}
	c.ParseTime = true
	c.Loc = time.UTC
	c.Timeout = 10 * time.Second
	c.ReadTimeout = 30 * time.Second
	c.WriteTimeout = 30 * time.Second
	return sql.Open("mysql", c.FormatDSN())
}

// Copy preserves IDs, hashes, sessions, source mappings and encrypted payloads.
// It streams one row at a time and commits all destination tables together.
func Copy(ctx context.Context, source, target *sql.DB) (map[string]int64, error) {
	read, err := source.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer read.Rollback()
	write, err := target.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer write.Rollback()
	if _, err = write.ExecContext(ctx, "SELECT pg_advisory_xact_lock(726043321)"); err != nil {
		return nil, err
	}
	names := make([]string, len(tables))
	for i, t := range tables {
		names[i] = t.name
	}
	if _, err = write.ExecContext(ctx, "LOCK TABLE "+strings.Join(names, ",")+" IN SHARE ROW EXCLUSIVE MODE"); err != nil {
		return nil, err
	}
	for _, t := range tables {
		var exists bool
		if err = write.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM "+t.name+")").Scan(&exists); err != nil {
			return nil, err
		}
		if exists {
			return nil, ErrNotEmpty
		}
	}
	counts := map[string]int64{}
	for _, t := range tables {
		n, err := copyTable(ctx, read, write, t)
		if err != nil {
			return nil, fmt.Errorf("transfer table %s: %w", t.name, err)
		}
		counts[t.name] = n
	}
	if err = read.Commit(); err != nil {
		return nil, err
	}
	if err = write.Commit(); err != nil {
		return nil, err
	}
	return counts, nil
}
func copyTable(ctx context.Context, read, write *sql.Tx, t table) (int64, error) {
	columns := strings.Split(t.columns, ",")
	placeholders := make([]string, len(columns))
	for i := range columns {
		placeholders[i] = fmt.Sprintf("$%d", i+1)
	}
	insert, err := write.PrepareContext(ctx, "INSERT INTO "+t.name+"("+t.columns+") VALUES("+strings.Join(placeholders, ",")+")")
	if err != nil {
		return 0, err
	}
	defer insert.Close()
	rows, err := read.QueryContext(ctx, "SELECT "+t.columns+" FROM "+t.name)
	if err != nil {
		return 0, err
	}
	defer rows.Close()
	var count int64
	for rows.Next() {
		values := make([]any, len(columns))
		dest := make([]any, len(columns))
		for i := range values {
			dest[i] = &values[i]
		}
		if err = rows.Scan(dest...); err != nil {
			return 0, err
		}
		for i, v := range values {
			if b, ok := v.([]byte); ok {
				values[i] = string(b)
			}
		}
		if _, err = insert.ExecContext(ctx, values...); err != nil {
			return 0, err
		}
		count++
	}
	return count, rows.Err()
}
