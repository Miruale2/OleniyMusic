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
	Persistent  bool   `json:"persistent"`
}

var emailPattern = regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`)

func (c credentials) valid() bool {
	return validString(c.Email, 3, 254) && emailPattern.MatchString(c.Email) && validString(c.Password, 8, 128)
}
func (s *Server) createSession(r *http.Request, u domain.User, tx *sql.Tx, persistent bool) (any, error) {
	token, err := security.Token()
	if err != nil {
		return nil, err
	}
	if _, err = tx.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE expires_at<=$1 AND refresh_digest IS NULL", time.Now().UTC()); err != nil {
		return nil, err
	}
	var refreshDigest *string
	refresh := ""
	expiresIn := 604800
	if persistent {
		refresh, err = security.Token()
		if err != nil {
			return nil, err
		}
		digest := security.Digest(refresh)
		refreshDigest = &digest
		expiresIn = 86400
	}
	if _, err = tx.ExecContext(r.Context(), "INSERT INTO auth_sessions(digest,user_id,expires_at,refresh_digest) VALUES($1,$2,$3,$4)", security.Digest(token), u.ID, time.Now().UTC().Add(time.Duration(expiresIn)*time.Second), refreshDigest); err != nil {
		return nil, err
	}
	if _, err = tx.ExecContext(r.Context(), `DELETE FROM auth_sessions WHERE user_id=$1 AND digest IN
 (SELECT digest FROM auth_sessions WHERE user_id=$1 AND digest<>$2 ORDER BY expires_at DESC,digest LIMIT ALL OFFSET 31)`, u.ID, security.Digest(token)); err != nil {
		return nil, err
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	result := map[string]any{"token": token, "expires_in": expiresIn, "user": u}
	if refresh != "" {
		result["refresh_token"] = refresh
	}
	return result, nil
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
	result, err := s.createSession(r, u, tx, c.Persistent)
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
	// A password reset, email change or block racing with KDF verification
	// must invalidate this login too. Use the admin mutation's user lock.
	current, err := targetUser(r, tx, u.ID)
	if err != nil {
		return err
	}
	if current.Disabled || current.PasswordHash != u.PasswordHash || current.Email != u.Email {
		return problem(401, "Неверный email или пароль")
	}
	u = current
	if !strings.HasPrefix(u.PasswordHash, "$argon2id$") {
		upgraded, e := security.PasswordHash(c.Password)
		if e != nil {
			return e
		}
		if _, e = tx.ExecContext(r.Context(), "UPDATE users SET password_hash=$1 WHERE id=$2", upgraded, u.ID); e != nil {
			return e
		}
		u.PasswordHash = upgraded
	}
	result, err := s.createSession(r, u, tx, c.Persistent)
	if err != nil {
		return err
	}
	writeJSON(w, 200, result)
	return nil
}

type refreshCredentials struct {
	Token string `json:"refresh_token"`
}

func (s *Server) refresh(w http.ResponseWriter, r *http.Request, _ domain.User) error {
	if err := s.limitAuthentication(r); err != nil {
		return err
	}
	var c refreshCredentials
	if err := decodeJSON(w, r, &c); err != nil {
		return err
	}
	if len(c.Token) < 32 || len(c.Token) > 128 {
		return problem(401, "Войдите в аккаунт")
	}
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var id string
	err = tx.QueryRowContext(r.Context(), "SELECT user_id FROM auth_sessions WHERE refresh_digest=$1", security.Digest(c.Token)).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return problem(401, "Сеанс отозван. Войдите ещё раз")
	}
	if err != nil {
		return err
	}
	u, err := targetUser(r, tx, id)
	if err != nil {
		return problem(401, "Аккаунт недоступен")
	}
	if u.Disabled {
		return problem(401, "Аккаунт заблокирован")
	}
	token, err := security.Token()
	if err != nil {
		return err
	}
	result, err := tx.ExecContext(r.Context(), "UPDATE auth_sessions SET digest=$1,expires_at=$2 WHERE user_id=$3 AND refresh_digest=$4", security.Digest(token), time.Now().UTC().Add(24*time.Hour), id, security.Digest(c.Token))
	if err != nil {
		return err
	}
	count, _ := result.RowsAffected()
	if count != 1 {
		return problem(401, "Сеанс отозван")
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"token": token, "refresh_token": c.Token, "expires_in": 86400, "user": u})
	return nil
}

// Logout by the high-entropy refresh secret also works after access expiry.
// It is idempotent and discloses neither account existence nor identity.
func (s *Server) revoke(w http.ResponseWriter, r *http.Request, _ domain.User) error {
	if err := s.limitAuthentication(r); err != nil {
		return err
	}
	var c refreshCredentials
	if err := decodeJSON(w, r, &c); err != nil {
		return err
	}
	if len(c.Token) < 32 || len(c.Token) > 128 {
		return problem(422, "Некорректный ключ сессии")
	}
	_, err := s.Store.DB.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE refresh_digest=$1", security.Digest(c.Token))
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
func (s *Server) me(w http.ResponseWriter, _ *http.Request, u domain.User) error {
	writeJSON(w, 200, u)
	return nil
}
func (s *Server) logout(w http.ResponseWriter, r *http.Request, u domain.User) error {
	token := strings.SplitN(r.Header.Get("Authorization"), " ", 2)[1]
	if _, err := s.Store.DB.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE user_id=$1 AND (digest=$2 OR (refresh_digest=$3 AND $3<>''))", u.ID, security.Digest(token), u.SessionKey); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
