package security

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"time"
)

// Fernet uses the existing IMPORT_KEY, so queued Python imports remain readable.
type Fernet struct{ key []byte }

func NewFernet(key string) (*Fernet, error) {
	b, err := base64.URLEncoding.DecodeString(key)
	if err != nil || len(b) != 32 {
		return nil, errors.New("IMPORT_KEY must be a URL-safe base64 Fernet key")
	}
	return &Fernet{key: b}, nil
}

func (f *Fernet) Encrypt(v any) (string, error) {
	plain, err := json.Marshal(v)
	if err != nil {
		return "", err
	}
	padding := aes.BlockSize - len(plain)%aes.BlockSize
	for i := 0; i < padding; i++ {
		plain = append(plain, byte(padding))
	}
	b := make([]byte, 25+len(plain))
	b[0] = 0x80
	binary.BigEndian.PutUint64(b[1:9], uint64(time.Now().Unix()))
	if _, err := rand.Read(b[9:25]); err != nil {
		return "", err
	}
	block, err := aes.NewCipher(f.key[16:])
	if err != nil {
		return "", err
	}
	cipher.NewCBCEncrypter(block, b[9:25]).CryptBlocks(b[25:], plain)
	mac := hmac.New(sha256.New, f.key[:16])
	mac.Write(b)
	return base64.URLEncoding.EncodeToString(append(b, mac.Sum(nil)...)), nil
}

func (f *Fernet) Decrypt(token string, v any) error {
	b, err := base64.URLEncoding.DecodeString(token)
	if err != nil || len(b) < 73 || b[0] != 0x80 {
		return errors.New("invalid encrypted payload")
	}
	data, signature := b[:len(b)-32], b[len(b)-32:]
	mac := hmac.New(sha256.New, f.key[:16])
	mac.Write(data)
	if !hmac.Equal(signature, mac.Sum(nil)) || (len(data)-25)%aes.BlockSize != 0 {
		return errors.New("invalid encrypted payload")
	}
	block, err := aes.NewCipher(f.key[16:])
	if err != nil {
		return err
	}
	plain := make([]byte, len(data)-25)
	cipher.NewCBCDecrypter(block, data[9:25]).CryptBlocks(plain, data[25:])
	n := int(plain[len(plain)-1])
	if n < 1 || n > aes.BlockSize || n > len(plain) {
		return errors.New("invalid padding")
	}
	for _, b := range plain[len(plain)-n:] {
		if int(b) != n {
			return errors.New("invalid padding")
		}
	}
	return json.Unmarshal(plain[:len(plain)-n], v)
}
