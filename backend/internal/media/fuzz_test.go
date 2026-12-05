package media

import "testing"

func FuzzByteRange(f *testing.F) {
	for _, value := range []string{"", "bytes=0-10", "bytes=-50", "bytes=2-1", "bytes=1-2,3-4", "bytes=999999999999999999999-"} {
		f.Add(value, int64(100))
	}
	f.Fuzz(func(t *testing.T, value string, size int64) {
		if len(value) > 4096 || size < 0 {
			return
		}
		start, end, partial, err := ByteRange(value, size)
		if err == nil && partial && (start < 0 || end < start || end >= size) {
			t.Fatalf("invalid accepted range %q size=%d start=%d end=%d", value, size, start, end)
		}
	})
}
