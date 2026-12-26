package domain

import (
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"fmt"
)

func ID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

type User struct {
	ID           string          `json:"id"`
	Email        string          `json:"email"`
	DisplayName  string          `json:"display_name"`
	PasswordHash string          `json:"-"`
	Role         string          `json:"role"`
	Disabled     bool            `json:"disabled"`
	Settings     json.RawMessage `json:"settings,omitempty"`
	SessionKey   string          `json:"-"`
}

type Track struct {
	ID             string `json:"id"`
	OwnerID        string `json:"-"`
	Title          string `json:"title"`
	Artist         string `json:"artist"`
	Album          string `json:"album"`
	Status         string `json:"status"`
	Bitrate        int    `json:"bitrate_kbps"`
	DurationMS     int64  `json:"duration_ms"`
	OriginalBytes  int64  `json:"original_bytes"`
	EncodedBytes   int64  `json:"encoded_bytes"`
	Error          string `json:"error"`
	Liked          bool   `json:"liked"`
	Codec          string `json:"codec"`
	StreamURL      string `json:"stream_url"`
	SourceProvider string `json:"source_provider,omitempty"`
	YandexID       string `json:"yandex_id,omitempty"`
}

func (t *Track) Presentation() {
	t.Codec = "opus"
	t.StreamURL = "/api/stream/" + t.ID
}

type Job struct {
	ID              string          `json:"id"`
	OwnerID         string          `json:"-"`
	Kind            string          `json:"kind"`
	Status          string          `json:"status"`
	Payload         string          `json:"-"`
	UserCode        string          `json:"user_code"`
	VerificationURL string          `json:"verification_url"`
	ExpiresAt       sql.NullTime    `json:"-"`
	LeaseUntil      sql.NullTime    `json:"-"`
	Total           int             `json:"total"`
	Processed       int             `json:"processed"`
	Imported        int             `json:"imported"`
	Skipped         int             `json:"skipped"`
	Message         string          `json:"message"`
	Report          json.RawMessage `json:"report"`
}

func Clip(s string, n int) string {
	r := []rune(s)
	if len(r) > n {
		return string(r[:n])
	}
	return s
}
