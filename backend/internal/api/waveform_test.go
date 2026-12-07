package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/waveform"
)

// withWaveformDecoder builds the analyser over the env's own store, with
// decode in place of ffmpeg.
func withWaveformDecoder(decode waveform.DecodeFunc, opts ...waveform.Option) envOption {
	return func(c *envConfig) {
		store := c.Store.(waveform.Store)
		c.Waveforms = waveform.New(context.Background(), store, "ffmpeg",
			append([]waveform.Option{waveform.WithDecoder(decode)}, opts...)...)
	}
}

func withWaveforms(a *waveform.Analyzer) envOption {
	return func(c *envConfig) { c.Waveforms = a }
}

func peaksOf(v byte) []byte {
	out := make([]byte, waveform.Points)
	for i := range out {
		out[i] = v + byte(i%7)
	}
	return out
}

type waveformReply struct {
	Status string `json:"status"`
	Peaks  []int  `json:"peaks"`
}

func decodeWaveform(t *testing.T, rec *httptest.ResponseRecorder) waveformReply {
	t.Helper()
	var b waveformReply
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return b
}

// trackWithFile stores a track whose audio file exists under the music folder.
func trackWithFile(e *testEnv, name string) int64 {
	e.t.Helper()
	p := e.addFile(name, []byte("audio bytes"))
	return e.addTrack(models.Track{Title: name, Path: p})
}

func waveformURL(id int64) string {
	return "/api/v1/tracks/" + strconv.FormatInt(id, 10) + "/waveform"
}

func TestWaveformReadyReturnsOneHundredTwentyPeaks(t *testing.T) {
	var calls atomic.Int32
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		calls.Add(1)
		return peaksOf(10), nil
	}))
	id := trackWithFile(e, "song.mp3")

	rec := e.get(waveformURL(id))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body %s", rec.Code, rec.Body.String())
	}
	body := decodeWaveform(t, rec)
	if body.Status != "ready" || len(body.Peaks) != waveform.Points {
		t.Fatalf("body = %q with %d peaks, want ready with %d", body.Status, len(body.Peaks), waveform.Points)
	}
	for i, v := range body.Peaks {
		if v < 0 || v > 255 {
			t.Fatalf("peak %d = %d, outside 0..255", i, v)
		}
	}

	again := e.get(waveformURL(id))
	if again.Code != http.StatusOK || calls.Load() != 1 {
		t.Fatalf("second request: status %d, decodes %d; want 200 and one decode", again.Code, calls.Load())
	}
}

func TestWaveformPendingIs202WithoutPeaks(t *testing.T) {
	release := make(chan struct{})
	t.Cleanup(func() { close(release) })
	e := newEnv(t, withWaveformDecoder(func(ctx context.Context, _ string) ([]byte, error) {
		select {
		case <-release:
			return peaksOf(1), nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}, waveform.WithWait(20*time.Millisecond)))
	id := trackWithFile(e, "slow.mp3")

	rec := e.get(waveformURL(id))
	if rec.Code != http.StatusAccepted {
		t.Fatalf("status = %d, want 202 while analysing", rec.Code)
	}
	if body := decodeWaveform(t, rec); body.Status != "pending" || body.Peaks != nil {
		t.Fatalf("body = %+v, want pending with null peaks", body)
	}
}

func TestWaveformFailedIs200WithoutPeaks(t *testing.T) {
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		return nil, fmt.Errorf("%w: invalid data found", waveform.ErrUndecodable)
	}))
	id := trackWithFile(e, "broken.mp3")

	rec := e.get(waveformURL(id))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200 for a corrupt file", rec.Code)
	}
	if body := decodeWaveform(t, rec); body.Status != "failed" || body.Peaks != nil {
		t.Fatalf("body = %+v, want failed with null peaks", body)
	}
}

func TestWaveformWithoutFFmpegIsUnavailable(t *testing.T) {
	// No store is needed: an unavailable analyser never reads or writes one.
	e := newEnv(t, withWaveforms(waveform.New(context.Background(), nil, "tempo-no-such-ffmpeg-binary")))
	id := trackWithFile(e, "song.mp3")

	rec := e.get(waveformURL(id))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	if body := decodeWaveform(t, rec); body.Status != "unavailable" || body.Peaks != nil {
		t.Fatalf("body = %+v, want unavailable with null peaks", body)
	}
}

func TestWaveformWithNoAnalyserIsUnavailable(t *testing.T) {
	e := newEnv(t)
	id := trackWithFile(e, "song.mp3")
	rec := e.get(waveformURL(id))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	if body := decodeWaveform(t, rec); body.Status != "unavailable" {
		t.Fatalf("body = %+v, want unavailable", body)
	}
}

func TestWaveformUnknownTrackIs404(t *testing.T) {
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		return peaksOf(1), nil
	}))
	assertError(t, e.get(waveformURL(999)), http.StatusNotFound, "not_found")
}

func TestWaveformMissingFileIs404(t *testing.T) {
	var calls atomic.Int32
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		calls.Add(1)
		return peaksOf(1), nil
	}))
	id := e.addTrack(models.Track{Title: "gone", Path: filepath.Join(e.musicDir, "gone.mp3")})

	if rec := e.get(waveformURL(id)); rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d, want 404 for a missing file", rec.Code)
	}
	if calls.Load() != 0 {
		t.Fatal("ffmpeg ran for a file that does not exist")
	}
}

func TestWaveformOutsideMusicDirIs404AndNeverDecoded(t *testing.T) {
	var calls atomic.Int32
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		calls.Add(1)
		return peaksOf(1), nil
	}))
	outside := filepath.Join(t.TempDir(), "outside.mp3")
	if err := os.WriteFile(outside, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	id := e.addTrack(models.Track{Title: "outside", Path: outside})

	if rec := e.get(waveformURL(id)); rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d, want 404 for a file outside MUSIC_DIR", rec.Code)
	}
	if calls.Load() != 0 {
		t.Fatal("ffmpeg ran on a file outside MUSIC_DIR")
	}
}

func TestWaveformIsOnlyUnderAPIv1(t *testing.T) {
	e := newEnv(t, withWaveformDecoder(func(context.Context, string) ([]byte, error) {
		return peaksOf(1), nil
	}))
	id := trackWithFile(e, "song.mp3")
	unversioned := "/tracks/" + strconv.FormatInt(id, 10) + "/waveform"
	if rec := e.get(unversioned); rec.Code != http.StatusNotFound {
		t.Fatalf("unversioned route status = %d, want 404 (the waveform is new under /api/v1 only)", rec.Code)
	}
}
