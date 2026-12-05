package httpapi

import (
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestRequestConcurrencyIsBoundedAndSlotsRecovered(t *testing.T) {
	var active, peak, rejected atomic.Int32
	h := bounded(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := active.Add(1)
		for old := peak.Load(); n > old && !peak.CompareAndSwap(old, n); old = peak.Load() {
		}
		defer active.Add(-1)
		time.Sleep(5 * time.Millisecond)
		w.WriteHeader(200)
	}))
	var wg sync.WaitGroup
	for range 100 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			w := httptest.NewRecorder()
			h.ServeHTTP(w, httptest.NewRequest("GET", "/api/catalog/tracks", nil))
			if w.Code == 503 {
				rejected.Add(1)
			} else if w.Code != 200 {
				t.Errorf("status %d", w.Code)
			}
		}()
	}
	wg.Wait()
	if peak.Load() > 12 || rejected.Load() == 0 || len(requestSlots) != 0 {
		t.Fatal("unbounded work or leaked slots", peak.Load(), rejected.Load(), len(requestSlots))
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/health/live", nil))
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
}
