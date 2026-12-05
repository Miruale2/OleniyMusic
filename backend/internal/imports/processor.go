// Package imports runs durable ZIP and Yandex jobs separately from HTTP handlers.
package imports

import (
	"archive/zip"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
	"github.com/Miruale2/OleniyMusic/backend/internal/yandex"
	"io"
	"os"
	"path"
	"strings"
	"time"
)

type Processor struct {
	Store  *store.Store
	Root   string
	Cipher *security.Fernet
	Yandex yandex.Provider
}
type payload struct {
	Name             string `json:"name"`
	DeviceCode       string `json:"device_code"`
	Token            string `json:"token"`
	Interval         int    `json:"interval"`
	IncludePlaylists bool   `json:"include_playlists"`
}

func (p *Processor) patch(ctx context.Context, id string, v map[string]any) error {
	return p.Store.PatchJob(ctx, id, v)
}
func (p *Processor) Process(ctx context.Context, id string) error {
	j, err := p.Store.Job(ctx, id)
	if err != nil {
		return err
	}
	if j.Status == "cancelled" {
		p.remove(id, ".zip")
		return nil
	}
	if j.Status == "done" || j.Status == "partial" || j.Status == "failed" {
		return nil
	}
	switch j.Kind {
	case "zip":
		err = p.unzip(ctx, j)
	case "yandex":
		err = p.yandex(ctx, j)
	default:
		err = errors.New("unsupported import kind")
	}
	if errors.Is(err, store.ErrCancelled) {
		p.remove(id, ".zip")
		return nil
	}
	if err != nil {
		p.remove(id, ".zip")
		e := p.patch(ctx, id, map[string]any{"status": "failed", "payload_enc": "", "lease_until": nil, "message": "Импорт не завершён. Проверьте место, доступность источника и повторите вход при необходимости."})
		if errors.Is(e, store.ErrCancelled) {
			return nil
		}
		return e
	}
	return nil
}
func (p *Processor) remove(id, suffix string) {
	if filename, err := media.Path(p.Root, id, suffix); err == nil {
		os.Remove(filename)
	}
}
func (p *Processor) existing(ctx context.Context, j domain.Job, key string) (string, error) {
	var id string
	err := p.Store.DB.QueryRowContext(ctx, "SELECT track_id FROM source_tracks WHERE owner_id=$1 AND provider=$2 AND external_id=$3", j.OwnerID, j.Kind, key).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
}
func (p *Processor) add(ctx context.Context, j domain.Job, key, staging, title, artist, album string) (string, error) {
	if id, err := p.existing(ctx, j, key); err != nil || id != "" {
		return id, err
	}
	id := domain.ID()
	dest, err := media.Path(p.Root, id, ".source")
	if err != nil {
		return "", err
	}
	if err = os.Rename(staging, dest); err != nil {
		return "", err
	}
	committed := false
	defer func() {
		if !committed {
			os.Remove(dest)
		}
	}()
	info, err := os.Stat(dest)
	if err != nil {
		return "", err
	}
	if title == "" {
		title = key
	}
	if artist == "" {
		artist = "Неизвестный исполнитель"
	}
	t := domain.Track{ID: id, OwnerID: j.OwnerID, Title: domain.Clip(title, 200), Artist: domain.Clip(artist, 200), Album: domain.Clip(album, 200), Status: "queued", Bitrate: 96, OriginalBytes: info.Size()}
	tx, err := p.Store.DB.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	if err = store.InsertTrack(ctx, tx, t); err != nil {
		return "", err
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO source_tracks(owner_id,provider,external_id,track_id) VALUES($1,$2,$3,$4)", j.OwnerID, j.Kind, key, id)
	if store.Duplicate(err) {
		tx.Rollback()
		return p.existing(ctx, j, key)
	}
	if err != nil {
		return "", err
	}
	if err = tx.Commit(); err != nil {
		return "", err
	}
	committed = true
	return id, nil
}
func (p *Processor) unzip(ctx context.Context, j domain.Job) error {
	filename, err := media.Path(p.Root, j.ID, ".zip")
	if err != nil {
		return err
	}
	defer os.Remove(filename)
	if err = boundedZip(filename); err != nil {
		return err
	}
	var data payload
	if err = json.Unmarshal([]byte(j.Payload), &data); err != nil {
		return err
	}
	playlist, err := p.Store.PlaylistFor(ctx, j.OwnerID, data.Name, "zip:"+j.ID)
	if err != nil {
		return err
	}
	z, err := zip.OpenReader(filename)
	if err != nil {
		return err
	}
	defer z.Close()
	entries := []*zip.File{}
	for _, f := range z.File {
		if !f.FileInfo().IsDir() && strings.EqualFold(path.Ext(f.Name), ".mp3") {
			entries = append(entries, f)
		}
	}
	if len(entries) == 0 || len(entries) > 50000 {
		return errors.New("invalid ZIP entry count")
	}
	if err = p.patch(ctx, j.ID, map[string]any{"total": len(entries)}); err != nil {
		return err
	}
	imported, skipped := 0, 0
	report := []map[string]string{}
	for pos, entry := range entries {
		if err = p.patch(ctx, j.ID, map[string]any{"message": "Распаковка MP3"}); err != nil {
			return err
		}
		key := fmt.Sprintf("%s:%d", j.ID, pos)
		id, err := p.existing(ctx, j, key)
		if err != nil {
			return err
		}
		if id == "" {
			staging, _ := media.Path(p.Root, j.ID, ".entry")
			entryErr := p.extract(ctx, j.ID, entry, staging)
			if entryErr == nil {
				_, tags, e := media.Probe(ctx, staging)
				entryErr = e
				if e == nil {
					title := tags["title"]
					if title == "" {
						title = strings.TrimSuffix(path.Base(entry.Name), path.Ext(entry.Name))
					}
					id, entryErr = p.add(ctx, j, key, staging, title, tags["artist"], tags["album"])
				}
			}
			os.Remove(staging)
			if entryErr != nil {
				var diskErr *os.PathError
				if errors.Is(entryErr, store.ErrCancelled) || errors.As(entryErr, &diskErr) || ctx.Err() != nil {
					return entryErr
				}
				skipped++
				if len(report) < 500 {
					report = append(report, map[string]string{"file": domain.Clip(entry.Name, 300), "reason": "Файл не удалось импортировать"})
				}
			}
		}
		if id != "" {
			if err = p.Store.Link(ctx, playlist, id, pos); err != nil {
				return err
			}
			imported++
		}
		encoded, _ := json.Marshal(report)
		if err = p.patch(ctx, j.ID, map[string]any{"processed": pos + 1, "imported": imported, "skipped": skipped, "report": string(encoded)}); err != nil {
			return err
		}
	}
	status := "done"
	if skipped > 0 {
		status = "partial"
	}
	return p.patch(ctx, j.ID, map[string]any{"status": status, "payload_enc": "", "lease_until": nil, "message": fmt.Sprintf("Добавлено в плейлист: %d. Пропущено: %d", imported, skipped)})
}
func (p *Processor) extract(ctx context.Context, id string, entry *zip.File, target string) error {
	if entry.Flags&1 != 0 || entry.Mode()&os.ModeSymlink != 0 || entry.UncompressedSize64 == 0 || (entry.UncompressedSize64 > 32*1024*1024 && entry.UncompressedSize64/max(1, entry.CompressedSize64) > 1000) {
		return errors.New("unsafe ZIP entry")
	}
	free, err := media.FreeSpace(p.Root)
	if err != nil {
		return err
	}
	if free < 2<<30 || entry.UncompressedSize64 > free-(2<<30) {
		return &os.PathError{Op: "extract", Path: target, Err: errors.New("insufficient disk space")}
	}
	reader, err := entry.Open()
	if err != nil {
		return err
	}
	defer reader.Close()
	out, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer out.Close()
	buf := make([]byte, 256*1024)
	last := time.Now()
	var written uint64
	for {
		n, e := reader.Read(buf)
		if n > 0 {
			written += uint64(n)
			if written > entry.UncompressedSize64 {
				return errors.New("invalid ZIP size")
			}
			if _, err = out.Write(buf[:n]); err != nil {
				return err
			}
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if time.Since(last) > 10*time.Second {
			if err = p.patch(ctx, id, map[string]any{"message": "Распаковка MP3"}); err != nil {
				return err
			}
			last = time.Now()
		}
		if e == io.EOF {
			break
		}
		if e != nil {
			return e
		}
	}
	if written != entry.UncompressedSize64 {
		return errors.New("invalid ZIP size")
	}
	return out.Close()
}
func (p *Processor) yandex(ctx context.Context, j domain.Job) error {
	if p.Cipher == nil {
		return errors.New("Yandex encryption is not configured")
	}
	var data payload
	if err := p.Cipher.Decrypt(j.Payload, &data); err != nil {
		return err
	}
	if j.Status == "waiting" {
		if !j.ExpiresAt.Valid || j.ExpiresAt.Time.Before(time.Now().UTC()) {
			return errors.New("device code expired")
		}
		token, err := p.Yandex.Poll(ctx, data.DeviceCode)
		if err != nil {
			return err
		}
		if token == "" {
			return p.patch(ctx, j.ID, map[string]any{"next_poll": time.Now().UTC().Add(time.Duration(max(5, data.Interval)) * time.Second), "lease_until": nil})
		}
		encrypted, err := p.Cipher.Encrypt(payload{Token: token, IncludePlaylists: data.IncludePlaylists})
		if err != nil {
			return err
		}
		return p.patch(ctx, j.ID, map[string]any{"status": "queued", "payload_enc": encrypted, "next_poll": nil, "lease_until": nil, "user_code": "", "verification_url": ""})
	}
	collections, err := p.Yandex.Collections(ctx, data.Token, data.IncludePlaylists)
	if err != nil {
		return err
	}
	total := 0
	for _, c := range collections {
		total += len(c.Tracks)
	}
	if err = p.patch(ctx, j.ID, map[string]any{"total": total, "processed": 0, "imported": 0, "skipped": 0, "message": "Перенос из Яндекс Музыки"}); err != nil {
		return err
	}
	processed, imported, skipped := 0, 0, 0
	report := []map[string]string{}
	for _, collection := range collections {
		playlist, err := p.Store.PlaylistFor(ctx, j.OwnerID, collection.Title, "yandex:"+collection.Key)
		if err != nil {
			return err
		}
		for offset := 0; offset < len(collection.Tracks); offset += 50 {
			if err = p.patch(ctx, j.ID, map[string]any{"message": "Перенос: " + domain.Clip(collection.Title, 150)}); err != nil {
				return err
			}
			batch := collection.Tracks[offset:min(offset+50, len(collection.Tracks))]
			tracks, _ := p.Yandex.Tracks(ctx, data.Token, batch)
			for index, ref := range batch {
				key := string(ref.ID)
				id, err := p.existing(ctx, j, key)
				if err != nil {
					return err
				}
				staging, _ := media.Path(p.Root, j.ID, ".download")
				if id == "" {
					remote, ok := tracks[key]
					var itemErr error
					if !ok || !remote.Available {
						itemErr = errors.New("track unavailable")
					} else {
						itemErr = p.Yandex.Download(ctx, data.Token, remote, staging, func() error {
							return p.patch(ctx, j.ID, map[string]any{"message": "Скачивание трека из Яндекса"})
						})
						if itemErr == nil {
							if err = p.patch(ctx, j.ID, map[string]any{}); err != nil {
								os.Remove(staging)
								return err
							}
							id, itemErr = p.add(ctx, j, key, staging, remote.Title, remote.Artist(), remote.Album())
						}
					}
					os.Remove(staging)
					if itemErr != nil {
						var diskErr *os.PathError
						if errors.Is(itemErr, store.ErrCancelled) || errors.As(itemErr, &diskErr) || ctx.Err() != nil {
							return itemErr
						}
						skipped++
						if len(report) < 500 {
							report = append(report, map[string]string{"id": key, "reason": "Полный MP3 недоступен или ошибка API"})
						}
					}
				}
				if id != "" {
					if err = p.Store.Link(ctx, playlist, id, offset+index); err != nil {
						return err
					}
					imported++
				}
				processed++
				encoded, _ := json.Marshal(report)
				if err = p.patch(ctx, j.ID, map[string]any{"processed": processed, "imported": imported, "skipped": skipped, "report": string(encoded)}); err != nil {
					return err
				}
			}
		}
	}
	status := "done"
	if skipped > 0 {
		status = "partial"
	}
	return p.patch(ctx, j.ID, map[string]any{"status": status, "payload_enc": "", "lease_until": nil, "message": fmt.Sprintf("Перенос завершён. Добавлено: %d, пропущено: %d", imported, skipped)})
}
