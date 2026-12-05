package httpapi

import (
	"net"
	"net/http"
	"time"
)

// One scrypt operation at a time bounds unauthenticated memory consumption.
var passwordSlot = make(chan struct{}, 1)

type authWindow struct {
	start time.Time
	count int
}

func acquirePassword() error {
	select {
	case passwordSlot <- struct{}{}:
		return nil
	default:
		return problem(429, "Слишком много запросов входа. Повторите позже")
	}
}
func releasePassword() { <-passwordSlot }

func (s *Server) limitAuthentication(r *http.Request) error {
	if s.Config.AuthRateLimit <= 0 {
		return nil
	}
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	// Enable only behind the private, non-published API and OUR reverse proxy.
	// The proxy must OVERWRITE, not append, this header.
	if s.Config.TrustProxy {
		if ip := net.ParseIP(r.Header.Get("X-Real-IP")); ip != nil {
			host = ip.String()
		}
	}
	now := time.Now()
	s.authMu.Lock()
	defer s.authMu.Unlock()
	if s.authWindows == nil {
		s.authWindows = map[string]authWindow{}
	}
	for key, window := range s.authWindows {
		if now.Sub(window.start) >= time.Minute {
			delete(s.authWindows, key)
		}
	}
	window, exists := s.authWindows[host]
	if !exists {
		if len(s.authWindows) >= 4096 {
			return problem(429, "Повторите вход позже")
		}
		window = authWindow{start: now}
	}
	if window.count >= s.Config.AuthRateLimit {
		return problem(429, "Слишком много попыток. Повторите через минуту")
	}
	window.count++
	s.authWindows[host] = window
	return nil
}
