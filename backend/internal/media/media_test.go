package media

import (
	"path/filepath"
	"testing"
)

func TestRanges(t *testing.T) {
	cases := []struct {
		header     string
		start, end int64
		bad        bool
	}{{"", 0, 9, false}, {"bytes=2-4", 2, 4, false}, {"bytes=7-", 7, 9, false}, {"bytes=-3", 7, 9, false}, {"bytes=2-200", 2, 9, false}, {"bytes=30-", 0, 0, true}, {"bytes=4-2", 0, 0, true}, {"bytes=-0", 0, 0, true}, {"bytes=0-1,3-4", 0, 0, true}, {"bytes=-", 0, 0, true}, {"bytes=999999999999999999999999-", 0, 0, true}}
	for _, c := range cases {
		t.Run(c.header, func(t *testing.T) {
			a, b, partial, err := ByteRange(c.header, 10)
			if (err != nil) != c.bad {
				t.Fatalf("err=%v", err)
			}
			if !c.bad && (a != c.start || b != c.end || partial != (c.header != "")) {
				t.Fatalf("%d,%d,%v", a, b, partial)
			}
		})
	}
}
func TestMediaPath(t *testing.T) {
	root := t.TempDir()
	for _, id := range []string{"../../etc/passwd", "", "zzzzzzzz-0000-0000-0000-000000000000"} {
		if _, err := Path(root, id, ".source"); err == nil {
			t.Fatal("unsafe ID accepted")
		}
	}
	p, err := Path(root, "12345678-1234-1234-1234-123456789abc", ".opus")
	if err != nil || filepath.Dir(p) != root {
		t.Fatal(p, err)
	}
}
