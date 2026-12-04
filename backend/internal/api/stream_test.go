package api

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Criterion: audio files are served with correct MIME types.
func TestStreamContentTypes(t *testing.T) {
	e := newEnv(t)
	for ext, want := range map[string]string{
		".mp3":  "audio/mpeg",
		".flac": "audio/flac",
		".m4a":  "audio/mp4",
		".m4b":  "audio/mp4",
		".ogg":  "audio/ogg",
		".opus": "audio/ogg",
		".wav":  "audio/wav",
		".MP3":  "audio/mpeg",
		".M4B":  "audio/mp4",
	} {
		t.Run(ext, func(t *testing.T) {
			p := e.addFile("Types/file"+ext, []byte("not really audio, just bytes"))
			id := e.addTrack(models.Track{Title: "t" + ext, Path: p})
			rec := e.get(fmt.Sprintf("/tracks/%d/stream", id))
			if rec.Code != http.StatusOK {
				t.Fatalf("status %d %s", rec.Code, rec.Body.String())
			}
			if got := rec.Header().Get("Content-Type"); got != want {
				t.Fatalf("Content-Type = %q, want %q", got, want)
			}
		})
	}
}

// Range requests and HEAD keep working (seeking in the player depends on them).
func TestStreamRangeAndHead(t *testing.T) {
	e := newEnv(t)
	data := bytes.Repeat([]byte("0123456789"), 1000)
	id := e.addTrack(models.Track{Title: "r", Path: e.addFile("r.flac", data)})

	rec := e.get(fmt.Sprintf("/tracks/%d/stream", id), "Range", "bytes=1000-1999")
	if rec.Code != http.StatusPartialContent || rec.Body.Len() != 1000 || rec.Header().Get("Content-Range") != "bytes 1000-1999/10000" {
		t.Fatalf("range: %d len=%d %q", rec.Code, rec.Body.Len(), rec.Header().Get("Content-Range"))
	}
	if rec.Header().Get("Accept-Ranges") != "bytes" {
		t.Errorf("Accept-Ranges = %q", rec.Header().Get("Accept-Ranges"))
	}
	head := e.do(http.MethodHead, fmt.Sprintf("/tracks/%d/stream", id), nil)
	if head.Code != http.StatusOK || head.Header().Get("Content-Length") != "10000" || head.Header().Get("Content-Type") != "audio/flac" {
		t.Fatalf("HEAD: %d %v", head.Code, head.Header())
	}
}

func TestStreamMissingTrackOrFile(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.get("/tracks/4242/stream"), http.StatusNotFound, "not_found")
	id := e.addTrack(models.Track{Title: "gone", Path: filepath.Join(e.musicDir, "gone.mp3")})
	assertError(t, e.get(fmt.Sprintf("/tracks/%d/stream", id)), http.StatusNotFound, "not_found")
	dirID := e.addTrack(models.Track{Title: "dir", Path: filepath.Dir(e.addFile("Folder/x.mp3", []byte("x")))})
	assertError(t, e.get(fmt.Sprintf("/tracks/%d/stream", dirID)), http.StatusNotFound, "not_found")
}

// Criterion and edge case: the stream handler resolves the real path and refuses
// anything outside MUSIC_DIR, including symlinks that escape it.
func TestStreamRefusesFilesOutsideMusicDir(t *testing.T) {
	e := newEnv(t)
	secret := []byte("TOP SECRET server file")
	outside := t.TempDir()
	secretPath := filepath.Join(outside, "secret.mp3")
	if err := os.WriteFile(secretPath, secret, 0o644); err != nil {
		t.Fatal(err)
	}
	inside := []byte("legit audio inside the library")
	realSong := e.addFile("Real/song.mp3", inside)

	symlink := func(target, rel string) string {
		p := filepath.Join(e.musicDir, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, p); err != nil {
			t.Fatal(err)
		}
		return p
	}

	refused := map[string]string{
		"symlinked file to outside":      symlink(secretPath, "evil.mp3"),
		"relative symlink to outside":    symlink(filepath.Join("..", "..", filepath.Base(outside), "secret.mp3"), "rel-evil.mp3"),
		"file under symlinked directory": filepath.Join(symlink(outside, "LinkedDir"), "secret.mp3"),
		"database path outside":          secretPath,
		"dot-dot path":                   e.musicDir + "/../../" + filepath.Base(outside) + "/secret.mp3",
	}
	for name, p := range refused {
		t.Run(name, func(t *testing.T) {
			id := e.addTrack(models.Track{Title: name, Path: p})
			rec := e.get(fmt.Sprintf("/tracks/%d/stream", id))
			if bytes.Contains(rec.Body.Bytes(), secret) {
				t.Fatalf("served a file outside MUSIC_DIR")
			}
			assertError(t, rec, http.StatusNotFound, "not_found")
		})
	}
	if !strings.Contains(e.logs.String(), "outside MUSIC_DIR") {
		t.Errorf("refusals were not logged:\n%s", e.logs.String())
	}

	allowed := map[string]string{
		"absolute symlink inside": symlink(realSong, "Favs/abs.mp3"),
		"relative symlink inside": symlink(filepath.Join("..", "Real", "song.mp3"), "Favs/rel.mp3"),
	}
	for name, p := range allowed {
		t.Run(name, func(t *testing.T) {
			id := e.addTrack(models.Track{Title: name, Path: p})
			rec := e.get(fmt.Sprintf("/tracks/%d/stream", id))
			if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), inside) {
				t.Fatalf("status %d body %q", rec.Code, rec.Body.String())
			}
		})
	}
}

