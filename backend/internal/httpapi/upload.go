package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"io"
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

// Bounded streaming directly to the media volume, never ParseMultipartForm:
// /tmp is a 16 MiB tmpfs on the VPS and cannot hold multi-GiB archives.
// One upload at a time also bounds disk/CPU competition on a shared host.
var uploadSlot = make(chan struct{}, 1)

type uploadStage struct {
	Path, Name string
	Size       int64
	Fields     url.Values
}

func (s *uploadStage) close() {
	if s.Path != "" {
		_ = os.Remove(s.Path)
	}
}
func (s *Server) stageUpload(w http.ResponseWriter, r *http.Request, limit int64) (stage *uploadStage, err error) {
	controller := http.NewResponseController(w)
	_ = controller.SetReadDeadline(time.Now().Add(30 * time.Minute))
	defer controller.SetReadDeadline(time.Time{})
	if limit <= 0 {
		limit = 512 << 20
	}
	r.Body = http.MaxBytesReader(w, r.Body, limit+(1<<20))
	if err = os.MkdirAll(s.Config.MediaRoot, 0700); err != nil {
		return nil, err
	}
	reader, e := r.MultipartReader()
	if e != nil {
		return nil, problem(422, "Некорректная загрузка")
	}
	stage = &uploadStage{Fields: url.Values{}}
	defer func() {
		if err != nil {
			stage.close()
		}
	}()
	totalFields := 0
	parts := 0
	for {
		part, e := reader.NextPart()
		if e == io.EOF {
			break
		}
		if e != nil {
			return stage, problem(422, "Некорректный multipart")
		}
		parts++
		if parts > 20 || len(part.FormName()) > 64 {
			return stage, problem(413, "Слишком много полей загрузки")
		}
		if part.FileName() == "" {
			data, e := io.ReadAll(io.LimitReader(part, 8193))
			totalFields += len(data)
			if e != nil || len(data) > 8192 || totalFields > 32768 || len(stage.Fields) > 16 {
				return stage, problem(413, "Слишком большие поля загрузки")
			}
			part.Close()
			stage.Fields.Set(part.FormName(), string(data))
			continue
		}
		if part.FormName() != "file" || stage.Path != "" {
			return stage, problem(422, "Нужен ровно один аудиофайл или архив")
		}
		file, e := os.CreateTemp(s.Config.MediaRoot, ".multipart-*")
		if e != nil {
			part.Close()
			return stage, e
		}
		stage.Path = file.Name()
		stage.Name = part.FileName()
		buf := make([]byte, 256*1024)
		checkAt := int64(0)
		for {
			n, readErr := part.Read(buf)
			if n > 0 {
				stage.Size += int64(n)
				if stage.Size > limit {
					err = problem(413, "Превышен лимит файла")
					break
				}
				if stage.Size >= checkAt {
					free, spaceErr := media.FreeSpace(s.Config.MediaRoot)
					if spaceErr != nil {
						err = spaceErr
						break
					}
					if free < 2<<30 {
						err = problem(507, "Недостаточно свободного места")
						break
					}
					checkAt = stage.Size + (4 << 20)
				}
				if _, err = file.Write(buf[:n]); err != nil {
					break
				}
			}
			if readErr == io.EOF {
				break
			}
			if readErr != nil {
				err = problem(422, "Загрузка прервана")
				break
			}
			if r.Context().Err() != nil {
				err = r.Context().Err()
				break
			}
		}
		if closeErr := file.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			return stage, err
		}
		part.Close()
	}
	if stage.Path == "" || stage.Size == 0 {
		return stage, problem(422, "Файл пуст")
	}
	return stage, nil
}

func (s *Server) uploadAdmission(r *http.Request, u domain.User) (func(), error) {
	select {
	case uploadSlot <- struct{}{}:
	default:
		return nil, problem(429, "Другая загрузка уже идёт. Повторите позже")
	}
	release := func() { <-uploadSlot }
	var used int64
	var pending int
	err := s.Store.DB.QueryRowContext(r.Context(), `SELECT COALESCE(SUM(original_bytes+encoded_bytes),0) FROM tracks`).Scan(&used)
	if err == nil {
		err = s.Store.DB.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM import_jobs WHERE status IN ('queued','running','waiting')").Scan(&pending)
	}
	if err != nil {
		release()
		return nil, err
	}
	if used >= 20<<30 || pending >= 2 {
		release()
		return nil, problem(429, "Лимит хранилища или активных импортов достигнут")
	}
	return release, nil
}
func (s *Server) upload(w http.ResponseWriter, r *http.Request, u domain.User) error {
	release, err := s.uploadAdmission(r, u)
	if err != nil {
		return err
	}
	defer release()
	stage, err := s.stageUpload(w, r, s.Config.MaxUploadBytes)
	if err != nil {
		return err
	}
	defer stage.close()
	if !allowed[strings.ToLower(filepath.Ext(stage.Name))] {
		return problem(415, "Выберите аудиофайл: MP3, FLAC, WAV, M4A, Ogg или Opus")
	}
	title, artist := stage.Fields.Get("title"), stage.Fields.Get("artist")
	if !validString(title, 1, 200) || !validString(artist, 0, 200) || strings.TrimSpace(title) == "" {
		return problem(422, "Введите название")
	}
	title = strings.TrimSpace(title)
	artist = strings.TrimSpace(artist)
	if artist == "" {
		artist = "Неизвестный исполнитель"
	}
	bitrate := 96
	if raw := stage.Fields.Get("bitrate"); raw != "" {
		bitrate, err = strconv.Atoi(raw)
		if err != nil {
			return problem(422, "Некорректный битрейт")
		}
	}
	if bitrate != 64 && bitrate != 96 && bitrate != 128 && bitrate != 160 && bitrate != 192 {
		return problem(422, "Допустимый битрейт Opus: 64, 96, 128, 160, 192")
	}
	id := domain.ID()
	target, _ := media.Path(s.Config.MediaRoot, id, ".source")
	if err = os.MkdirAll(s.Config.MediaRoot, 0700); err != nil {
		return err
	}
	n := stage.Size
	if err = os.Rename(stage.Path, target); err != nil {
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
	release, err := s.uploadAdmission(r, u)
	if err != nil {
		return err
	}
	defer release()
	stage, err := s.stageUpload(w, r, 8<<30)
	if err != nil {
		return err
	}
	defer stage.close()
	if strings.ToLower(filepath.Ext(stage.Name)) != ".zip" {
		return problem(415, "Выберите ZIP с MP3")
	}
	name := stage.Fields.Get("playlist_name")
	if !validString(name, 0, 200) {
		return problem(422, "Слишком длинное название")
	}
	name = strings.TrimSpace(name)
	if name == "" {
		name = domain.Clip(strings.TrimSuffix(stage.Name, filepath.Ext(stage.Name)), 200)
	}
	id := domain.ID()
	target, _ := media.Path(s.Config.MediaRoot, id, ".zip")
	if err = os.MkdirAll(s.Config.MediaRoot, 0700); err != nil {
		return err
	}
	if err = os.Rename(stage.Path, target); err != nil {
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
