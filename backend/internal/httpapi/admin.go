package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"strings"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
)

func (s *Server) adminRoutes(add func(string, endpoint, bool)) {
	add("GET /api/admin/users", s.adminUsers, true)
	add("GET /api/admin/users/{user_id}", s.adminUser, true)
	add("PATCH /api/admin/users/{user_id}", s.adminEditUser, true)
	add("PUT /api/admin/users/{user_id}/role", s.adminRole, true)
	add("PUT /api/admin/users/{user_id}/password", s.adminPassword, true)
	add("DELETE /api/admin/users/{user_id}", s.adminDeleteUser, true)
	add("GET /api/admin/users/{user_id}/tracks", s.adminTracks, true)
	add("PATCH /api/admin/tracks/{track_id}", s.adminEditTrack, true)
	add("DELETE /api/admin/tracks/{track_id}", s.adminDeleteTrack, true)
	add("POST /api/moderation/reports", s.reportUser, true)
	add("GET /api/admin/reports", s.adminReports, true)
	add("PATCH /api/admin/reports/{report_id}", s.resolveReport, true)
	add("GET /api/admin/audit", s.adminAudit, true)
}

func moderator(u domain.User) bool { return u.Role == "admin" || u.Role == "junior_admin" }
func admin(u domain.User) error {
	if u.Role != "admin" {
		return problem(403, "Требуется роль администратора")
	}
	return nil
}
func scanUser(row *sql.Row) (u domain.User, err error) {
	err = row.Scan(&u.ID, &u.Email, &u.DisplayName, &u.PasswordHash, &u.Role, &u.Disabled, &u.Settings)
	if errors.Is(err, sql.ErrNoRows) {
		err = problem(404, "Пользователь не найден")
	}
	return
}

const userColumns = "id,email,display_name,password_hash,role,disabled,settings"

// Serialize privilege mutations and re-read the actor under a row lock:
// a revoked or disabled moderator must not finish a stale privileged request.
func (s *Server) moderationTx(r *http.Request, actor domain.User) (*sql.Tx, domain.User, error) {
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return nil, actor, err
	}
	if _, err = tx.ExecContext(r.Context(), "SELECT pg_advisory_xact_lock(726043322)"); err == nil {
		actor, err = scanUser(tx.QueryRowContext(r.Context(), "SELECT "+userColumns+" FROM users WHERE id=$1 FOR UPDATE", actor.ID))
	}
	if err == nil && (!moderator(actor) || actor.Disabled) {
		err = problem(403, "Недостаточно прав")
	}
	if err == nil {
		parts := strings.SplitN(r.Header.Get("Authorization"), " ", 2)
		if len(parts) != 2 {
			err = problem(401, "Войдите в аккаунт")
		} else {
			var valid int
			err = tx.QueryRowContext(r.Context(), "SELECT 1 FROM auth_sessions WHERE user_id=$1 AND digest=$2 AND expires_at>CURRENT_TIMESTAMP FOR KEY SHARE", actor.ID, security.Digest(parts[1])).Scan(&valid)
			if errors.Is(err, sql.ErrNoRows) {
				err = problem(401, "Сеанс отозван")
			}
		}
	}
	if err != nil {
		tx.Rollback()
		return nil, actor, err
	}
	return tx, actor, nil
}
func targetUser(r *http.Request, tx *sql.Tx, id string) (domain.User, error) {
	return scanUser(tx.QueryRowContext(r.Context(), "SELECT "+userColumns+" FROM users WHERE id=$1 FOR UPDATE", id))
}
func protectAdmin(actor, target domain.User) error {
	if target.Role == "admin" && actor.ID != target.ID {
		return problem(403, "Другие администраторы защищены от изменений")
	}
	return nil
}
func audit(r *http.Request, tx *sql.Tx, actor domain.User, action, target string, details any) error {
	data, err := json.Marshal(details)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(r.Context(), "INSERT INTO admin_audit(actor_id,action,target_id,details) VALUES($1,$2,$3,$4)", actor.ID, action, target, data)
	return err
}