// MUSIC_DIR itself may be a symlink (for example /music -> /mnt/data/music).
func TestStreamWithSymlinkedMusicDir(t *testing.T) {
	e := newEnv(t)
	content := []byte("audio")
	e.addFile("A/song.ogg", content)
	link := filepath.Join(t.TempDir(), "music-link")
	if err := os.Symlink(e.musicDir, link); err != nil {
		t.Fatal(err)
	}
	o := e.opts
	o.MusicDir = link
	h := NewRouter(o)
	id := e.addTrack(models.Track{Title: "song", Path: filepath.Join(link, "A", "song.ogg")})
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", fmt.Sprintf("/tracks/%d/stream", id), nil)
	req.Header.Set("Authorization", "Bearer "+e.adminToken)
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), content) {
		t.Fatalf("status %d body %q", rec.Code, rec.Body.String())
	}
}

// Edge case: a client that disconnects mid-stream does not produce error log spam.
func TestClientDisconnectMidStreamIsQuiet(t *testing.T) {
	e := newEnv(t)
	big := bytes.Repeat([]byte{0xAB}, 16<<20)
	id := e.addTrack(models.Track{Title: "big", Path: e.addFile("big.flac", big)})
	srv := httptest.NewServer(e.authed())
	defer srv.Close()

	resp, err := http.Get(fmt.Sprintf("%s/tracks/%d/stream", srv.URL, id))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadFull(resp.Body, make([]byte, 64<<10)); err != nil {
		t.Fatal(err)
	}
	resp.Body.Close() // closes the connection before the body is done

	logs := e.logs.waitForRequestLog(t, 1)
	if logs[0]["status"] != float64(200) || logs[0]["level"] != "INFO" {
		t.Errorf("request log = %v", logs[0])
	}
	for _, l := range e.logs.entries(t) {
		if l["level"] == "WARN" || l["level"] == "ERROR" {
			t.Errorf("disconnect produced a %v log: %v", l["level"], l)
		}
	}
}

// Art keeps working and reports its real image type.
func TestArtContentType(t *testing.T) {
	e := newEnv(t)
	png := append([]byte("\x89PNG\r\n\x1a\n"), make([]byte, 64)...)
	jpg := append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, make([]byte, 64)...)
	withArt := func(title string, art, thumb []byte) int64 {
		tr := models.Track{Title: title, Artist: "Artist", Album: "Album", Path: filepath.Join(e.musicDir, title+".mp3")}
		id, _, err := e.store.InsertTrack(db.NewTrack{Track: tr, Art: art, Thumbnail: thumb})
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	pngID := withArt("png", png, jpg)
	jpgID := withArt("jpg", jpg, jpg)
	for target, want := range map[string]string{
		fmt.Sprintf("/tracks/%d/art", pngID):           "image/png",
		fmt.Sprintf("/tracks/%d/art", jpgID):           "image/jpeg",
		fmt.Sprintf("/tracks/%d/art/thumbnail", pngID): "image/jpeg",
	} {
		rec := e.get(target)
		if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != want {
			t.Errorf("%s: %d %q, want %q", target, rec.Code, rec.Header().Get("Content-Type"), want)
		}
		if rec.Header().Get("Cache-Control") == "" {
			t.Errorf("%s: no Cache-Control", target)
		}
	}
	assertError(t, e.get("/tracks/999/art"), http.StatusNotFound, "not_found")
	assertError(t, e.get("/tracks/999/art/thumbnail"), http.StatusNotFound, "not_found")
}
