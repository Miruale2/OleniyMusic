package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
)

var ErrCancelled = errors.New("import cancelled")

const JobColumns = "id,owner_id,kind,status,payload_enc,user_code,verification_url,expires_at,lease_until,total,processed,imported,skipped,message,report"

func ScanJob(r Scanner) (domain.Job, error) {
	var j domain.Job
	var report string
	err := r.Scan(&j.ID, &j.OwnerID, &j.Kind, &j.Status, &j.Payload, &j.UserCode, &j.VerificationURL, &j.ExpiresAt, &j.LeaseUntil, &j.Total, &j.Processed, &j.Imported, &j.Skipped, &j.Message, &report)
	if report == "" {
		report = "[]"
	}
	j.Report = []byte(report)
	return j, err
}
func (s *Store) Job(ctx context.Context, id string) (domain.Job, error) {
	return ScanJob(s.DB.QueryRowContext(ctx, "SELECT "+JobColumns+" FROM import_jobs WHERE id=$1", id))
}
func (s *Store) CreateJob(ctx context.Context, j domain.Job, nextPoll any) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO import_jobs(id,owner_id,kind,status,payload_enc,user_code,verification_url,expires_at,next_poll,total,processed,imported,skipped,attempts,message,report,created_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,0,0,0,0,0,'','[]',$10)`, j.ID, j.OwnerID, j.Kind, j.Status, j.Payload, j.UserCode, j.VerificationURL, j.ExpiresAt, nextPoll, time.Now().UTC())
	return err
}
func (s *Store) PatchJob(ctx context.Context, id string, values map[string]any) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var status string
	if err = tx.QueryRowContext(ctx, "SELECT status FROM import_jobs WHERE id=$1 FOR UPDATE", id).Scan(&status); err != nil {
		return err
	}
	if status == "cancelled" {
		return ErrCancelled
	}
	// Only internal callers supply keys; keep a whitelist to make the SQL boundary explicit.
	allowed := map[string]bool{"status": true, "payload_enc": true, "next_poll": true, "lease_until": true, "user_code": true, "verification_url": true, "total": true, "processed": true, "imported": true, "skipped": true, "message": true, "report": true}
	keys := make([]string, 0, len(values))
	for key := range values {
		if !allowed[key] {
			return fmt.Errorf("invalid job field")
		}
		keys = append(keys, key)
	}
	sort.Strings(keys)
	sets := []string{}
	args := []any{}
	if _, explicit := values["lease_until"]; !explicit {
		sets = append(sets, "lease_until=$1")
		args = append(args, time.Now().UTC().Add(5*time.Minute))
	}
	for _, k := range keys {
		sets = append(sets, fmt.Sprintf("%s=$%d", k, len(args)+1))
		args = append(args, values[k])
	}
	args = append(args, id)
	if _, err = tx.ExecContext(ctx, "UPDATE import_jobs SET "+strings.Join(sets, ",")+fmt.Sprintf(" WHERE id=$%d", len(args)), args...); err != nil {
		return err
	}
	return tx.Commit()
}
func (s *Store) CancelJob(ctx context.Context, id, owner string) (domain.Job, bool, error) {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return domain.Job{}, false, err
	}
	defer tx.Rollback()
	j, err := ScanJob(tx.QueryRowContext(ctx, "SELECT "+JobColumns+" FROM import_jobs WHERE id=$1 AND owner_id=$2 FOR UPDATE", id, owner))
	if err != nil {
		return j, false, err
	}
	remove := false
	if j.Status == "waiting" || j.Status == "queued" || j.Status == "running" {
		remove = j.Kind == "zip" && (!j.LeaseUntil.Valid || j.LeaseUntil.Time.Before(time.Now().UTC()))
		_, err = tx.ExecContext(ctx, "UPDATE import_jobs SET status='cancelled',payload_enc='' WHERE id=$1", id)
		if err != nil {
			return j, false, err
		}
		j.Status = "cancelled"
		j.Payload = ""
	}
	return j, remove, tx.Commit()
}
func (s *Store) ClaimTrack(ctx context.Context) (string, int, error) {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return "", 0, err
	}
	defer tx.Rollback()
	now := time.Now().UTC()
	_, err = tx.ExecContext(ctx, `UPDATE tracks SET status='failed',lease_until=NULL,error='Конвертация прервана после трёх попыток' WHERE status='processing' AND lease_until<$1 AND attempts>=3`, now)
	if err != nil {
		return "", 0, err
	}
	var id string
	var bitrate int
	err = tx.QueryRowContext(ctx, `SELECT id,bitrate FROM tracks WHERE (status='queued' OR (status='processing' AND lease_until<$1)) AND attempts<3 ORDER BY created_at,id LIMIT 1 FOR UPDATE SKIP LOCKED`, now).Scan(&id, &bitrate)
	if errors.Is(err, sql.ErrNoRows) {
		return "", 0, tx.Commit()
	}
	if err != nil {
		return "", 0, err
	}
	_, err = tx.ExecContext(ctx, "UPDATE tracks SET status='processing',attempts=attempts+1,lease_until=$1 WHERE id=$2", now.Add(2*time.Hour), id)
	if err != nil {
		return "", 0, err
	}
	return id, bitrate, tx.Commit()
}
func (s *Store) ClaimJob(ctx context.Context) (string, error) {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	now := time.Now().UTC()
	_, err = tx.ExecContext(ctx, `UPDATE import_jobs SET status='failed',payload_enc='',message='Импорт прерван после трёх попыток' WHERE attempts>=3 AND status='running' AND lease_until<$1`, now)
	if err != nil {
		return "", err
	}
	var id, status string
	err = tx.QueryRowContext(ctx, `SELECT id,status FROM import_jobs WHERE status IN ('waiting','queued','running') AND (next_poll IS NULL OR next_poll<=$1) AND (lease_until IS NULL OR lease_until<$2) AND attempts<3 ORDER BY created_at,id LIMIT 1 FOR UPDATE SKIP LOCKED`, now, now).Scan(&id, &status)
	if errors.Is(err, sql.ErrNoRows) {
		return "", tx.Commit()
	}
	if err != nil {
		return "", err
	}
	if status == "waiting" {
		_, err = tx.ExecContext(ctx, "UPDATE import_jobs SET lease_until=$1 WHERE id=$2", now.Add(5*time.Minute), id)
	} else {
		_, err = tx.ExecContext(ctx, "UPDATE import_jobs SET status='running',attempts=attempts+1,lease_until=$1 WHERE id=$2", now.Add(5*time.Minute), id)
	}
	if err != nil {
		return "", err
	}
	return id, tx.Commit()
}