func (s *Server) adminUsers(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if !moderator(u) {
		return problem(403, "Недостаточно прав")
	}
	limit, offset, err := pagination(r, 50)
	if err != nil {
		return err
	}
	q := r.URL.Query().Get("q")
	if !validString(q, 0, 200) {
		return problem(422, "Слишком длинный запрос")
	}
	rows, err := s.Store.DB.QueryContext(r.Context(), `SELECT id,email,display_name,role,disabled,settings FROM users
 WHERE ($4 OR role<>'admin') AND ($1='' OR POSITION(LOWER($1) IN LOWER(display_name))>0 OR id=$1)
 ORDER BY created_at,id LIMIT $2 OFFSET $3`, q, limit, offset, u.Role == "admin")
	if err != nil {
		return err
	}
	defer rows.Close()
	items := make([]map[string]any, 0)
	for rows.Next() {
		var row domain.User
		if err = rows.Scan(&row.ID, &row.Email, &row.DisplayName, &row.Role, &row.Disabled, &row.Settings); err != nil {
			return err
		}
		item := map[string]any{"id": row.ID, "display_name": row.DisplayName, "role": row.Role}
		if u.Role == "admin" {
			item["email"], item["disabled"], item["settings"] = row.Email, row.Disabled, row.Settings
		}
		items = append(items, item)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "limit": limit, "offset": offset})
	return nil
}
func (s *Server) adminUser(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	target, err := scanUser(s.Store.DB.QueryRowContext(r.Context(), "SELECT "+userColumns+" FROM users WHERE id=$1", r.PathValue("user_id")))
	if err != nil {
		return err
	}
	writeJSON(w, 200, target)
	return nil
}

