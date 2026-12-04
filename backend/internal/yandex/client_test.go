package yandex

import (
	"context"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"testing"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestAdapterWireContract(t *testing.T) {
	pending := true
	c := New()
	c.HTTP.Transport = transport(func(r *http.Request) (*http.Response, error) {
		status := 200
		body := ""
		if r.URL.Host == "api.music.yandex.net" && r.Header.Get("Authorization") != "OAuth TOKEN" {
			t.Error("missing API auth")
		}
		if r.URL.Host != "api.music.yandex.net" && r.Header.Get("Authorization") != "" {
			t.Error("token leaked to media")
		}
		switch r.URL.Path {
		case "/device/code":
			r.ParseForm()
			if r.Form.Get("client_id") == "" {
				t.Error("missing OAuth client")
			}
			body = `{"device_code":"DEVICE","user_code":"CODE","verification_url":"https://ya.ru/device","expires_in":600,"interval":5}`
		case "/token":
			if pending {
				status = 400
				body = `{"error":"authorization_pending"}`
			} else {
				body = `{"access_token":"TOKEN"}`
			}
		case "/account/status":
			body = `{"result":{"account":{"uid":42}}}`
		case "/users/42/likes/tracks":
			body = `{"result":{"library":{"tracks":[{"id":"123","albumId":10}]}}}`
		case "/users/42/playlists/list":
			body = `{"result":[{"kind":9}]}`
		case "/users/42/playlists/9":
			body = `{"result":{"title":"List","tracks":[{"id":123,"albumId":"10"}]}}`
		case "/tracks":
			r.ParseForm()
			if r.Form.Get("track-ids") != "123:10" {
				t.Error(r.Form)
			}
			body = `{"result":[{"id":123,"title":"Track","available":true}]}`
		case "/tracks/123/download-info":
			body = `{"result":[{"codec":"mp3","preview":true,"bitrateInKbps":320,"downloadInfoUrl":"https://cdn.test/preview"},{"codec":"mp3","preview":false,"bitrateInKbps":192,"downloadInfoUrl":"https://cdn.test/descriptor"}]}`
		case "/descriptor":
			body = `<download-info><host>cdn.test</host><path>/audio.mp3</path><ts>123</ts><s>salt</s></download-info>`
		default:
			if !strings.HasPrefix(r.URL.Path, "/get-mp3/") {
				t.Error("unexpected URL", r.URL)
			}
			body = "ID3audio"
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header), Request: r}, nil
	})
	ctx := context.Background()
	code, err := c.RequestCode(ctx)
	if err != nil || code.DeviceCode != "DEVICE" {
		t.Fatal(code, err)
	}
	token, err := c.Poll(ctx, "DEVICE")
	if err != nil || token != "" {
		t.Fatal(token, err)
	}
	pending = false
	token, err = c.Poll(ctx, "DEVICE")
	if err != nil || token != "TOKEN" {
		t.Fatal(token, err)
	}
	collections, err := c.Collections(ctx, token, true)
	if err != nil || len(collections) != 2 || collections[1].Tracks[0].Key() != "123:10" {
		t.Fatal(collections, err)
	}
	tracks, err := c.Tracks(ctx, token, collections[0].Tracks)
	if err != nil || tracks["123"].Title != "Track" {
		t.Fatal(tracks, err)
	}
	target := t.TempDir() + "/track.mp3"
	if err = c.Download(ctx, token, tracks["123"], target, func() error { return nil }); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(target)
	if err != nil || string(data) != "ID3audio" {
		t.Fatal(string(data), err)
	}
	if c.HTTP.CheckRedirect(&http.Request{URL: mustURL("http://cdn.test")}, nil) == nil {
		t.Fatal("insecure redirect accepted")
	}
}

func mustURL(raw string) *url.URL {
	u, err := url.Parse(raw)
	if err != nil {
		panic(err)
	}
	return u
}
