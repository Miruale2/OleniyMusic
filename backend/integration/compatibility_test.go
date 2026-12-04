// Package integration exercises the unchanged mobile API against a real database.
package integration

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"github.com/Miruale2/OleniyMusic/backend/internal/config"
	"github.com/Miruale2/OleniyMusic/backend/internal/domain"
	"github.com/Miruale2/OleniyMusic/backend/internal/httpapi"
	"github.com/Miruale2/OleniyMusic/backend/internal/imports"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"github.com/Miruale2/OleniyMusic/backend/internal/security"
	"github.com/Miruale2/OleniyMusic/backend/internal/store"
	"github.com/Miruale2/OleniyMusic/backend/internal/yandex"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeYandex struct {
	pending   bool
	downloads int
}

func (f *fakeYandex) RequestCode(context.Context) (yandex.DeviceCode, error) {
	return yandex.DeviceCode{DeviceCode: "SECRET_DEVICE", UserCode: "ABCD-EFGH", VerificationURL: "https://ya.ru/device", ExpiresIn: 600, Interval: 10}, nil
}
func (f *fakeYandex) Poll(context.Context, string) (string, error) {
	if f.pending {
		return "", nil
	}
	return "SECRET_TOKEN", nil
}
func (f *fakeYandex) Collections(context.Context, string, bool) ([]yandex.Collection, error) {
	ref := []yandex.Ref{{ID: "123", AlbumID: "10"}}
	return []yandex.Collection{{Title: "Likes", Key: "likes", Tracks: ref}, {Title: "Playlist", Key: "42", Tracks: ref}}, nil
}
func (f *fakeYandex) Tracks(context.Context, string, []yandex.Ref) (map[string]yandex.Track, error) {
	return map[string]yandex.Track{"123": {ID: "123", Title: "Song", Available: true}}, nil
}
func (f *fakeYandex) Download(_ context.Context, _ string, _ yandex.Track, target string, heartbeat func() error) error {
	f.downloads++
	if err := heartbeat(); err != nil {
		return err
	}
	return os.WriteFile(target, []byte("ID3test"), 0600)
}

type fixture struct {
	t                  *testing.T
	s                  *store.Store
	api                *httpapi.Server
	handler            http.Handler
	root, owner, token string
	provider           *fakeYandex
}