func validateSettings(data map[string]any) error {
	for key, value := range data {
		switch key {
		case "recommendations_consent":
			if _, ok := value.(bool); !ok {
				return problem(422, "Согласие должно быть true или false")
			}
		case "theme":
			v, ok := value.(string)
			if !ok || (v != "google" && v != "cyberpunk" && v != "amoled" && v != "forest") {
				return problem(422, "Неизвестная тема")
			}
		case "audio_bitrate":
			v, ok := value.(float64)
			if !ok || (v != 64 && v != 96 && v != 128 && v != 160 && v != 192) {
				return problem(422, "Некорректное качество")
			}
		default:
			return problem(422, "Неизвестная настройка")
		}
	}
	return nil
}
func saveSettings(r *http.Request, tx *sql.Tx, id string, settings map[string]any) error {
	if err := validateSettings(settings); err != nil {
		return err
	}
	raw, _ := json.Marshal(settings)
	if _, err := tx.ExecContext(r.Context(), "UPDATE users SET settings=settings || $1::jsonb WHERE id=$2", raw, id); err != nil {
		return err
	}
	if consent, ok := settings["recommendations_consent"].(bool); ok && !consent {
		_, err := tx.ExecContext(r.Context(), "DELETE FROM recommendation_events WHERE user_id=$1", id)
		return err
	}
	return nil
}
func (s *Server) updateSettings(w http.ResponseWriter, r *http.Request, u domain.User) error {
	var data map[string]any
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if data == nil {
		return problem(422, "Ожидается объект настроек")
	}
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// Serialize consent revocation with event insertion on the same user row.
	locked, err := targetUser(r, tx, u.ID)
	if err != nil {
		return err
	}
	if locked.Disabled {
		return problem(401, "Аккаунт заблокирован")
	}
	if err = saveSettings(r, tx, u.ID, data); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	updated, err := s.currentUser(r)
	if err != nil {
		return err
	}
	writeJSON(w, 200, updated)
	return nil
}
func (s *Server) adminEditUser(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	var data struct {
		Email    *string        `json:"email"`
		Name     *string        `json:"display_name"`
		Disabled *bool          `json:"disabled"`
		Settings map[string]any `json:"settings"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = admin(actor); err != nil {
		return err
	}
	target, err := targetUser(r, tx, r.PathValue("user_id"))
	if err != nil {
		return err
	}
	if err = protectAdmin(actor, target); err != nil {
		return err
	}
	if data.Disabled != nil && target.Role == "admin" {
		return problem(403, "Администратора нельзя заблокировать")
	}
	emailChanged := false
	if data.Email != nil {
		emailChanged = strings.ToLower(strings.TrimSpace(*data.Email)) != target.Email
		target.Email = strings.ToLower(strings.TrimSpace(*data.Email))
		if !validString(target.Email, 3, 254) || !emailPattern.MatchString(target.Email) {
			return problem(422, "Некорректный email")
		}
	}
	if data.Name != nil {
		target.DisplayName = strings.TrimSpace(*data.Name)
		if !validString(target.DisplayName, 1, 60) {
			return problem(422, "Некорректное имя")
		}
	}
	if data.Disabled != nil {
		target.Disabled = *data.Disabled
	}
	_, err = tx.ExecContext(r.Context(), "UPDATE users SET email=$1,display_name=$2,disabled=$3 WHERE id=$4", target.Email, target.DisplayName, target.Disabled, target.ID)
	if err != nil {
		return err
	}
	if data.Settings != nil {
		if enabled, _ := data.Settings["recommendations_consent"].(bool); enabled && target.ID != actor.ID {
			return problem(422, "Согласие на персонализацию может дать только сам пользователь")
		}
		if err = saveSettings(r, tx, target.ID, data.Settings); err != nil {
			return err
		}
	}
	if target.Disabled || emailChanged {
		if _, err = tx.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE user_id=$1", target.ID); err != nil {
			return err
		}
	}
	if err = audit(r, tx, actor, "user.update", target.ID, map[string]any{"disabled": target.Disabled}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
func (s *Server) adminRole(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if !moderator(u) {
		return problem(403, "Недостаточно прав")
	}
	var data struct {
		Role string `json:"role"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if data.Role != "user" && data.Role != "junior_admin" && data.Role != "admin" {
		return problem(422, "Неизвестная роль")
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	target, err := targetUser(r, tx, r.PathValue("user_id"))
	if err != nil {
		return err
	}
	if target.Role == "admin" {
		return problem(403, "Роль администратора защищена")
	}
	if actor.Role == "junior_admin" && (target.Role != "user" || data.Role != "junior_admin" || target.Disabled) {
		return problem(403, "Младший админ может только повысить пользователя до младшего админа")
	}
	if _, err = tx.ExecContext(r.Context(), "UPDATE users SET role=$1 WHERE id=$2", data.Role, target.ID); err != nil {
		return err
	}
	if err = audit(r, tx, actor, "user.role", target.ID, map[string]string{"from": target.Role, "to": data.Role}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]string{"role": data.Role})
	return nil
}
func (s *Server) adminPassword(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	var data struct {
		Password string `json:"password"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if !validString(data.Password, 12, 128) {
		return problem(422, "Пароль: 12–128 символов")
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = admin(actor); err != nil {
		return err
	}
	target, err := targetUser(r, tx, r.PathValue("user_id"))
	if err != nil {
		return err
	}
	if err = protectAdmin(actor, target); err != nil {
		return err
	}
	if err = acquirePassword(); err != nil {
		return err
	}
	defer releasePassword()
	hash, err := security.PasswordHash(data.Password)
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(r.Context(), "UPDATE users SET password_hash=$1 WHERE id=$2", hash, target.ID); err != nil {
		return err
	}
	if _, err = tx.ExecContext(r.Context(), "DELETE FROM auth_sessions WHERE user_id=$1", target.ID); err != nil {
		return err
	}
	if err = audit(r, tx, actor, "user.password_reset", target.ID, map[string]bool{"sessions_revoked": true}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
func (s *Server) removeTrackFiles(ids []string) {
	for _, id := range ids {
		for _, suffix := range []string{".opus", ".source", ".encoding", ".upload"} {
			if path, err := media.Path(s.Config.MediaRoot, id, suffix); err == nil {
				_ = os.Remove(path)
			}
		}
	}
}
func (s *Server) adminDeleteUser(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = admin(actor); err != nil {
		return err
	}
	target, err := targetUser(r, tx, r.PathValue("user_id"))
	if err != nil {
		return err
	}
	if target.Role == "admin" {
		return problem(403, "Администратора нельзя удалить")
	}
	ids := []string{}
	rows, err := tx.QueryContext(r.Context(), "SELECT id FROM tracks WHERE owner_id=$1", target.ID)
	if err != nil {
		return err
	}
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		ids = append(ids, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	jobs := []string{}
	rows, err = tx.QueryContext(r.Context(), "SELECT id FROM import_jobs WHERE owner_id=$1", target.ID)
	if err != nil {
		return err
	}
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		jobs = append(jobs, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if err = audit(r, tx, actor, "user.delete", target.ID, map[string]int{"tracks": len(ids)}); err != nil {
		return err
	}
	if _, err = tx.ExecContext(r.Context(), "DELETE FROM users WHERE id=$1", target.ID); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	s.removeTrackFiles(ids)
	for _, id := range jobs {
		if path, e := media.Path(s.Config.MediaRoot, id, ".zip"); e == nil {
			_ = os.Remove(path)
		}
	}
	writeJSON(w, 200, map[string]bool{"deleted": true})
	return nil
}
func (s *Server) adminTracks(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	limit, offset, err := pagination(r, 100)
	if err != nil {
		return err
	}
	items, total, err := s.Store.Tracks(r.Context(), r.PathValue("user_id"), "", "", false, limit, offset)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "total": total})
	return nil
}
func (s *Server) trackAdminTx(r *http.Request, u domain.User) (*sql.Tx, domain.User, domain.User, error) {
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return nil, actor, domain.User{}, err
	}
	if err = admin(actor); err != nil {
		tx.Rollback()
		return nil, actor, domain.User{}, err
	}
	var owner string
	err = tx.QueryRowContext(r.Context(), "SELECT owner_id FROM tracks WHERE id=$1", r.PathValue("track_id")).Scan(&owner)
	if errors.Is(err, sql.ErrNoRows) {
		err = problem(404, "Трек не найден")
	}
	if err != nil {
		tx.Rollback()
		return nil, actor, domain.User{}, err
	}
	target, err := targetUser(r, tx, owner)
	if err == nil {
		err = protectAdmin(actor, target)
	}
	if err != nil {
		tx.Rollback()
		return nil, actor, target, err
	}
	return tx, actor, target, nil
}
func (s *Server) adminEditTrack(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	var data struct {
		Title  *string `json:"title"`
		Artist *string `json:"artist"`
		Album  *string `json:"album"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	for _, v := range []*string{data.Title, data.Artist, data.Album} {
		if v != nil && !validString(*v, 0, 200) {
			return problem(422, "Слишком длинное поле")
		}
	}
	if data.Title != nil && strings.TrimSpace(*data.Title) == "" {
		return problem(422, "Введите название")
	}
	tx, actor, _, err := s.trackAdminTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	id := r.PathValue("track_id")
	_, err = tx.ExecContext(r.Context(), "UPDATE tracks SET title=COALESCE($1,title),artist=COALESCE($2,artist),album=COALESCE($3,album) WHERE id=$4", data.Title, data.Artist, data.Album, id)
	if err != nil {
		return err
	}
	if err = audit(r, tx, actor, "track.update", id, map[string]bool{"metadata": true}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
func (s *Server) adminDeleteTrack(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	tx, actor, _, err := s.trackAdminTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	id := r.PathValue("track_id")
	if _, err = tx.ExecContext(r.Context(), "DELETE FROM tracks WHERE id=$1", id); err != nil {
		return err
	}
	if err = audit(r, tx, actor, "track.delete", id, map[string]bool{"deleted": true}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	s.removeTrackFiles([]string{id})
	writeJSON(w, 200, map[string]bool{"deleted": true})
	return nil
}
func (s *Server) reportUser(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if !moderator(u) {
		return problem(403, "Недостаточно прав")
	}
	var data struct {
		Target string `json:"user_id"`
		Reason string `json:"reason"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if !validString(strings.TrimSpace(data.Reason), 1, 2000) {
		return problem(422, "Введите причину")
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = targetUser(r, tx, data.Target); err != nil {
		return err
	}
	id := domain.ID()
	if _, err = tx.ExecContext(r.Context(), "INSERT INTO admin_reports(id,reporter_id,target_id,reason) VALUES($1,$2,$3,$4)", id, actor.ID, data.Target, strings.TrimSpace(data.Reason)); err != nil {
		return err
	}
	if err = audit(r, tx, actor, "report.create", id, map[string]string{"target": data.Target}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]string{"id": id, "status": "open"})
	return nil
}
func (s *Server) adminReports(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	limit, offset, err := pagination(r, 50)
	if err != nil {
		return err
	}
	rows, err := s.Store.DB.QueryContext(r.Context(), `SELECT row_to_json(t) FROM (SELECT * FROM admin_reports ORDER BY created_at DESC LIMIT $1 OFFSET $2)t`, limit, offset)
	if err != nil {
		return err
	}
	defer rows.Close()
	items := []json.RawMessage{}
	for rows.Next() {
		var raw json.RawMessage
		if err = rows.Scan(&raw); err != nil {
			return err
		}
		items = append(items, raw)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}
func (s *Server) resolveReport(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	var data struct {
		Status     string `json:"status"`
		Resolution string `json:"resolution"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if (data.Status != "resolved" && data.Status != "dismissed") || !validString(data.Resolution, 0, 2000) {
		return problem(422, "Некорректное решение")
	}
	tx, actor, err := s.moderationTx(r, u)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = admin(actor); err != nil {
		return err
	}
	id := r.PathValue("report_id")
	result, err := tx.ExecContext(r.Context(), "UPDATE admin_reports SET status=$1,resolution=$2,resolved_by=$3,updated_at=CURRENT_TIMESTAMP WHERE id=$4", data.Status, data.Resolution, actor.ID, id)
	if err != nil {
		return err
	}
	count, _ := result.RowsAffected()
	if count == 0 {
		return problem(404, "Репорт не найден")
	}
	if err = audit(r, tx, actor, "report.resolve", id, map[string]string{"status": data.Status}); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}
func (s *Server) adminAudit(w http.ResponseWriter, r *http.Request, u domain.User) error {
	if err := admin(u); err != nil {
		return err
	}
	limit, offset, err := pagination(r, 50)
	if err != nil {
		return err
	}
	rows, err := s.Store.DB.QueryContext(r.Context(), `SELECT row_to_json(t) FROM (SELECT * FROM admin_audit ORDER BY id DESC LIMIT $1 OFFSET $2)t`, limit, offset)
	if err != nil {
		return err
	}
	defer rows.Close()
	items := []json.RawMessage{}
	for rows.Next() {
		var raw json.RawMessage
		if err = rows.Scan(&raw); err != nil {
			return err
		}
		items = append(items, raw)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}
