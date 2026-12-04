package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

var allowed = map[string]bool{".mp3": true, ".wav": true, ".flac": true, ".aac": true, ".m4a": true, ".ogg": true, ".opus": true, ".webm": true, ".aiff": true, ".wma": true}

func (s *Server) multipart(w http.ResponseWriter, r *http.Request, limit int64) (multipart.File, *multipart.FileHeader, error) {
	if limit > 0 {
		r.Body = http.MaxBytesReader(w, r.Body, limit+1024*1024)
	}
	if err := r.ParseMultipartForm(1024 * 1024); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			return nil, nil, problem(413, "Превышен настроенный администратором лимит")
		}
		return nil, nil, problem(422, "Некорректная загрузка")
	}
	f, h, err := r.FormFile("file")
	if err != nil {
		return nil, nil, problem(422, "Выберите файл")
	}
	return f, h, nil
}
func (s *Server) upload(w http.ResponseWriter, r *http.Request, u domain.User) error {
	f, h, err := s.multipart(w, r, s.Config.MaxUploadBytes)
	if r.MultipartForm != nil {
		defer r.MultipartForm.RemoveAll()
	}
	if err != nil {
		return err
	}
	defer f.Close()
	if !allowed[strings.ToLower(filepath.Ext(h.Filename))] {
		return problem(415, "Выберите аудиофайл: MP3, FLAC, WAV, M4A, Ogg или Opus")
	}
	title, artist := r.FormValue("title"), r.FormValue("artist")
	if !validString(title, 1, 200) || !validString(artist, 0, 200) || strings.TrimSpace(title) == "" {
		return problem(422, "Введите название")
	}
	title = strings.TrimSpace(title)
	artist = strings.TrimSpace(artist)
	if artist == "" {
		artist = "Неизвестный исполнитель"
	}
	bitrate := 96
	if raw := r.FormValue("bitrate"); raw != "" {
		bitrate, err = strconv.Atoi(raw)
		if err != nil {
			return problem(422, "Некорректный битрейт")
		}
	}
	if bitrate != 64 && bitrate != 96 && bitrate != 128 && bitrate != 160 && bitrate != 192 {
		return problem(422, "Допустимый битрейт Opus: 64, 96, 128, 160, 192")
	}
	id := domain.ID()
	temp, _ := media.Path(s.Config.MediaRoot, id, ".upload")
	target, _ := media.Path(s.Config.MediaRoot, id, ".source")
	if err = os.MkdirAll(s.Config.MediaRoot, 0700); err != nil {
		return err
	}
	defer os.Remove(temp)
	n, err := media.Save(f, temp, s.Config.MaxUploadBytes)
	if errors.Is(err, media.ErrTooLarge) {
		return problem(413, "Превышен настроенный администратором лимит")
	}
	if err != nil {
		return err
	}
	if n == 0 {
		return problem(422, "Файл пуст")
	}
	if err = os.Rename(temp, target); err != nil {
		return err
	}
	t := domain.Track{ID: id, OwnerID: u.ID, Title: title, Artist: artist, Album: "", Status: "queued", Bitrate: bitrate, OriginalBytes: n}
	t.Presentation()
	if err = s.Store.CreateTrack(r.Context(), t); err != nil {
		os.Remove(target)
		return err
	}
	writeJSON(w, 202, t)
	return nil
}
func (s *Server) archive(w http.ResponseWriter, r *http.Request, u domain.User) error {
	f, h, err := s.multipart(w, r, 0)
	if r.MultipartForm != nil {
		defer r.MultipartForm.RemoveAll()
	}
	if err != nil {
		return err
	}
	defer f.Close()
	if strings.ToLower(filepath.Ext(h.Filename)) != ".zip" {
		return problem(415, "Выберите ZIP с MP3")
	}
	name := r.FormValue("playlist_name")
	if !validString(name, 0, 200) {
		return problem(422, "Слишком длинное название")
	}
	name = strings.TrimSpace(name)
	if name == "" {
		name = domain.Clip(strings.TrimSuffix(h.Filename, filepath.Ext(h.Filename)), 200)
	}
	id := domain.ID()
	temp, _ := media.Path(s.Config.MediaRoot, id, ".upload")
	target, _ := media.Path(s.Config.MediaRoot, id, ".zip")
	if err = os.MkdirAll(s.Config.MediaRoot, 0700); err != nil {
		return err
	}
	defer os.Remove(temp)
	if _, err = media.Save(f, temp, 0); err != nil {
		return err
	}
	if err = os.Rename(temp, target); err != nil {
		return err
	}
	payload, _ := json.Marshal(map[string]string{"name": name})
	j := domain.Job{ID: id, OwnerID: u.ID, Kind: "zip", Status: "queued", Payload: string(payload), Report: json.RawMessage("[]")}
	if err = s.Store.CreateJob(r.Context(), j, nil); err != nil {
		os.Remove(target)
		return err
	}
	writeJSON(w, 202, j)
	return nil
}
func (s *Server) jobs(w http.ResponseWriter, r *http.Request, u domain.User) error {
	rows, err := s.Store.DB.QueryContext(r.Context(), "SELECT "+store.JobColumns+" FROM import_jobs WHERE owner_id=$1 ORDER BY created_at DESC,id LIMIT 30", u.ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	items := []domain.Job{}
	for rows.Next() {
		j, e := store.ScanJob(rows)
		if e != nil {
			return e
		}
		items = append(items, j)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}
func (s *Server) cancel(w http.ResponseWriter, r *http.Request, u domain.User) error {
	j, remove, err := s.Store.CancelJob(r.Context(), r.PathValue("job_id"), u.ID)
	if errors.Is(err, sql.ErrNoRows) {
		return problem(404, "Импорт не найден")
	}
	if err != nil {
		return err
	}
	if remove {
		path, e := media.Path(s.Config.MediaRoot, j.ID, ".zip")
		if e == nil {
			os.Remove(path)
		}
	}
	writeJSON(w, 200, j)
	return nil
}
func (s *Server) yandexImport(w http.ResponseWriter, r *http.Request, u domain.User) error {
	var b struct {
		IncludePlaylists bool `json:"include_playlists"`
	}
	b.IncludePlaylists = true
	if err := decodeJSON(w, r, &b); err != nil {
		return err
	}
	if s.Cipher == nil {
		return problem(503, "Импорт Яндекса не настроен: запустите configure.py и обновите Secret")
	}
	// Lock the owner row to serialize concurrent starts, including across replicas.
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var owner string
	if err = tx.QueryRowContext(r.Context(), "SELECT id FROM users WHERE id=$1 FOR UPDATE", u.ID).Scan(&owner); err != nil {
		return err
	}
	var count int
	if err = tx.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM import_jobs WHERE owner_id=$1 AND kind='yandex' AND status IN ('waiting','queued','running')", u.ID).Scan(&count); err != nil {
		return err
	}
	if count > 0 {
		return problem(409, "Импорт Яндекса уже запущен")
	}
	code, err := s.Yandex.RequestCode(r.Context())
	if err != nil {
		return problem(503, "Яндекс недоступен. Попробуйте позже")
	}
	parsed, err := url.Parse(code.VerificationURL)
	hosts := map[string]bool{"ya.ru": true, "oauth.yandex.ru": true, "oauth.yandex.com": true, "passport.yandex.ru": true, "passport.yandex.com": true}
	if err != nil || parsed.Scheme != "https" || !hosts[parsed.Hostname()] || parsed.User != nil {
		return problem(503, "Яндекс вернул неподдерживаемый адрес подтверждения")
	}
	payload, err := s.Cipher.Encrypt(map[string]any{"device_code": code.DeviceCode, "interval": max(5, code.Interval), "include_playlists": b.IncludePlaylists})
	if err != nil {
		return err
	}
	j := domain.Job{ID: domain.ID(), OwnerID: u.ID, Kind: "yandex", Status: "waiting", Payload: payload, UserCode: code.UserCode, VerificationURL: code.VerificationURL, Report: json.RawMessage("[]")}
	now := time.Now().UTC()
	_, err = tx.ExecContext(r.Context(), `INSERT INTO import_jobs(id,owner_id,kind,status,payload_enc,user_code,verification_url,expires_at,next_poll,total,processed,imported,skipped,attempts,message,report,created_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,0,0,0,0,0,'','[]',$10)`, j.ID, j.OwnerID, j.Kind, j.Status, j.Payload, j.UserCode, j.VerificationURL, now.Add(time.Duration(code.ExpiresIn)*time.Second), now, now)
	if err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 202, j)
	return nil
}
