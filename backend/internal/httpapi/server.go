// Package httpapi implements the API contract shared by Flutter and Android.
package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/config"
	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/recommendations"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
	"github.com/Miruale2/OleniyMusic/backend/internal/yandex"
)

type Server struct {
	Store       *store.Store
	Config      config.Config
	Yandex      yandex.Provider
	Cipher      *security.Fernet
	Recommender *recommendations.Model
	authMu      sync.Mutex
	authWindows map[string]authWindow
}
type apiError struct {
	status int
	detail string
}

func (e apiError) Error() string              { return e.detail }
func problem(status int, detail string) error { return apiError{status, detail} }
func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func respondError(w http.ResponseWriter, err error) {
	var e apiError
	if !errors.As(err, &e) {
		e = apiError{503, "Сервис временно недоступен"}
	}
	writeJSON(w, e.status, map[string]string{"detail": e.detail})
}
func decodeJSON(w http.ResponseWriter, r *http.Request, v any) error {
	controller := http.NewResponseController(w)
	_ = controller.SetReadDeadline(time.Now().Add(15 * time.Second))
	defer controller.SetReadDeadline(time.Time{})
	r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
	d := json.NewDecoder(r.Body)
	if err := d.Decode(v); err != nil {
		return problem(422, "Некорректный JSON")
	}
	if err := d.Decode(new(any)); err != io.EOF {
		return problem(422, "Некорректный JSON")
	}
	return nil
}
func validString(s string, minLen, maxLen int) bool {
	n := len([]rune(s))
	return n >= minLen && n <= maxLen
}

type endpoint func(http.ResponseWriter, *http.Request, domain.User) error

func (s *Server) wrap(h endpoint, private bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var u domain.User
		var err error
		if private {
			u, err = s.currentUser(r)
			if err != nil {
				if r.Header.Get("Authorization") == "" {
					w.Header().Set("WWW-Authenticate", "Bearer")
				}
				respondError(w, err)
				return
			}
		}
		if err = h(w, r, u); err != nil {
			respondError(w, err)
		}
	}
}
func (s *Server) currentUser(r *http.Request) (domain.User, error) {
	var u domain.User
	parts := strings.SplitN(r.Header.Get("Authorization"), " ", 2)
	if len(parts) != 2 || !strings.EqualFold(parts[0], "Bearer") || len(parts[1]) == 0 || len(parts[1]) > 512 {
		return u, problem(401, "Войдите в аккаунт")
	}
	err := s.Store.DB.QueryRowContext(r.Context(), `SELECT u.id,u.email,u.display_name,u.password_hash,u.role,u.disabled,u.settings,COALESCE(a.refresh_digest,'')
FROM auth_sessions a JOIN users u ON u.id=a.user_id WHERE a.digest=$1 AND a.expires_at>CURRENT_TIMESTAMP`, security.Digest(parts[1])).Scan(&u.ID, &u.Email, &u.DisplayName, &u.PasswordHash, &u.Role, &u.Disabled, &u.Settings, &u.SessionKey)
	if errors.Is(err, sql.ErrNoRows) {
		return u, problem(401, "Сеанс истёк. Войдите ещё раз")
	}
	if err != nil {
		return u, err
	}
	if u.Disabled {
		return u, problem(401, "Аккаунт заблокирован")
	}
	return u, err
}
func (s *Server) Handler(service string) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health/live", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"status": "ok", "service": service})
	})
	mux.HandleFunc("GET /health/ready", func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
		defer cancel()
		if s.Store.Ready(ctx) != nil {
			respondError(w, problem(503, "PostgreSQL недоступен"))
			return
		}
		writeJSON(w, 200, map[string]string{"status": "ready"})
	})
	add := func(pattern string, h endpoint, private bool) { mux.HandleFunc(pattern, s.wrap(h, private)) }
	if service == "auth" || service == "all" {
		add("POST /api/auth/register", s.register, false)
		add("POST /api/auth/login", s.login, false)
		add("GET /api/auth/me", s.me, true)
		add("POST /api/auth/logout", s.logout, true)
		add("POST /api/auth/refresh", s.refresh, false)
		add("POST /api/auth/revoke", s.revoke, false)
		add("PATCH /api/auth/settings", s.updateSettings, true)
		s.adminRoutes(add)
	}
	if service == "catalog" || service == "all" {
		add("POST /api/recommendations/events", s.recommendationEvent, true)
		add("POST /api/recommendations/rank", s.rankRecommendations, true)
		add("GET /api/catalog/tracks", s.tracks, true)
		add("PUT /api/catalog/tracks/{track_id}/favorite", s.favorite, true)
		add("DELETE /api/catalog/tracks/{track_id}/favorite", s.favorite, true)
		add("GET /api/catalog/playlists", s.playlists, true)
		add("POST /api/catalog/playlists", s.createPlaylist, true)
		add("GET /api/catalog/playlists/{playlist_id}/tracks", s.playlistTracks, true)
	}
	if service == "stream" || service == "all" {
		add("GET /api/stream/{track_id}", s.stream, true)
	}
	if service == "ingest" || service == "all" {
		add("POST /api/upload/tracks", s.upload, true)
		add("POST /api/upload/zip", s.archive, true)
		add("POST /api/upload/yandex", s.yandexImport, true)
		add("GET /api/upload/imports", s.jobs, true)
		add("POST /api/upload/imports/{job_id}/cancel", s.cancel, true)
	}
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) { respondError(w, problem(404, "Not Found")) })
	return bounded(mux)
}

var dummyOnce sync.Once
var dummyHash string

func dummyPassword() string {
	dummyOnce.Do(func() { dummyHash, _ = security.PasswordHash("not-a-real-account") })
	return dummyHash
}
