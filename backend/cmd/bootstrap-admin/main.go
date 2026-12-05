// bootstrap-admin creates the FIRST administrator only, never elevates an
// existing account and never accepts credentials as command-line arguments.
package main

import (
	"context"
	"fmt"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

func bootstrap() error {
	email := strings.ToLower(strings.TrimSpace(os.Getenv("BOOTSTRAP_ADMIN_EMAIL")))
	password := os.Getenv("BOOTSTRAP_ADMIN_PASSWORD")
	if !regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`).MatchString(email) || len(email) > 254 || len(password) < 16 || len(password) > 128 {
		return fmt.Errorf("set BOOTSTRAP_ADMIN_EMAIL and BOOTSTRAP_ADMIN_PASSWORD (16–128 bytes) securely")
	}
	db, err := store.Open(os.Getenv("DATABASE_URL"))
	if err != nil {
		return err
	}
	defer db.DB.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	tx, err := db.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, "SELECT pg_advisory_xact_lock(726043322)"); err != nil {
		return err
	}
	var count int
	if err = tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM users WHERE role='admin'").Scan(&count); err != nil {
		return err
	}
	if count != 0 {
		return fmt.Errorf("an administrator already exists; bootstrap is disabled")
	}
	hash, err := security.PasswordHash(password)
	if err != nil {
		return err
	}
	id := domain.ID()
	_, err = tx.ExecContext(ctx, `INSERT INTO users(id,email,display_name,password_hash,created_at,role) VALUES($1,$2,'Администратор',$3,CURRENT_TIMESTAMP,'admin')`, id, email, hash)
	if store.Duplicate(err) {
		return fmt.Errorf("email already registered; refusing to take over an existing account")
	}
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO admin_audit(actor_id,action,target_id) VALUES($1,'admin.bootstrap',$2)", id, id); err != nil {
		return err
	}
	return tx.Commit()
}
func main() {
	if err := bootstrap(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println("First administrator created. No password or token is logged.")
}
