// Package security preserves the Python server's password and token formats.
package security

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"

	"golang.org/x/crypto/scrypt"
)

func PasswordHash(password string) (string, error) {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	key, err := scrypt.Key([]byte(password), salt, 16384, 8, 1, 32)
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(append(salt, key...)), nil
}

func PasswordMatches(password, saved string) bool {
	raw, err := base64.StdEncoding.Strict().DecodeString(saved)
	if err != nil || len(raw) != 48 {
		return false
	}
	key, err := scrypt.Key([]byte(password), raw[:16], 16384, 8, 1, 32)
	return err == nil && subtle.ConstantTimeCompare(key, raw[16:]) == 1
}

func Token() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

func Digest(token string) string {
	h := sha256.Sum256([]byte(token))
	return hex.EncodeToString(h[:])
}
