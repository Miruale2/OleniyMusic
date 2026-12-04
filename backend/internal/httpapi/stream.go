package httpapi

import (
	"database/sql"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
)

func (s *Server) stream(w http.ResponseWriter, r *http.Request, u domain.User) error {
	t, err := s.Store.OwnedTrack(r.Context(), r.PathValue("track_id"), u.ID)
	if errors.Is(err, sql.ErrNoRows) {
		return problem(404, "Трек не найден")
	}
	if err != nil {
		return err
	}
	if t.Status != "ready" {
		return problem(409, "Трек ещё обрабатывается")
	}
	path, err := media.Path(s.Config.MediaRoot, t.ID, ".opus")
	if err != nil {
		return problem(404, "Трек не найден")
	}
	f, err := os.Open(path)
	if err != nil {
		return problem(503, "Аудиофайл временно недоступен")
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	size := info.Size()
	etag := fmt.Sprintf(`"%s-%d"`, t.ID, size)
	rangeHeader := r.Header.Get("Range")
	if v := r.Header.Get("If-Range"); v != "" && v != etag {
		rangeHeader = ""
	}
	start, end, partial, err := media.ByteRange(rangeHeader, size)
	if err != nil {
		w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
		w.WriteHeader(416)
		return nil
	}
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Length", strconv.FormatInt(max(0, end-start+1), 10))
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("ETag", etag)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Type", "audio/ogg")
	status := 200
	if partial {
		status = 206
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
	}
	w.WriteHeader(status)
	if r.Method != http.MethodHead {
		_, _ = io.Copy(w, io.NewSectionReader(f, start, max(0, end-start+1)))
	}
	return nil
}
