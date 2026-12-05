package imports

import (
	"bytes"
	"encoding/binary"
	"errors"
	"os"
)

// archive/zip parses the central directory into memory before entries can be
// counted. Reject oversized directories first; large AUDIO data/ZIP64 remains
// supported without letting a tiny file declare millions of archive entries.
func boundedZip(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	size := info.Size()
	if size < 22 {
		return errors.New("invalid ZIP")
	}
	tail := make([]byte, min(size, 65557))
	if _, err = f.ReadAt(tail, size-int64(len(tail))); err != nil {
		return err
	}
	index := -1
	for pos := len(tail) - 22; pos >= 0; pos-- {
		if bytes.Equal(tail[pos:pos+4], []byte{'P', 'K', 5, 6}) && pos+22+int(binary.LittleEndian.Uint16(tail[pos+20:pos+22])) == len(tail) {
			index = pos
			break
		}
	}
	if index < 0 {
		return errors.New("ZIP end directory missing")
	}
	end := tail[index:]
	if binary.LittleEndian.Uint16(end[4:6]) != 0 || binary.LittleEndian.Uint16(end[6:8]) != 0 {
		return errors.New("split ZIP unsupported")
	}
	count := uint64(binary.LittleEndian.Uint16(end[10:12]))
	directory := uint64(binary.LittleEndian.Uint32(end[12:16]))
	if count == 65535 || directory == 0xffffffff || binary.LittleEndian.Uint32(end[16:20]) == 0xffffffff {
		endPosition := size - int64(len(tail)) + int64(index)
		locator := make([]byte, 20)
		if endPosition < 20 {
			return errors.New("invalid ZIP64 locator")
		}
		if _, err = f.ReadAt(locator, endPosition-20); err != nil {
			return err
		}
		if !bytes.Equal(locator[:4], []byte{'P', 'K', 6, 7}) || binary.LittleEndian.Uint32(locator[16:]) != 1 {
			return errors.New("invalid ZIP64")
		}
		offset := binary.LittleEndian.Uint64(locator[8:16])
		if offset > uint64(size-56) {
			return errors.New("invalid ZIP64 offset")
		}
		record := make([]byte, 56)
		if _, err = f.ReadAt(record, int64(offset)); err != nil {
			return err
		}
		if !bytes.Equal(record[:4], []byte{'P', 'K', 6, 6}) || binary.LittleEndian.Uint32(record[16:20]) != 0 || binary.LittleEndian.Uint32(record[20:24]) != 0 {
			return errors.New("invalid ZIP64 directory")
		}
		count = binary.LittleEndian.Uint64(record[32:40])
		directory = binary.LittleEndian.Uint64(record[40:48])
	}
	if count == 0 || count > 50000 || directory > 4<<20 || directory > uint64(size) {
		return errors.New("ZIP directory exceeds memory bounds")
	}
	return nil
}
