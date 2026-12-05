package httpapi

import (
	"io"
	"mime/multipart"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/Miruale2/OleniyMusic/backend/internal/config"
)

func TestLargeMultipartStreamsToMediaNotTmpfs(t *testing.T) {
	root, tmp := t.TempDir(), t.TempDir()
	t.Setenv("TMPDIR", tmp)
	reader, writer := io.Pipe()
	form := multipart.NewWriter(writer)
	go func() {
		part, e := form.CreateFormFile("file", "music.mp3")
		if e == nil {
			chunk := make([]byte, 256<<10)
			for range 80 {
				if _, e = part.Write(chunk); e != nil {
					break
				}
			}
		}
		if e == nil {
			e = form.WriteField("title", "After file")
		}
		if e == nil {
			e = form.Close()
		}
		writer.CloseWithError(e)
	}()
	defer reader.Close()
	request := httptest.NewRequest("POST", "/api/upload/tracks", reader)
	request.Header.Set("Content-Type", form.FormDataContentType())
	server := Server{Config: config.Config{MediaRoot: root}}
	stage, err := server.stageUpload(httptest.NewRecorder(), request, 32<<20)
	if err != nil {
		t.Fatal(err)
	}
	defer stage.close()
	if stage.Size != 20<<20 || stage.Fields.Get("title") != "After file" {
		t.Fatal(stage)
	}
	files, err := os.ReadDir(tmp)
	if err != nil || len(files) != 0 {
		t.Fatal("multipart used tmpfs", files, err)
	}
	if !strings.HasPrefix(stage.Path, root) {
		t.Fatal(stage.Path)
	}
}

func TestMultipartFloodIsBoundedAndStagingCleaned(t *testing.T) {
	var data strings.Builder
	form := multipart.NewWriter(&data)
	for range 30 {
		if err := form.WriteField("same", ""); err != nil {
			t.Fatal(err)
		}
	}
	form.Close()
	request := httptest.NewRequest("POST", "/api/upload/zip", strings.NewReader(data.String()))
	request.Header.Set("Content-Type", form.FormDataContentType())
	root := t.TempDir()
	server := Server{Config: config.Config{MediaRoot: root}}
	if _, err := server.stageUpload(httptest.NewRecorder(), request, 1024); err == nil {
		t.Fatal("unbounded parts accepted")
	}
	files, _ := os.ReadDir(root)
	if len(files) != 0 {
		t.Fatal("staging leaked")
	}
}

func TestOversizedUploadDoesNotLeavePartialAudio(t *testing.T) {
	var data strings.Builder
	form := multipart.NewWriter(&data)
	part, err := form.CreateFormFile("file", "large.mp3")
	if err != nil {
		t.Fatal(err)
	}
	part.Write([]byte(strings.Repeat("x", 4096)))
	form.Close()
	request := httptest.NewRequest("POST", "/api/upload/tracks", strings.NewReader(data.String()))
	request.Header.Set("Content-Type", form.FormDataContentType())
	root := t.TempDir()
	server := Server{Config: config.Config{MediaRoot: root}}
	if _, err = server.stageUpload(httptest.NewRecorder(), request, 1024); err == nil {
		t.Fatal("size bound ignored")
	}
	files, _ := os.ReadDir(root)
	if len(files) != 0 {
		t.Fatal("partial upload retained")
	}
}
