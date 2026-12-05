package httpapi

import (
	"net/http/httptest"
	"testing"
)

func TestAuthenticationLimitDoesNotTrustArbitraryForwardedHeaders(t *testing.T) {
	s := Server{}
	s.Config.AuthRateLimit = 1
	r := httptest.NewRequest("POST", "/api/auth/login", nil)
	r.RemoteAddr = "192.0.2.1:123"
	r.Header.Set("X-Real-IP", "198.51.100.1")
	if err := s.limitAuthentication(r); err != nil {
		t.Fatal(err)
	}
	r.Header.Set("X-Real-IP", "198.51.100.2")
	if err := s.limitAuthentication(r); err == nil {
		t.Fatal("spoofed proxy header bypassed the limit")
	}
	s.Config.TrustProxy = true
	if err := s.limitAuthentication(r); err != nil {
		t.Fatal("explicit private proxy not used", err)
	}
}
func TestScryptAdmissionIsBounded(t *testing.T) {
	if err := acquirePassword(); err != nil {
		t.Fatal(err)
	}
	defer releasePassword()
	if err := acquirePassword(); err == nil {
		t.Fatal("concurrent unbounded scrypt")
	}
}
