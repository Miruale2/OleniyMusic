// Package security preserves the Python server's password and token formats.
package security

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"strings"

	"golang.org/x/crypto/argon2"
	"golang.org/x/crypto/scrypt"
)

func PasswordHash(password string) (string, error) {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	key := argon2.IDKey([]byte(password), salt, 2, 19*1024, 1, 32)
	return "$argon2id$v=19$m=19456,t=2,p=1$" + base64.RawStdEncoding.EncodeToString(salt) + "$" + base64.RawStdEncoding.EncodeToString(key), nil
}

func PasswordMatches(password, saved string) bool {
	if strings.HasPrefix(saved, "$argon2id$") {
		parts := strings.Split(saved, "$")
		// Never honor untrusted work factors: corrupted DB data must not force
		// arbitrary KDF RAM/CPU allocations. Accept only our versioned profile.
		if len(parts) != 6 || parts[2] != "v=19" || parts[3] != "m=19456,t=2,p=1" {
			return false
		}
		salt, e := base64.RawStdEncoding.Strict().DecodeString(parts[4])
		if e != nil || len(salt) != 16 {
			return false
		}
		want, e := base64.RawStdEncoding.Strict().DecodeString(parts[5])
		if e != nil || len(want) != 32 {
			return false
		}
		got := argon2.IDKey([]byte(password), salt, 2, 19*1024, 1, 32)
		return subtle.ConstantTimeCompare(got, want) == 1
	}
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
