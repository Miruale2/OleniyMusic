package security

import (
	"encoding/base64"
	"testing"
)

func TestPythonPasswordCompatibility(t *testing.T) {
	const saved = "AAECAwQFBgcICQoLDA0OD2F85MDH0ZOYC/13niHEILpdUPCArI+hz8cMbWP/ynJU"
	if !PasswordMatches("legacy-password", saved) || PasswordMatches("wrong-password", saved) || PasswordMatches("x", "broken") {
		t.Fatal("Python password compatibility")
	}
	hash, err := PasswordHash("new-password")
	if err != nil || !PasswordMatches("new-password", hash) {
		t.Fatal(err)
	}
}
func TestPythonFernetCompatibility(t *testing.T) {
	f, err := NewFernet("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=")
	if err != nil {
		t.Fatal(err)
	}
	const token = "gAAAAABrErVDIx7XSW7buqBPU4YjdePV8aFNG1NHhkGVWDDFkAUs3IwiO08ARy1IkIW4sRYba9_iOZLwcPbUVPHiW4hMuadznHPUMM9lwiWfrF5mbhLbUVz3RnO5nz47F3z_gKdaAzrJDJSfmfQV9IomPBRWpzzWdg=="
	var p map[string]any
	if err = f.Decrypt(token, &p); err != nil || p["token"] != "legacy-yandex-token" {
		t.Fatal("legacy payload", err)
	}
	encrypted, err := f.Encrypt(p)
	if err != nil {
		t.Fatal(err)
	}
	if err = f.Decrypt(encrypted, &p); err != nil {
		t.Fatal(err)
	}
	b, _ := base64.URLEncoding.DecodeString(encrypted)
	b[30] ^= 1
	if f.Decrypt(base64.URLEncoding.EncodeToString(b), &p) == nil {
		t.Fatal("tampered token accepted")
	}
	if _, err = NewFernet("bad"); err == nil {
		t.Fatal("invalid key accepted")
	}
}