func setup(t *testing.T, s *store.Store) *fixture {
	f := &fixture{t: t, s: s, root: t.TempDir(), provider: &fakeYandex{}}
	cipher, _ := security.NewFernet("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=")
	f.api = &httpapi.Server{Store: s, Config: config.Config{MediaRoot: f.root}, Cipher: cipher, Yandex: f.provider}
	f.handler = f.api.Handler("all")
	result := f.request("POST", "/api/auth/register", map[string]any{"email": domain.ID() + "@example.com", "password": "music-password-123", "display_name": "Слушатель"}, false, 201)
	var account struct {
		Token string      `json:"token"`
		User  domain.User `json:"user"`
	}
	must(t, json.Unmarshal(result.Body.Bytes(), &account))
	f.owner = account.User.ID
	f.token = account.Token
	t.Cleanup(func() {
		_, err := s.DB.Exec("DELETE FROM users WHERE id=$1", f.owner)
		if err != nil {
			t.Error(err)
		}
	})
	return f
}
func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func (f *fixture) request(method, path string, body any, auth bool, status int) *httptest.ResponseRecorder {
	f.t.Helper()
	var input io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		must(f.t, err)
		input = bytes.NewReader(b)
	}
	r := httptest.NewRequest(method, path, input)
	r.Header.Set("Content-Type", "application/json")
	if auth {
		r.Header.Set("Authorization", "Bearer "+f.token)
	}
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != status {
		f.t.Fatalf("%s %s: %d %s", method, path, w.Code, w.Body.String())
	}
	return w
}
func (f *fixture) upload(path, name string, data []byte, fields map[string]string, status int) *httptest.ResponseRecorder {
	f.t.Helper()
	var b bytes.Buffer
	form := multipart.NewWriter(&b)
	part, err := form.CreateFormFile("file", name)
	must(f.t, err)
	_, err = part.Write(data)
	must(f.t, err)
	for k, v := range fields {
		must(f.t, form.WriteField(k, v))
	}
	must(f.t, form.Close())
	r := httptest.NewRequest("POST", path, &b)
	r.Header.Set("Authorization", "Bearer "+f.token)
	r.Header.Set("Content-Type", form.FormDataContentType())
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != status {
		f.t.Fatalf("upload %s: %d %s", path, w.Code, w.Body.String())
	}
	return w
}
func (f *fixture) track(title, status string) domain.Track {
	t := domain.Track{ID: domain.ID(), OwnerID: f.owner, Title: title, Artist: "Лесная станция", Album: "", Status: status, Bitrate: 96}
	must(f.t, f.s.CreateTrack(context.Background(), t))
	return t
}
func (f *fixture) processor() *imports.Processor {
	return &imports.Processor{Store: f.s, Root: f.root, Cipher: f.api.Cipher, Yandex: f.provider}
}
func decode[T any](t *testing.T, w *httptest.ResponseRecorder) T {
	t.Helper()
	var v T
	must(t, json.Unmarshal(w.Body.Bytes(), &v))
	return v
}
func TestCompatibility(t *testing.T) {
	raw := os.Getenv("TEST_DATABASE_URL")
	if raw == "" {
		t.Skip("set TEST_DATABASE_URL to an isolated database to run integration tests")
	}
	s, err := store.Open(raw)
	must(t, err)
	defer s.DB.Close()
	ctx := context.Background()
	must(t, s.Migrate(ctx))
	must(t, s.Migrate(ctx))
	t.Run("auth_and_legacy_passwords", func(t *testing.T) {
		f := setup(t, s)
		me := f.request("GET", "/api/auth/me", nil, true, 200)
		if strings.Contains(me.Body.String(), "password") {
			t.Fatal("password leaked")
		}
		var digest string
		must(t, s.DB.QueryRow("SELECT digest FROM auth_sessions WHERE user_id=$1", f.owner).Scan(&digest))
		if digest != security.Digest(f.token) {
			t.Fatal("unhashed token")
		}
		var email string
		must(t, s.DB.QueryRow("SELECT email FROM users WHERE id=$1", f.owner).Scan(&email))
		f.request("POST", "/api/auth/register", map[string]string{"email": strings.ToUpper(email), "password": "music-password-123", "display_name": "Другой"}, false, 409)
		f.request("POST", "/api/auth/register", map[string]string{"email": "invalid", "password": "x", "display_name": " "}, false, 422)
		f.request("POST", "/api/auth/login", map[string]string{"email": email, "password": "wrong-password"}, false, 401)
		f.request("POST", "/api/auth/login", map[string]string{"email": email, "password": "music-password-123"}, false, 200)
		_, err = s.DB.Exec("UPDATE users SET password_hash=$1 WHERE id=$2", "AAECAwQFBgcICQoLDA0OD2F85MDH0ZOYC/13niHEILpdUPCArI+hz8cMbWP/ynJU", f.owner)
		must(t, err)
		f.request("POST", "/api/auth/login", map[string]string{"email": email, "password": "legacy-password"}, false, 200)
		f.request("GET", "/api/catalog/tracks", nil, false, 401)
		f.request("POST", "/api/auth/logout", nil, true, 200)
		f.request("GET", "/api/catalog/tracks", nil, true, 401)
	})
	t.Run("expired_session", func(t *testing.T) {
		f := setup(t, s)
		_, err := s.DB.Exec("UPDATE auth_sessions SET expires_at=$1 WHERE user_id=$2", time.Now().UTC().Add(-time.Hour), f.owner)
		must(t, err)
		f.request("GET", "/api/auth/me", nil, true, 401)
	})
	t.Run("catalog_pagination_search_favorites_and_ownership", func(t *testing.T) {
		f := setup(t, s)
		for n := 0; n < 601; n++ {
			f.track(fmt.Sprintf("Трек %04d", n), "ready")
		}
		ids := map[string]bool{}
		for _, offset := range []int{0, 200, 400, 600} {
			result := decode[struct {
				Items []domain.Track `json:"items"`
				Total int            `json:"total"`
			}](t, f.request("GET", fmt.Sprintf("/api/catalog/tracks?limit=200&offset=%d", offset), nil, true, 200))
			if result.Total != 601 {
				t.Fatal(result.Total)
			}
			for _, row := range result.Items {
				ids[row.ID] = true
			}
		}
		if len(ids) != 601 {
			t.Fatal(len(ids))
		}
		result := decode[struct {
			Total int `json:"total"`
		}](t, f.request("GET", "/api/catalog/tracks?q=0005", nil, true, 200))
		if result.Total != 1 {
			t.Fatal(result)
		}
		track := f.track("100%_!music", "ready")
		for _, q := range []string{"%25", "_", "!"} {
			result = decode[struct {
				Total int `json:"total"`
			}](t, f.request("GET", "/api/catalog/tracks?q="+q, nil, true, 200))
			if result.Total != 1 {
				t.Fatal(q, result)
			}
		}
		url := "/api/catalog/tracks/" + track.ID + "/favorite"
		f.request("PUT", url, nil, true, 200)
		f.request("PUT", url, nil, true, 200)
		result = decode[struct {
			Total int `json:"total"`
		}](t, f.request("GET", "/api/catalog/tracks?favorites=true", nil, true, 200))
		if result.Total != 1 {
			t.Fatal(result)
		}
		other := setup(t, s)
		other.request("PUT", url, nil, true, 404)
		other.request("GET", "/api/stream/"+track.ID, nil, true, 404)
		for range 2 {
			f.request("DELETE", url, nil, true, 200)
		}
		f.request("GET", "/api/catalog/tracks?limit=201", nil, true, 422)
		f.request("GET", "/api/catalog/tracks?offset=-1", nil, true, 422)
	})
	t.Run("stream_ranges_head_if_range", func(t *testing.T) {
		f := setup(t, s)
		track := f.track("Audio", "ready")
		must(t, os.WriteFile(filepath.Join(f.root, track.ID+".opus"), []byte("0123456789"), 0600))
		cases := []struct {
			header string
			status int
			data   string
		}{{"", 200, "0123456789"}, {"bytes=2-4", 206, "234"}, {"bytes=7-", 206, "789"}, {"bytes=-3", 206, "789"}, {"bytes=2-200", 206, "23456789"}, {"bytes=30-", 416, ""}, {"bytes=4-2", 416, ""}, {"bytes=-0", 416, ""}, {"bytes=0-1,3-4", 416, ""}}
		for _, c := range cases {
			r := httptest.NewRequest("GET", "/api/stream/"+track.ID, nil)
			r.Header.Set("Authorization", "Bearer "+f.token)
			if c.header != "" {
				r.Header.Set("Range", c.header)
			}
			w := httptest.NewRecorder()
			f.handler.ServeHTTP(w, r)
			if w.Code != c.status || w.Body.String() != c.data {
				t.Fatalf("%s: %d %q", c.header, w.Code, w.Body.String())
			}
		}
		head := f.request("HEAD", "/api/stream/"+track.ID, nil, true, 200)
		if head.Body.Len() != 0 || head.Header().Get("Content-Length") != "10" {
			t.Fatal(head)
		}
		r := httptest.NewRequest("GET", "/api/stream/"+track.ID, nil)
		r.Header.Set("Authorization", "Bearer "+f.token)
		r.Header.Set("Range", "bytes=2-4")
		r.Header.Set("If-Range", `"old"`)
		w := httptest.NewRecorder()
		f.handler.ServeHTTP(w, r)
		if w.Code != 200 || w.Body.String() != "0123456789" {
			t.Fatal(w)
		}
		pending := f.track("pending", "queued")
		f.request("GET", "/api/stream/"+pending.ID, nil, true, 409)
		missing := f.track("missing", "ready")
		f.request("GET", "/api/stream/"+missing.ID, nil, true, 503)
	})
	t.Run("uploads_validation_limits_and_real_transcode", func(t *testing.T) {
		f := setup(t, s)
		f.upload("/api/upload/tracks", "script.exe", []byte("x"), map[string]string{"title": "Песня"}, 415)
		f.upload("/api/upload/tracks", "empty.mp3", nil, map[string]string{"title": "Песня"}, 422)
		files, err := os.ReadDir(f.root)
		must(t, err)
		if len(files) != 0 {
			t.Fatal(files)
		}
		f.api.Config.MaxUploadBytes = 10
		f.upload("/api/upload/tracks", "large.mp3", make([]byte, 11), map[string]string{"title": "Large"}, 413)
		f.api.Config.MaxUploadBytes = 0
		if _, err = exec.LookPath("ffmpeg"); err != nil {
			t.Skip("ffmpeg required")
		}
		wav := filepath.Join(t.TempDir(), "tone.wav")
		must(t, exec.Command("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2", wav).Run())
		audio, err := os.ReadFile(wav)
		must(t, err)
		row := decode[domain.Track](t, f.upload("/api/upload/tracks", "../../tone.wav", audio, map[string]string{"title": "Tone", "bitrate": "96"}, 202))
		must(t, (&media.Transcoder{Store: s, Root: f.root}).Process(ctx, row.ID, 96))
		ready, err := s.OwnedTrack(ctx, row.ID, f.owner)
		must(t, err)
		if ready.Status != "ready" || ready.DurationMS < 1900 || ready.DurationMS > 2100 || ready.EncodedBytes <= 0 {
			t.Fatalf("%+v", ready)
		}
		if _, err = os.Stat(filepath.Join(f.root, row.ID+".source")); !os.IsNotExist(err) {
			t.Fatal("source not removed")
		}
		f.request("GET", "/api/stream/"+row.ID, nil, true, 200)
		bad := decode[domain.Track](t, f.upload("/api/upload/tracks", "bad.mp3", []byte("invalid audio"), map[string]string{"title": "Bad"}, 202))
		must(t, (&media.Transcoder{Store: s, Root: f.root}).Process(ctx, bad.ID, 96))
		failed, err := s.OwnedTrack(ctx, bad.ID, f.owner)
		must(t, err)
		if failed.Status != "failed" {
			t.Fatal(failed)
		}
	})
	t.Run("queue_recovery_exhaustion_and_concurrent_claim", func(t *testing.T) {
		f := setup(t, s)
		a := f.track("recover", "processing")
		b := f.track("exhausted", "processing")
		past := time.Now().UTC().Add(-time.Hour)
		_, err := s.DB.Exec("UPDATE tracks SET lease_until=$1,attempts=1 WHERE id=$2", past, a.ID)
		must(t, err)
		_, err = s.DB.Exec("UPDATE tracks SET lease_until=$1,attempts=3 WHERE id=$2", past, b.ID)
		must(t, err)
		var wg sync.WaitGroup
		results := make(chan string, 2)
		errs := make(chan error, 2)
		for range 2 {
			wg.Add(1)
			go func() { defer wg.Done(); id, _, e := s.ClaimTrack(ctx); results <- id; errs <- e }()
		}
		wg.Wait()
		close(results)
		close(errs)
		for e := range errs {
			must(t, e)
		}
		count := 0
		for id := range results {
			if id == a.ID {
				count++
			} else if id != "" {
				t.Fatal(id)
			}
		}
		if count != 1 {
			t.Fatal(count)
		}
		failed, err := s.OwnedTrack(ctx, b.ID, f.owner)
		must(t, err)
		if failed.Status != "failed" {
			t.Fatal(failed)
		}
	})
	t.Run("concurrent_workers_and_importers_claim_each_item_once", func(t *testing.T) {
		f := setup(t, s)
		for _, kind := range []string{"track", "import"} {
			t.Run(kind, func(t *testing.T) {
				expected := map[string]bool{}
				for range 20 {
					if kind == "track" {
						row := f.track("Concurrent", "queued")
						expected[row.ID] = true
					} else {
						job := domain.Job{ID: domain.ID(), OwnerID: f.owner, Kind: "zip", Status: "queued", Payload: `{}`}
						must(t, s.CreateJob(ctx, job, nil))
						expected[job.ID] = true
					}
				}
				claim := func() (string, error) {
					if kind == "track" {
						id, _, err := s.ClaimTrack(ctx)
						return id, err
					}
					return s.ClaimJob(ctx)
				}
				results := make(chan string, 40)
				errs := make(chan error, 40)
				var wg sync.WaitGroup
				for range 8 {
					wg.Add(1)
					go func() {
						defer wg.Done()
						for range 5 {
							id, err := claim()
							results <- id
							errs <- err
						}
					}()
				}
				wg.Wait()
				close(results)
				close(errs)
				for err := range errs {
					must(t, err)
				}
				claimed := map[string]bool{}
				record := func(id string) {
					if id == "" {
						return
					}
					if claimed[id] || !expected[id] {
						t.Fatalf("duplicate or unexpected claim: %s", id)
					}
					claimed[id] = true
				}
				for id := range results {
					record(id)
				}
				for {
					id, err := claim()
					must(t, err)
					if id == "" {
						break
					}
					record(id)
				}
				if len(claimed) != len(expected) {
					t.Fatalf("claimed %d of %d", len(claimed), len(expected))
				}
				table, status := "tracks", "processing"
				if kind == "import" {
					table, status = "import_jobs", "running"
				}
				var count int
				must(t, s.DB.QueryRow("SELECT COUNT(*) FROM "+table+" WHERE owner_id=$1 AND status=$2 AND attempts=1", f.owner, status).Scan(&count))
				if count != len(expected) {
					t.Fatalf("claimed state count: %d", count)
				}
			})
		}
	})
	t.Run("zip_import_playlists_cancellation_and_idempotency", func(t *testing.T) {
		f := setup(t, s)
		if _, err := exec.LookPath("ffmpeg"); err != nil {
			t.Skip("ffmpeg required")
		}
		mp3 := filepath.Join(t.TempDir(), "tone.mp3")
		must(t, exec.Command("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-metadata", "title=Песня", "-metadata", "artist=Автор", mp3).Run())
		audio, err := os.ReadFile(mp3)
		must(t, err)
		var archive bytes.Buffer
		z := zip.NewWriter(&archive)
		for _, name := range []string{"../../outside.mp3", "folder/second.MP3"} {
			entry, e := z.Create(name)
			must(t, e)
			_, e = entry.Write(audio)
			must(t, e)
		}
		bad, e := z.Create("broken.mp3")
		must(t, e)
		_, e = bad.Write([]byte("garbage"))
		must(t, e)
		must(t, z.Close())
		job := decode[domain.Job](t, f.upload("/api/upload/zip", "music.zip", archive.Bytes(), map[string]string{"playlist_name": "Мой архив"}, 202))
		claimed, err := s.ClaimJob(ctx)
		must(t, err)
		if claimed != job.ID {
			t.Fatal(claimed)
		}
		must(t, f.processor().Process(ctx, job.ID))
		must(t, f.processor().Process(ctx, job.ID))
		done, err := s.Job(ctx, job.ID)
		must(t, err)
		if done.Status != "partial" || done.Imported != 2 || done.Skipped != 1 || done.Payload != "" {
			t.Fatalf("%+v", done)
		}
		playlists := decode[struct {
			Items []struct {
				ID    string `json:"id"`
				Count int    `json:"count"`
			} `json:"items"`
		}](t, f.request("GET", "/api/catalog/playlists", nil, true, 200))
		if len(playlists.Items) != 1 || playlists.Items[0].Count != 2 {
			t.Fatal(playlists)
		}
		f.request("GET", "/api/catalog/playlists/"+playlists.Items[0].ID+"/tracks", nil, true, 200)
		other := setup(t, s)
		other.request("GET", "/api/catalog/playlists/"+playlists.Items[0].ID+"/tracks", nil, true, 404)
		cancel := decode[domain.Job](t, f.upload("/api/upload/zip", "music.zip", archive.Bytes(), nil, 202))
		other.request("POST", "/api/upload/imports/"+cancel.ID+"/cancel", nil, true, 404)
		f.request("POST", "/api/upload/imports/"+cancel.ID+"/cancel", nil, true, 200)
		if _, err = os.Stat(filepath.Join(f.root, cancel.ID+".zip")); !os.IsNotExist(err) {
			t.Fatal("cancelled archive not removed")
		}
		empty := decode[domain.Job](t, f.upload("/api/upload/zip", "empty.zip", []byte("invalid archive"), nil, 202))
		must(t, f.processor().Process(ctx, empty.ID))
		failed, err := s.Job(ctx, empty.ID)
		must(t, err)
		if failed.Status != "failed" {
			t.Fatal(failed)
		}
	})
	t.Run("yandex_device_flow_encryption_pending_deduplication", func(t *testing.T) {
		f := setup(t, s)
		w := f.request("POST", "/api/upload/yandex", map[string]bool{"include_playlists": true}, true, 202)
		if strings.Contains(w.Body.String(), "SECRET") {
			t.Fatal("secret leaked")
		}
		job := decode[domain.Job](t, w)
		f.request("POST", "/api/upload/yandex", map[string]bool{}, true, 409)
		saved, err := s.Job(ctx, job.ID)
		must(t, err)
		if strings.Contains(saved.Payload, "SECRET") {
			t.Fatal("unencrypted payload")
		}
		f.provider.pending = true
		must(t, f.processor().Process(ctx, job.ID))
		claimed, err := s.ClaimJob(ctx)
		must(t, err)
		if claimed != "" {
			t.Fatal("pending import reclaimed")
		}
		f.provider.pending = false
		must(t, f.processor().Process(ctx, job.ID))
		saved, err = s.Job(ctx, job.ID)
		must(t, err)
		if saved.Status != "queued" {
			t.Fatal(saved)
		}
		must(t, f.processor().Process(ctx, job.ID))
		saved, err = s.Job(ctx, job.ID)
		must(t, err)
		if saved.Status != "done" || saved.Payload != "" || saved.Imported != 2 || f.provider.downloads != 1 {
			t.Fatalf("%+v downloads=%d", saved, f.provider.downloads)
		}
		w = f.request("GET", "/api/upload/imports", nil, true, 200)
		if strings.Contains(w.Body.String(), "SECRET") {
			t.Fatal("secret leaked")
		}
	})
	t.Run("health_and_service_route_separation", func(t *testing.T) {
		f := setup(t, s)
		for _, name := range []string{"auth", "catalog", "ingest", "stream"} {
			f.handler = f.api.Handler(name)
			f.request("GET", "/health/live", nil, false, 200)
			f.request("GET", "/health/ready", nil, false, 200)
		}
		f.handler = f.api.Handler("auth")
		f.request("GET", "/api/catalog/tracks", nil, true, 404)
	})
}
