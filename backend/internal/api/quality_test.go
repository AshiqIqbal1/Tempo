package api

import (
	"bytes"
	"fmt"
	"net/http"
	"path/filepath"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
)

func withTranscoder(m *transcode.Manager) envOption {
	return func(c *envConfig) { c.Transcoder = m }
}

// addFLAC stores a stand-in FLAC file in the library and returns its track id
// and bytes.
func (e *testEnv) addFLAC(name string) (int64, []byte) {
	e.t.Helper()
	original := bytes.Repeat([]byte("fLaC original bytes "), 500)
	id := e.addTrack(models.Track{Title: name, Path: e.addFile(name+".flac", original)})
	return id, original
}

// Existing app URLs (no quality parameter) and quality=original keep serving
// the original file unchanged, including Range requests.
func TestQualityOriginalUnchanged(t *testing.T) {
	e := newEnv(t)
	id, original := e.addFLAC("song")
	base := fmt.Sprintf("/tracks/%d/stream", id)
	for _, u := range []string{base, base + "?quality=original"} {
		rec := e.get(u)
		if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), original) {
			t.Fatalf("%s: status %d, original %v", u, rec.Code, bytes.Equal(rec.Body.Bytes(), original))
		}
		rec = e.get(u, "Range", "bytes=4-11")
		if rec.Code != http.StatusPartialContent || !bytes.Equal(rec.Body.Bytes(), original[4:12]) {
			t.Fatalf("%s range: status %d", u, rec.Code)
		}
	}
}

// An unknown quality is a 400 in the API's JSON error envelope that names the
// accepted values.
func TestQualityUnknownIsBadRequest(t *testing.T) {
	e := newEnv(t)
	id, _ := e.addFLAC("song")
	env := assertError(t, e.get(fmt.Sprintf("/tracks/%d/stream?quality=ultra", id)), http.StatusBadRequest, "bad_request")
	for _, want := range []string{"ultra", "original", "high", "medium", "low"} {
		if !strings.Contains(env.Error.Message, want) {
			t.Errorf("message %q does not mention %q", env.Error.Message, want)
		}
	}
}

// Without a working transcoder a quality request still plays the original.
func TestQualityFallsBackToOriginal(t *testing.T) {
	disabled, err := transcode.New(transcode.Config{
		CacheDir:      filepath.Join(t.TempDir(), "cache"),
		MaxCacheBytes: 1 << 20,
		MaxConcurrent: 1,
		FFmpegPath:    filepath.Join(t.TempDir(), "missing-ffmpeg"),
		FFprobePath:   filepath.Join(t.TempDir(), "missing-ffprobe"),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = disabled.Close() })
	for name, tc := range map[string]*transcode.Manager{"nil": nil, "ffmpeg missing": disabled} {
		e := newEnv(t, withTranscoder(tc))
		id, original := e.addFLAC("song")
		rec := e.get(fmt.Sprintf("/tracks/%d/stream?quality=medium", id))
		if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), original) {
			t.Fatalf("%s: status %d, original %v", name, rec.Code, bytes.Equal(rec.Body.Bytes(), original))
		}
	}
}
