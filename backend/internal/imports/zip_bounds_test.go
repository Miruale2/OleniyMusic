package imports

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
)

func TestZipDirectoryBoundsBeforeAllocation(t *testing.T) {
	var buf bytes.Buffer
	archive := zip.NewWriter(&buf)
	file, err := archive.Create("music.mp3")
	if err != nil {
		t.Fatal(err)
	}
	file.Write([]byte("ID3test"))
	archive.Close()
	path := filepath.Join(t.TempDir(), "archive.zip")
	os.WriteFile(path, buf.Bytes(), 0600)
	if err = boundedZip(path); err != nil {
		t.Fatal(err)
	}
	data := append([]byte(nil), buf.Bytes()...)
	pos := bytes.LastIndex(data, []byte{'P', 'K', 5, 6})
	binary.LittleEndian.PutUint32(data[pos+12:pos+16], 32<<20)
	os.WriteFile(path, data, 0600)
	if boundedZip(path) == nil {
		t.Fatal("unbounded central directory accepted")
	}
	data = append([]byte(nil), buf.Bytes()...)
	binary.LittleEndian.PutUint16(data[pos+10:pos+12], 60000)
	os.WriteFile(path, data, 0600)
	if boundedZip(path) == nil {
		t.Fatal("excessive entry count accepted")
	}
}
