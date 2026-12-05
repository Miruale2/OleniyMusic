package httpapi

import (
	"net/http"
)

// Fail fast rather than queue unbounded database work / goroutines. Separate
// streaming slots keep long music responses from starving account requests.
var requestSlots = make(chan struct{}, 12)
var streamSlots = make(chan struct{}, 8)

func bounded(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		slots := requestSlots
		if len(r.URL.Path) >= 12 && r.URL.Path[:12] == "/api/stream/" {
			slots = streamSlots
		}
		select {
		case slots <- struct{}{}:
			defer func() { <-slots }()
			next.ServeHTTP(w, r)
		default:
			w.Header().Set("Retry-After", "2")
			respondError(w, problem(503, "Сервис занят. Повторите позже"))
		}
	})
}
