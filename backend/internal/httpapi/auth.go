package httpapi

import (
	"database/sql"
	"errors"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

type credentials struct {
	Email       string `json:"email"`
	Password    string `json:"password"`
	DisplayName string `json:"display_name"`
}

var emailPattern = regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`)

func (c credentials) valid() bool {
	return validString(c.Email, 3, 254) && emailPattern.MatchString(c.Email) && validString(c.Password, 8, 128)
}
func (s *Server) createSession(r *http.Request, u domain.User, tx *sql.Tx) (any, error) {
	token, err := security.Token()
	if err != nil {
		return nil, err
	}
	if _, err = tx.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE expires_at<=$1", time.Now().UTC()); err != nil {
		return nil, err
	}
	if _, err = tx.ExecContext(r.Context(), "INSERT INTO auth_sessions(digest,user_id,expires_at) VALUES($1,$2,$3)", security.Digest(token), u.ID, time.Now().UTC().Add(7*24*time.Hour)); err != nil {
		return nil, err
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"token": token, "expires_in": 604800, "user": u}, nil
}
func (s *Server) register(w http.ResponseWriter, r *http.Request, _ domain.User) error {
	if err := s.limitAuthentication(r); err != nil {
		return err
	}
	var c credentials
	if err := decodeJSON(w, r, &c); err != nil {
		return err
	}
	if !c.valid() || !validString(c.DisplayName, 1, 60) || strings.TrimSpace(c.DisplayName) == "" {
		return problem(422, "Проверьте email, пароль и имя")
	}
	if err := acquirePassword(); err != nil {
		return err
	}
	defer releasePassword()
	hash, err := security.PasswordHash(c.Password)
	if err != nil {
		return err
	}
	u := domain.User{ID: domain.ID(), Email: strings.ToLower(strings.TrimSpace(c.Email)), DisplayName: strings.TrimSpace(c.DisplayName), PasswordHash: hash, Role: "user", Settings: []byte(`{"recommendations_consent":false}`)}
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	_, err = tx.ExecContext(r.Context(), "INSERT INTO users(id,email,display_name,password_hash,created_at) VALUES($1,$2,$3,$4,$5)", u.ID, u.Email, u.DisplayName, u.PasswordHash, time.Now().UTC())
	if store.Duplicate(err) {
		return problem(409, "Этот email уже зарегистрирован")
	}
	if err != nil {
		return err
	}
	result, err := s.createSession(r, u, tx)
	if err != nil {
		return err
	}
	writeJSON(w, 201, result)
	return nil
}
func (s *Server) login(w http.ResponseWriter, r *http.Request, _ domain.User) error {
	if err := s.limitAuthentication(r); err != nil {
		return err
	}
	var c credentials
	if err := decodeJSON(w, r, &c); err != nil {
		return err
	}
	if !c.valid() {
		return problem(422, "Проверьте email и пароль")
	}
	if err := acquirePassword(); err != nil {
		return err
	}
	defer releasePassword()
	var u domain.User
	err := s.Store.DB.QueryRowContext(r.Context(), "SELECT id,email,display_name,password_hash,role,disabled,settings FROM users WHERE email=$1", strings.ToLower(strings.TrimSpace(c.Email))).Scan(&u.ID, &u.Email, &u.DisplayName, &u.PasswordHash, &u.Role, &u.Disabled, &u.Settings)
	missing := errors.Is(err, sql.ErrNoRows)
	if err != nil && !missing {
		return err
	}
	hash := u.PasswordHash
	if missing {
		hash = dummyPassword()
	}
	valid := security.PasswordMatches(c.Password, hash)
	if missing || !valid || u.Disabled {
		return problem(401, "Неверный email или пароль")
	}
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	result, err := s.createSession(r, u, tx)
	if err != nil {
		return err
	}
	writeJSON(w, 200, result)
	return nil
}
func (s *Server) me(w http.ResponseWriter, _ *http.Request, u domain.User) error {
	writeJSON(w, 200, u)
	return nil
}
func (s *Server) logout(w http.ResponseWriter, r *http.Request, _ domain.User) error {
	token := strings.SplitN(r.Header.Get("Authorization"), " ", 2)[1]
	if _, err := s.Store.DB.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE digest=$1", security.Digest(token)); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
