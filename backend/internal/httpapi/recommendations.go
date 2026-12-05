package httpapi

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/recommendations"
)

func consent(u domain.User) bool {
	var settings struct {
		Recommendations bool `json:"recommendations_consent"`
	}
	_ = json.Unmarshal(u.Settings, &settings)
	return settings.Recommendations
}
func (s *Server) recommendationEvent(w http.ResponseWriter, r *http.Request, u domain.User) error {
	var event struct {
		ID      string `json:"event_id"`
		Track   string `json:"track_id"`
		Artist  string `json:"artist"`
		Kind    string `json:"kind"`
		Seconds int    `json:"seconds"`
	}
	if err := decodeJSON(w, r, &event); err != nil {
		return err
	}
	if !validString(event.ID, 1, 64) || !validString(event.Track, 1, 200) || !validString(strings.TrimSpace(event.Artist), 1, 200) || event.Seconds < 0 || event.Seconds > 86400 {
		return problem(422, "Некорректное событие")
	}
	if event.Kind != "listen" && event.Kind != "skip" && event.Kind != "like" && event.Kind != "unlike" && event.Kind != "dislike" {
		return problem(422, "Неизвестное событие")
	}
	tx, err := s.Store.DB.BeginTx(r.Context(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	current, err := targetUser(r, tx, u.ID)
	if err != nil {
		return err
	}
	if !consent(current) {
		return problem(403, "Сначала разрешите персонализацию в настройках")
	}
	if current.Disabled {
		return problem(401, "Аккаунт заблокирован")
	}
	_, err = tx.ExecContext(r.Context(), `INSERT INTO recommendation_events(user_id,event_id,track_id,artist,kind,seconds) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT DO NOTHING`, u.ID, event.ID, event.Track, recommendations.Key(event.Artist), event.Kind, event.Seconds)
	if err != nil {
		return err
	}
	// Bounded retention and per-account storage. Revoking consent removes all.
	_, err = tx.ExecContext(r.Context(), `DELETE FROM recommendation_events WHERE user_id=$1 AND
 (created_at<CURRENT_TIMESTAMP-INTERVAL '90 days' OR event_id IN
 (SELECT event_id FROM recommendation_events WHERE user_id=$1 ORDER BY created_at DESC,event_id DESC OFFSET 10000))`, u.ID)
	if err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, 202, map[string]bool{"accepted": true})
	return nil
}
func (s *Server) rankRecommendations(w http.ResponseWriter, r *http.Request, u domain.User) error {
	var data struct {
		Candidates []recommendations.Candidate `json:"candidates"`
	}
	if err := decodeJSON(w, r, &data); err != nil {
		return err
	}
	if len(data.Candidates) > 100 {
		return problem(422, "Не более 100 кандидатов")
	}
	seen := map[string]bool{}
	for _, item := range data.Candidates {
		if !validString(item.ID, 1, 200) || !validString(item.Artist, 1, 200) || seen[item.ID] {
			return problem(422, "Некорректный или повторный кандидат")
		}
		seen[item.ID] = true
	}
	profile := map[string]float64{}
	if consent(u) {
		rows, err := s.Store.DB.QueryContext(r.Context(), `SELECT artist,SUM(CASE kind WHEN 'like' THEN 5 WHEN 'unlike' THEN -5 WHEN 'dislike' THEN -8 WHEN 'skip' THEN -2 ELSE LEAST(seconds/60.0,5) END)
 FROM recommendation_events WHERE user_id=$1 AND created_at>CURRENT_TIMESTAMP-INTERVAL '90 days' GROUP BY artist ORDER BY MAX(created_at) DESC LIMIT 500`, u.ID)
		if err != nil {
			return err
		}
		for rows.Next() {
			var artist string
			var weight float64
			if err = rows.Scan(&artist, &weight); err != nil {
				rows.Close()
				return err
			}
			profile[artist] = weight
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
	}
	status := "fallback"
	if s.Recommender != nil && len(profile) > 0 {
		status = "neural-hybrid"
	}
	items := s.Recommender.Rank(data.Candidates, profile)
	writeJSON(w, 200, map[string]any{"items": items, "strategy": status, "consent": consent(u)})
	return nil
}
