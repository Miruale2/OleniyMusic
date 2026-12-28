package store

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
)

type Scanner interface{ Scan(...any) error }

const TrackColumns = "t.id,t.owner_id,t.title,t.artist,t.album,t.status,t.bitrate,t.duration_ms,t.original_bytes,t.encoded_bytes,t.error," +
	"COALESCE((SELECT MIN(st.provider) FROM source_tracks st WHERE st.owner_id=t.owner_id AND st.track_id=t.id),'')," +
	"COALESCE((SELECT MIN(st.external_id) FROM source_tracks st WHERE st.owner_id=t.owner_id AND st.track_id=t.id AND st.provider='yandex'),'')"

func ScanTrack(r Scanner) (domain.Track, error) {
	var t domain.Track
	err := r.Scan(&t.ID, &t.OwnerID, &t.Title, &t.Artist, &t.Album, &t.Status, &t.Bitrate, &t.DurationMS, &t.OriginalBytes, &t.EncodedBytes, &t.Error, &t.SourceProvider, &t.YandexID)
	t.Presentation()
	return t, err
}
func (s *Store) OwnedTrack(ctx context.Context, id, owner string) (domain.Track, error) {
	return ScanTrack(s.DB.QueryRowContext(ctx, "SELECT "+TrackColumns+" FROM tracks t WHERE t.id=$1 AND t.owner_id=$2", id, owner))
}
func InsertTrack(ctx context.Context, tx *sql.Tx, t domain.Track) error {
	if _, err := tx.ExecContext(ctx, "SELECT pg_advisory_xact_lock(726043323)"); err != nil {
		return err
	}
	var used int64
	if err := tx.QueryRowContext(ctx, "SELECT COALESCE(SUM(original_bytes+encoded_bytes),0) FROM tracks").Scan(&used); err != nil {
		return err
	}
	if used+t.OriginalBytes > 20<<30 {
		return fmt.Errorf("shared media quota exceeded")
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO tracks(id,owner_id,title,artist,album,status,bitrate,duration_ms,original_bytes,encoded_bytes,attempts,error,created_at) VALUES($1,$2,$3,$4,$5,$6,$7,0,$8,0,0,'',$9)`, t.ID, t.OwnerID, t.Title, t.Artist, t.Album, t.Status, t.Bitrate, t.OriginalBytes, time.Now().UTC())
	return err
}
func (s *Store) CreateTrack(ctx context.Context, t domain.Track) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = InsertTrack(ctx, tx, t); err != nil {
		return err
	}
	return tx.Commit()
}
func (s *Store) Tracks(ctx context.Context, owner, q, playlist string, favorites bool, limit, offset int) ([]domain.Track, int, error) {
	where := " WHERE t.owner_id=$1"
	args := []any{owner}
	if q = strings.TrimSpace(q); q != "" {
		escaped := strings.NewReplacer("!", "!!", "%", "!%", "_", "!_").Replace(q)
		where += fmt.Sprintf(" AND (LOWER(t.title) LIKE LOWER($%d) ESCAPE '!' OR LOWER(t.artist) LIKE LOWER($%d) ESCAPE '!')", len(args)+1, len(args)+2)
		args = append(args, "%"+escaped+"%", "%"+escaped+"%")
	}
	if favorites {
		where += " AND EXISTS(SELECT 1 FROM favorites f WHERE f.user_id=t.owner_id AND f.track_id=t.id)"
	}
	from := " FROM tracks t"
	order := " ORDER BY t.created_at DESC,t.id"
	if playlist != "" {
		from += " JOIN playlist_items pi ON pi.track_id=t.id"
		where += fmt.Sprintf(" AND pi.playlist_id=$%d", len(args)+1)
		args = append(args, playlist)
		order = " ORDER BY pi.position,t.id"
	}
	var total int
	if err := s.DB.QueryRowContext(ctx, "SELECT COUNT(*)"+from+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	rows, err := s.DB.QueryContext(ctx, "SELECT "+TrackColumns+from+where+order+fmt.Sprintf(" LIMIT $%d OFFSET $%d", len(args)+1, len(args)+2), append(args, limit, offset)...)
	if err != nil {
		return nil, 0, err
	}
	items := make([]domain.Track, 0)
	for rows.Next() {
		t, err := ScanTrack(rows)
		if err != nil {
			rows.Close()
			return nil, 0, err
		}
		items = append(items, t)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, 0, err
	}
	liked, err := s.DB.QueryContext(ctx, "SELECT track_id FROM favorites WHERE user_id=$1", owner)
	if err != nil {
		return nil, 0, err
	}
	defer liked.Close()
	ids := map[string]bool{}
	for liked.Next() {
		var id string
		if err = liked.Scan(&id); err != nil {
			return nil, 0, err
		}
		ids[id] = true
	}
	for i := range items {
		items[i].Liked = ids[items[i].ID]
	}
	return items, total, liked.Err()
}
func (s *Store) PlaylistFor(ctx context.Context, owner, title, source string) (string, error) {
	id := domain.ID()
	_, err := s.DB.ExecContext(ctx, `INSERT INTO playlists(id,owner_id,title,source_key,created_at) VALUES($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING`, id, owner, domain.Clip(title, 200), source, time.Now().UTC())
	if err != nil {
		return "", err
	}
	err = s.DB.QueryRowContext(ctx, "SELECT id FROM playlists WHERE owner_id=$1 AND source_key=$2", owner, source).Scan(&id)
	return id, err
}
func (s *Store) Link(ctx context.Context, playlist, track string, position int) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO playlist_items(playlist_id,track_id,position) VALUES($1,$2,$3) ON CONFLICT DO NOTHING`, playlist, track, position)
	return err
}
