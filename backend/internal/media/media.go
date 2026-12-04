package media

import (
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

func Path(root, id, suffix string) (string, error) {
	// Only canonical UUID filenames can reach the filesystem.
	if len(id) != 36 || id[8] != '-' || id[13] != '-' || id[18] != '-' || id[23] != '-' {
		return "", errors.New("invalid track ID")
	}
	raw := strings.ReplaceAll(id, "-", "")
	if len(raw) != 32 {
		return "", errors.New("invalid track ID")
	}
	if _, err := hex.DecodeString(raw); err != nil {
		return "", err
	}
	return filepath.Join(root, strings.ToLower(id)+suffix), nil
}

var rangePattern = regexp.MustCompile(`^bytes=([0-9]*)-([0-9]*)$`)

func ByteRange(value string, size int64) (start, end int64, partial bool, err error) {
	if value == "" {
		return 0, size - 1, false, nil
	}
	bad := errors.New("invalid byte range")
	m := rangePattern.FindStringSubmatch(value)
	if m == nil || (m[1] == "" && m[2] == "") {
		return 0, 0, false, bad
	}
	end = size - 1
	if m[1] != "" {
		start, err = strconv.ParseInt(m[1], 10, 64)
		if err != nil {
			return 0, 0, false, bad
		}
		if m[2] != "" {
			n, e := strconv.ParseInt(m[2], 10, 64)
			if e != nil {
				return 0, 0, false, bad
			}
			if n < end {
				end = n
			}
		}
	} else {
		n, e := strconv.ParseInt(m[2], 10, 64)
		if e != nil || n <= 0 {
			return 0, 0, false, bad
		}
		start = max(0, size-n)
	}
	if start > end || start >= size {
		return 0, 0, false, bad
	}
	return start, end, true, nil
}

var ErrTooLarge = errors.New("upload too large")

func Save(reader io.Reader, path string, limit int64) (int64, error) {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return 0, err
	}
	var n int64
	if limit > 0 {
		n, err = io.Copy(f, io.LimitReader(reader, limit+1))
		if n > limit {
			err = ErrTooLarge
		}
	} else {
		n, err = io.Copy(f, reader)
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		os.Remove(path)
	}
	return n, err
}
