package media

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"os"
	"os/exec"
	"strconv"
	"time"

	"github.com/Miruale2/OleniyMusic/backend/internal/store"
)

const formats = "aac,aiff,asf,flac,matroska,webm,mov,mp3,ogg,wav"

type Transcoder struct {
	Store *store.Store
	Root  string
}

// Probe is also used to read metadata from ZIP entries without loading audio into memory.
func Probe(ctx context.Context, path string) (float64, map[string]string, error) {
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe", "-format_whitelist", formats, "-show_entries", "format=duration:format_tags=title,artist,album", "-of", "json", path)
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8"}
	data, err := cmd.Output()
	if err != nil {
		return 0, nil, errors.New("audio probe failed")
	}
	var p struct {
		Format struct {
			Duration string            `json:"duration"`
			Tags     map[string]string `json:"tags"`
		} `json:"format"`
	}
	if err = json.Unmarshal(data, &p); err != nil {
		return 0, nil, err
	}
	d, err := strconv.ParseFloat(p.Format.Duration, 64)
	if err != nil || math.IsNaN(d) || math.IsInf(d, 0) || d <= 0 || d > 86400 {
		return 0, nil, errors.New("invalid duration")
	}
	return d, p.Format.Tags, nil
}

// boundedBuffer prevents untrusted codec diagnostics from exhausting worker memory.
type boundedBuffer struct{ bytes.Buffer }

func (b *boundedBuffer) Write(p []byte) (int, error) {
	n := len(p)
	if b.Len() < 4096 {
		_, _ = b.Buffer.Write(p[:min(n, 4096-b.Len())])
	}
	return n, nil
}

func (t *Transcoder) Process(ctx context.Context, id string, bitrate int) error {
	source, err := Path(t.Root, id, ".source")
	if err != nil {
		return err
	}
	output, _ := Path(t.Root, id, ".opus")
	temp, _ := Path(t.Root, id, ".encoding")
	defer os.Remove(temp)
	duration, _, processErr := Probe(ctx, source)
	if processErr == nil {
		runCtx, cancel := context.WithTimeout(ctx, 90*time.Minute)
		cmd := exec.CommandContext(runCtx, "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-threads", "1", "-filter_threads", "1", "-protocol_whitelist", "file,pipe", "-format_whitelist", formats, "-i", source, "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1", "-ac", "2", "-ar", "48000", "-c:a", "libopus", "-threads", "1", "-b:a", strconv.Itoa(bitrate)+"k", "-vbr", "on", "-compression_level", "10", "-application", "audio", "-f", "opus", temp)
		cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8"}
		cmd.Stderr = &boundedBuffer{}
		processErr = cmd.Run()
		cancel()
	}
	var size int64
	if processErr == nil {
		info, e := os.Stat(temp)
		processErr = e
		if e == nil {
			size = info.Size()
			if size == 0 {
				processErr = errors.New("empty encoded audio")
			}
		}
	}
	if processErr == nil {
		processErr = os.Rename(temp, output)
	}
	// DB failure leaves the source available for the durable lease retry.
	var result sql.Result
	if processErr == nil {
		result, err = t.Store.DB.ExecContext(ctx, "UPDATE tracks SET status='ready',error='',duration_ms=$1,encoded_bytes=$2,lease_until=NULL WHERE id=$3", int64(math.Round(duration*1000)), size, id)
	} else {
		_, err = t.Store.DB.ExecContext(ctx, "UPDATE tracks SET status='failed',error='Не удалось декодировать аудио. Попробуйте другой исходный файл.',lease_until=NULL WHERE id=$1", id)
	}
	if err == nil {
		os.Remove(source)
		// An admin can delete a track/account while FFmpeg is running. Never
		// resurrect its media after the corresponding database row is gone.
		if result != nil {
			if count, e := result.RowsAffected(); e == nil && count == 0 {
				os.Remove(output)
			}
		}
	}
	return err
}
