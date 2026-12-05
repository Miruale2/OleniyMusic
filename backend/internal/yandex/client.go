// Package yandex is a small HTTP adapter for the API used by existing import jobs.
package yandex

import (
	"bufio"
	"context"
	"crypto/md5"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"github.com/Miruale2/OleniyMusic/backend/internal/media"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type DeviceCode struct {
	DeviceCode      string `json:"device_code"`
	UserCode        string `json:"user_code"`
	VerificationURL string `json:"verification_url"`
	ExpiresIn       int    `json:"expires_in"`
	Interval        int    `json:"interval"`
}
type ID string

func (i *ID) UnmarshalJSON(b []byte) error {
	var s string
	if len(b) > 0 && b[0] == '"' {
		if err := json.Unmarshal(b, &s); err != nil {
			return err
		}
	} else {
		s = string(b)
	}
	*i = ID(s)
	return nil
}

type Ref struct {
	ID      ID `json:"id"`
	AlbumID ID `json:"albumId"`
}

func (r Ref) Key() string {
	if r.AlbumID != "" {
		return string(r.ID) + ":" + string(r.AlbumID)
	}
	return string(r.ID)
}

type Collection struct {
	Title  string
	Key    string
	Tracks []Ref
}
type Track struct {
	ID        ID     `json:"id"`
	Title     string `json:"title"`
	Available bool   `json:"available"`
	Artists   []struct {
		Name string `json:"name"`
	} `json:"artists"`
	Albums []struct {
		Title string `json:"title"`
	} `json:"albums"`
}

func (t Track) Artist() string {
	names := []string{}
	for _, a := range t.Artists {
		names = append(names, a.Name)
	}
	return strings.Join(names, ", ")
}
func (t Track) Album() string {
	if len(t.Albums) > 0 {
		return t.Albums[0].Title
	}
	return ""
}

type Provider interface {
	RequestCode(context.Context) (DeviceCode, error)
	Poll(context.Context, string) (string, error)
	Collections(context.Context, string, bool) ([]Collection, error)
	Tracks(context.Context, string, []Ref) (map[string]Track, error)
	Download(context.Context, string, Track, string, func() error) error
}
type Client struct {
	HTTP      *http.Client
	APIBase   string
	OAuthBase string
}

func New() *Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = nil
	transport.DialContext = publicDial
	transport.MaxConnsPerHost = 2
	return &Client{HTTP: &http.Client{Transport: transport, Timeout: 45 * time.Second, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 || req.URL.Scheme != "https" {
			return errors.New("unsupported redirect")
		}
		if len(via) > 0 && via[0].Header.Get("Authorization") != "" && req.URL.Host != via[0].URL.Host {
			return errors.New("authenticated redirect blocked")
		}
		return nil
	}}, APIBase: "https://api.music.yandex.net", OAuthBase: "https://oauth.yandex.ru"}
}

