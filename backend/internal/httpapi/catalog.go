package httpapi

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
)

func pagination(r *http.Request, defaultLimit int) (limit, offset int, err error) {
	limit = defaultLimit
	if r.URL.Query().Has("limit") {
		limit, err = strconv.Atoi(r.URL.Query().Get("limit"))
		if err != nil || limit < 1 || limit > 200 {
			return 0, 0, problem(422, "Некорректный limit")
		}
	}
	if r.URL.Query().Has("offset") {
		offset, err = strconv.Atoi(r.URL.Query().Get("offset"))
		if err != nil || offset < 0 {
			return 0, 0, problem(422, "Некорректный offset")
		}
	}
	return limit, offset, nil
}
func (s *Server) tracks(w http.ResponseWriter, r *http.Request, u domain.User) error {
	limit, offset, err := pagination(r, 100)
	if err != nil {
		return err
	}
	q := r.URL.Query().Get("q")
	if !validString(q, 0, 200) {
		return problem(422, "Слишком длинный запрос")
	}
	favorites := false
	if raw := r.URL.Query().Get("favorites"); raw != "" {
		switch strings.ToLower(raw) {
		case "true", "1", "yes", "on", "t", "y":
			favorites = true
		case "false", "0", "no", "off", "f", "n":
		default:
			return problem(422, "Некорректный favorites")
		}
	}
	items, total, err := s.Store.Tracks(r.Context(), u.ID, q, "", favorites, limit, offset)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "total": total, "limit": limit, "offset": offset})
	return nil
}
func (s *Server) favorite(w http.ResponseWriter, r *http.Request, u domain.User) error {
	id := r.PathValue("track_id")
	if _, err := s.Store.OwnedTrack(r.Context(), id, u.ID); errors.Is(err, sql.ErrNoRows) {
		return problem(404, "Трек не найден")
	} else if err != nil {
		return err
	}
	liked := r.Method == http.MethodPut
	var err error
	if liked {
		_, err = s.Store.DB.ExecContext(r.Context(), "INSERT INTO favorites(user_id,track_id) VALUES(?,?) ON DUPLICATE KEY UPDATE track_id=track_id", u.ID, id)
	} else {
		_, err = s.Store.DB.ExecContext(r.Context(), "DELETE FROM favorites WHERE user_id=? AND track_id=?", u.ID, id)
	}
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"liked": liked})
	return nil
}
func (s *Server) playlists(w http.ResponseWriter, r *http.Request, u domain.User) error {
	rows, err := s.Store.DB.QueryContext(r.Context(), `SELECT p.id,p.title,COUNT(pi.track_id),COALESCE(p.source_key,'upload') FROM playlists p LEFT JOIN playlist_items pi ON pi.playlist_id=p.id WHERE p.owner_id=? GROUP BY p.id ORDER BY p.created_at DESC,p.id`, u.ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	items := make([]map[string]any, 0)
	for rows.Next() {
		var id, title, source string
		var count int
		if err = rows.Scan(&id, &title, &count, &source); err != nil {
			return err
		}
		items = append(items, map[string]any{"id": id, "title": title, "count": count, "source": source})
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}
func (s *Server) createPlaylist(w http.ResponseWriter, r *http.Request, u domain.User) error {
	var b struct {
		Title string `json:"title"`
	}
	if err := decodeJSON(w, r, &b); err != nil {
		return err
	}
	if !validString(b.Title, 1, 200) || strings.TrimSpace(b.Title) == "" {
		return problem(422, "Введите название")
	}
	id := domain.ID()
	title := strings.TrimSpace(b.Title)
	if _, err := s.Store.DB.ExecContext(r.Context(), "INSERT INTO playlists(id,owner_id,title,created_at) VALUES(?,?,?,?)", id, u.ID, title, time.Now().UTC()); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]any{"id": id, "title": title, "count": 0})
	return nil
}
func (s *Server) playlistTracks(w http.ResponseWriter, r *http.Request, u domain.User) error {
	limit, offset, err := pagination(r, 200)
	if err != nil {
		return err
	}
	id := r.PathValue("playlist_id")
	var exists int
	err = s.Store.DB.QueryRowContext(r.Context(), "SELECT 1 FROM playlists WHERE id=? AND owner_id=?", id, u.ID).Scan(&exists)
	if errors.Is(err, sql.ErrNoRows) {
		return problem(404, "Плейлист не найден")
	}
	if err != nil {
		return err
	}
	items, total, err := s.Store.Tracks(r.Context(), u.ID, "", id, false, limit, offset)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "total": total})
	return nil
}
