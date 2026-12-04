package store

import (
	"context"
	"database/sql"
	"errors"
	"net"
	"net/url"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/migrations"
	"github.com/go-sql-driver/mysql"
)

type Store struct{ DB *sql.DB }

// Open accepts the original SQLAlchemy URL as well as native Go MySQL DSNs.
func Open(raw string) (*Store, error) {
	dsn := raw
	if strings.HasPrefix(raw, "mysql://") || strings.HasPrefix(raw, "mysql+pymysql://") {
		u, err := url.Parse(raw)
		if err != nil || u.User == nil || u.Hostname() == "" {
			return nil, errors.New("invalid DATABASE_URL")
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
		c.ParseTime = true
		c.Loc = time.UTC
		c.Params = map[string]string{"charset": "utf8mb4"}
		dsn = c.FormatDSN()
	}
	c, err := mysql.ParseDSN(dsn)
	if err != nil {
		return nil, errors.New("invalid DATABASE_URL")
	}
	c.ParseTime = true
	c.Loc = time.UTC
	c.Timeout = 10 * time.Second
	c.ReadTimeout = 30 * time.Second
	c.WriteTimeout = 30 * time.Second
	db, err := sql.Open("mysql", c.FormatDSN())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(20)
	db.SetMaxIdleConns(5)
	db.SetConnMaxLifetime(3 * time.Minute)
	return &Store{DB: db}, nil
}

func Duplicate(err error) bool {
	var e *mysql.MySQLError
	return errors.As(err, &e) && e.Number == 1062
}

func (s *Store) Migrate(ctx context.Context) error {
	// A named lock serializes schema initialization across replicas. DDL auto-commits in MySQL.
	conn, err := s.DB.Conn(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()
	var locked int
	if err = conn.QueryRowContext(ctx, "SELECT GET_LOCK('oleniy-schema',60)").Scan(&locked); err != nil {
		return err
	}
	if locked != 1 {
		return errors.New("schema lock unavailable")
	}
	defer conn.ExecContext(context.Background(), "SELECT RELEASE_LOCK('oleniy-schema')")
	for _, statement := range strings.Split(migrations.Baseline, ";") {
		if strings.TrimSpace(statement) == "" {
			continue
		}
		if _, err = conn.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) Ready(ctx context.Context) error {
	for _, q := range []string{"SELECT 1", "SELECT id FROM users LIMIT 1", "SELECT id FROM tracks LIMIT 1"} {
		rows, err := s.DB.QueryContext(ctx, q)
		if err != nil {
			return err
		}
		rows.Close()
	}
	return nil
}