const clientID = "23cabbbdc6cd418abb4b39c32c41195d"
const clientSecret = "53bc75238f0c4d08a118e51fe9203300" // Public Android OAuth application credential, same as the former adapter.
func (c *Client) request(ctx context.Context, method, address, token string, form url.Values) (*http.Response, error) {
	var body io.Reader
	if form != nil {
		body = strings.NewReader(form.Encode())
	}
	req, err := http.NewRequestWithContext(ctx, method, address, body)
	if err != nil {
		return nil, err
	}
	if form != nil {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	if token != "" {
		req.Header.Set("Authorization", "OAuth "+token)
	}
	req.Header.Set("User-Agent", "OleniyMusic/1.0")
	return c.HTTP.Do(req)
}
func (c *Client) json(ctx context.Context, method, address, token string, form url.Values, v any, wrapped bool) error {
	resp, err := c.request(ctx, method, address, token, form)
	if err != nil {
		return errors.New("Yandex request failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("Yandex HTTP %d", resp.StatusCode)
	}
	dec := json.NewDecoder(io.LimitReader(resp.Body, 32<<20))
	if wrapped {
		var envelope struct {
			Result json.RawMessage `json:"result"`
		}
		if err = dec.Decode(&envelope); err != nil {
			return err
		}
		return json.Unmarshal(envelope.Result, v)
	}
	return dec.Decode(v)
}
func (c *Client) RequestCode(ctx context.Context) (DeviceCode, error) {
	var code DeviceCode
	err := c.json(ctx, "POST", c.OAuthBase+"/device/code", "", url.Values{"client_id": {clientID}, "device_id": {fmt.Sprint(time.Now().UnixNano())}, "device_name": {"Олений Пенис"}}, &code, false)
	if err == nil && (code.DeviceCode == "" || code.UserCode == "" || code.ExpiresIn <= 0) {
		err = errors.New("invalid device code")
	}
	return code, err
}
func (c *Client) Poll(ctx context.Context, code string) (string, error) {
	resp, err := c.request(ctx, "POST", c.OAuthBase+"/token", "", url.Values{"grant_type": {"device_code"}, "code": {code}, "client_id": {clientID}, "client_secret": {clientSecret}})
	if err != nil {
		return "", errors.New("Yandex token request failed")
	}
	defer resp.Body.Close()
	var result struct {
		Token string `json:"access_token"`
		Error string `json:"error"`
	}
	if err = json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result); err != nil {
		return "", err
	}
	if result.Error == "authorization_pending" || result.Error == "slow_down" {
		return "", nil
	}
	if resp.StatusCode != 200 || result.Error != "" || result.Token == "" {
		return "", errors.New("Yandex authorization failed")
	}
	return result.Token, nil
}
func (c *Client) Collections(ctx context.Context, token string, include bool) ([]Collection, error) {
	var status struct {
		Account struct {
			UID ID `json:"uid"`
		} `json:"account"`
	}
	if err := c.json(ctx, "GET", c.APIBase+"/account/status", token, nil, &status, true); err != nil {
		return nil, err
	}
	if status.Account.UID == "" {
		return nil, errors.New("no Yandex account")
	}
	base := c.APIBase + "/users/" + url.PathEscape(string(status.Account.UID))
	var likes struct {
		Library struct {
			Tracks []Ref `json:"tracks"`
		} `json:"library"`
	}
	if err := c.json(ctx, "GET", base+"/likes/tracks", token, nil, &likes, true); err != nil {
		return nil, err
	}
	collections := []Collection{{Title: "Мне нравится · Яндекс", Key: "likes", Tracks: likes.Library.Tracks}}
	if include {
		var summaries []struct {
			Kind ID `json:"kind"`
		}
		if err := c.json(ctx, "GET", base+"/playlists/list", token, nil, &summaries, true); err != nil {
			return nil, err
		}
		for _, summary := range summaries {
			var p struct {
				Title  string `json:"title"`
				Tracks []Ref  `json:"tracks"`
			}
			if err := c.json(ctx, "GET", base+"/playlists/"+url.PathEscape(string(summary.Kind)), token, nil, &p, true); err != nil {
				return nil, err
			}
			if p.Title == "" {
				p.Title = "Яндекс"
			}
			collections = append(collections, Collection{Title: p.Title, Key: string(summary.Kind), Tracks: p.Tracks})
		}
	}
	return collections, nil
}
func (c *Client) Tracks(ctx context.Context, token string, refs []Ref) (map[string]Track, error) {
	ids := make([]string, 0, len(refs))
	for _, ref := range refs {
		ids = append(ids, ref.Key())
	}
	var tracks []Track
	err := c.json(ctx, "POST", c.APIBase+"/tracks", token, url.Values{"track-ids": {strings.Join(ids, ",")}}, &tracks, true)
	result := map[string]Track{}
	for _, t := range tracks {
		result[string(t.ID)] = t
	}
	return result, err
}
func (c *Client) Download(ctx context.Context, token string, t Track, target string, heartbeat func() error) error {
	var infos []struct {
		Codec   string `json:"codec"`
		Preview bool   `json:"preview"`
		Bitrate int    `json:"bitrateInKbps"`
		URL     string `json:"downloadInfoUrl"`
	}
	if err := c.json(ctx, "GET", c.APIBase+"/tracks/"+url.PathEscape(string(t.ID))+"/download-info", token, nil, &infos, true); err != nil {
		return err
	}
	best := ""
	bitrate := -1
	for _, info := range infos {
		if info.Codec == "mp3" && !info.Preview && info.Bitrate > bitrate {
			best = info.URL
			bitrate = info.Bitrate
		}
	}
	u, err := url.Parse(best)
	if err != nil || u.Scheme != "https" {
		return errors.New("no complete secure MP3")
	}
	// Token is only sent to the API, never to media hosts.
	resp, err := c.request(ctx, "GET", best, "", nil)
	if err != nil {
		return errors.New("download descriptor failed")
	}
	var descriptor struct {
		Host string `xml:"host"`
		Path string `xml:"path"`
		TS   string `xml:"ts"`
		S    string `xml:"s"`
	}
	err = xml.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&descriptor)
	resp.Body.Close()
	if err != nil || resp.StatusCode != 200 {
		return errors.New("invalid download descriptor")
	}
	host, err := url.Parse("https://" + descriptor.Host)
	if err != nil || host.Hostname() == "" || host.Host != descriptor.Host || !strings.HasPrefix(descriptor.Path, "/") {
		return errors.New("invalid media host")
	}
	sign := md5.Sum([]byte("XGRlBW9FXlekgbPrRHuSiA" + strings.TrimPrefix(descriptor.Path, "/") + descriptor.S))
	address := fmt.Sprintf("https://%s/get-mp3/%x/%s%s", descriptor.Host, sign, descriptor.TS, descriptor.Path)
	// Long downloads keep their own deadline; heartbeat renews the durable job lease.
	downloadCtx, cancel := context.WithTimeout(ctx, 4*time.Minute)
	defer cancel()
	resp, err = c.request(downloadCtx, "GET", address, "", nil)
	if err != nil {
		return errors.New("MP3 download failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 || resp.Request.URL.Scheme != "https" {
		return errors.New("invalid MP3 response")
	}
	reader := bufio.NewReader(resp.Body)
	sig, err := reader.Peek(3)
	if err != nil || !(string(sig) == "ID3" || sig[0] == 0xff && sig[1]&0xe0 == 0xe0) {
		return errors.New("not an MP3")
	}
	f, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	buffer := make([]byte, 256*1024)
	last := time.Now()
	var downloaded int64
	for {
		n, e := reader.Read(buffer)
		if n > 0 {
			downloaded += int64(n)
			if downloaded > 512<<20 {
				return errors.New("MP3 exceeds size limit")
			}
			if downloaded-int64(n) == 0 || downloaded%(4<<20) < int64(n) {
				free, e := media.FreeSpace(filepath.Dir(target))
				if e != nil {
					return e
				}
				if free < 2<<30 {
					return errors.New("insufficient media space")
				}
			}
			if _, err = f.Write(buffer[:n]); err != nil {
				return err
			}
		}
		if time.Since(last) >= 10*time.Second {
			if err = heartbeat(); err != nil {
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
	return f.Close()
}
