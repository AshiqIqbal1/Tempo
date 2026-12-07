//go:build unix

package api

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
)

// fakeOpus is what the fake ffmpeg writes to stdout.
const fakeOpus = "OggS fake opus output from the test ffmpeg\n"

// fakeTools are shell-script stand-ins for ffprobe and ffmpeg. Every probe and
// transcode appends "<pid> <args>" to its log, so a test can tell whether a
// process ran on a file and find it.
type fakeTools struct {
	ffmpeg, ffprobe       string
	ffmpegLog, ffprobeLog string
}

// newFakeTools writes the fakes. ffprobe always describes a 10 s stereo FLAC.
// ffmpeg writes fakeOpus and exits, or with hang set keeps running (as itself,
// through exec) after the first output until it is killed.
func newFakeTools(t *testing.T, hang bool) fakeTools {
	t.Helper()
	dir := t.TempDir()
	ft := fakeTools{
		ffmpeg:     filepath.Join(dir, "ffmpeg"),
		ffprobe:    filepath.Join(dir, "ffprobe"),
		ffmpegLog:  filepath.Join(dir, "ffmpeg.log"),
		ffprobeLog: filepath.Join(dir, "ffprobe.log"),
	}
	end := "exit 0"
	if hang {
		end = "exec sleep 120"
	}
	ffmpeg := fmt.Sprintf(`#!/bin/sh
case "$*" in *encoder=libopus*) echo 'Encoder libopus [libopus Opus]:'; exit 0;; esac
echo "$$ $*" >> '%s'
printf '%%s' '%s'
%s
`, ft.ffmpegLog, fakeOpus, end)
	ffprobe := fmt.Sprintf(`#!/bin/sh
echo "$$ $*" >> '%s'
echo '{"streams":[{"codec_name":"flac","channels":2}],"format":{"duration":"10.000000","bit_rate":"900000"}}'
`, ft.ffprobeLog)
	for path, script := range map[string]string{ft.ffmpeg: ffmpeg, ft.ffprobe: ffprobe} {
		if err := os.WriteFile(path, []byte(script), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return ft
}

// runs returns the logged invocations, one "<pid> <args>" line each.
func runs(t *testing.T, log string) []string {
	t.Helper()
	b, err := os.ReadFile(log)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	return strings.Split(strings.TrimSpace(string(b)), "\n")
}

// newFakeTranscoder returns an enabled transcoder that runs the fakes.
func newFakeTranscoder(t *testing.T, ft fakeTools, mods ...func(*transcode.Config)) (*transcode.Manager, string) {
	t.Helper()
	cacheDir := filepath.Join(t.TempDir(), "cache")
	cfg := transcode.Config{
		CacheDir:      cacheDir,
		MaxCacheBytes: 1 << 30,
		MaxConcurrent: 2,
		QueueTimeout:  5 * time.Second,
		FFmpegPath:    ft.ffmpeg,
		FFprobePath:   ft.ffprobe,
	}
	for _, mod := range mods {
		mod(&cfg)
	}
	tc, err := transcode.New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if !tc.Enabled() {
		t.Fatal("transcoder did not accept the fake ffmpeg")
	}
	t.Cleanup(func() { _ = tc.Close() })
	return tc, cacheDir
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// Criterion: the MUSIC_DIR check applies to every quality. A track whose real
// location is outside the music folder is refused before the transcoder sees
// it, so neither ffprobe nor ffmpeg ever runs on it.
func TestQualityRefusesFilesOutsideMusicDirWithoutRunningFFmpeg(t *testing.T) {
	ft := newFakeTools(t, false)
	tc, _ := newFakeTranscoder(t, ft)
	e := newEnv(t, withTranscoder(tc))

	secret := []byte("TOP SECRET server file")
	outside := t.TempDir()
	secretPath := filepath.Join(outside, "secret.flac")
	if err := os.WriteFile(secretPath, secret, 0o644); err != nil {
		t.Fatal(err)
	}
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
		"symlinked file to outside":      symlink(secretPath, "evil.flac"),
		"file under symlinked directory": filepath.Join(symlink(outside, "LinkedDir"), "secret.flac"),
		"database path outside":          secretPath,
		"dot-dot path":                   e.musicDir + "/../../" + filepath.Base(outside) + "/secret.flac",
	}
	for name, p := range refused {
		id := e.addTrack(models.Track{Title: name, Path: p})
		for _, q := range []string{"high", "medium", "low", "original"} {
			rec := e.get(fmt.Sprintf("/tracks/%d/stream?quality=%s", id, q))
			if bytes.Contains(rec.Body.Bytes(), secret) || strings.Contains(rec.Body.String(), fakeOpus) {
				t.Fatalf("%s, quality=%s: served content for a file outside MUSIC_DIR", name, q)
			}
			assertError(t, rec, http.StatusNotFound, "not_found")
		}
	}
	if got := runs(t, ft.ffprobeLog); len(got) != 0 {
		t.Errorf("ffprobe ran on refused files: %q", got)
	}
	if got := runs(t, ft.ffmpegLog); len(got) != 0 {
		t.Errorf("ffmpeg ran on refused files: %q", got)
	}

	// Control: the same fakes do run for a file inside the library, so the
	// empty logs above mean the refused files never reached them.
	id, _ := e.addFLAC("inside")
	rec := e.get(fmt.Sprintf("/tracks/%d/stream?quality=medium", id))
	if rec.Code != http.StatusOK || rec.Body.String() != fakeOpus || rec.Header().Get("Content-Type") != "audio/ogg" {
		t.Fatalf("inside track: status %d, type %q, body %q", rec.Code, rec.Header().Get("Content-Type"), rec.Body.String())
	}
	if len(runs(t, ft.ffprobeLog)) != 1 || len(runs(t, ft.ffmpegLog)) != 1 {
		t.Fatalf("inside track: ffprobe ran %d times, ffmpeg %d, want 1 each",
			len(runs(t, ft.ffprobeLog)), len(runs(t, ft.ffmpegLog)))
	}
}

// Criterion: shutdown kills running ffmpeg processes and removes their
// temporary files at once, so a first-play stream that is waiting on ffmpeg
// ends instead of holding the drain until the shutdown timeout.
func TestShutdownStopsRunningTranscodes(t *testing.T) {
	ft := newFakeTools(t, true)
	tc, cacheDir := newFakeTranscoder(t, ft)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	e := newEnv(t, withContext(ctx), withTranscoder(tc))
	id, _ := e.addFLAC("long")

	const shutdownTimeout = 10 * time.Second
	addr, done := startServer(t, ctx, NewServer("", e.authed(), discardLogger()), shutdownTimeout)
	resp, err := http.Get(fmt.Sprintf("http://%s/tracks/%d/stream?quality=medium", addr, id))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	first := make([]byte, len(fakeOpus))
	if _, err := io.ReadFull(resp.Body, first); err != nil || string(first) != fakeOpus {
		t.Fatalf("first output: %q, %v", first, err)
	}

	// ffmpeg is running and its partial output is on disk.
	ran := runs(t, ft.ffmpegLog)
	if len(ran) != 1 {
		t.Fatalf("ffmpeg runs: %q", ran)
	}
	pidField, _, _ := strings.Cut(ran[0], " ")
	pid, err := strconv.Atoi(pidField)
	if err != nil {
		t.Fatalf("ffmpeg log line %q: %v", ran[0], err)
	}
	if err := syscall.Kill(pid, 0); err != nil {
		t.Fatalf("ffmpeg %d is not running before shutdown: %v", pid, err)
	}
	partials := func() []string {
		m, err := filepath.Glob(filepath.Join(cacheDir, "*.part"))
		if err != nil {
			t.Fatal(err)
		}
		return m
	}
	if len(partials()) != 1 {
		t.Fatalf("partial files before shutdown: %q", partials())
	}

	begin := time.Now()
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Serve: %v", err)
		}
	case <-time.After(shutdownTimeout / 2):
		t.Fatal("the transcoded stream held the shutdown; ffmpeg was not stopped")
	}
	t.Logf("shutdown took %v", time.Since(begin))

	// The stream is cut off, not ended as if the track were complete.
	if _, err := io.ReadAll(resp.Body); err == nil {
		t.Error("stream ended cleanly at shutdown; want an aborted response")
	}
	waitFor(t, "ffmpeg to be killed", func() bool {
		return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH)
	})
	waitFor(t, "partial files to be removed", func() bool { return len(partials()) == 0 })
}

// Criterion: when every transcode slot stays busy, the stream endpoint answers
// 503 in the API's JSON error envelope with Retry-After, like every other
// error, instead of a plain-text body.
func TestQualityBusyIsJSONUnavailable(t *testing.T) {
	ft := newFakeTools(t, true)
	tc, _ := newFakeTranscoder(t, ft, func(c *transcode.Config) {
		c.MaxConcurrent = 1
		c.QueueTimeout = 300 * time.Millisecond
	})
	e := newEnv(t, withTranscoder(tc))
	first, _ := e.addFLAC("first")
	second, _ := e.addFLAC("second")
	srv := httptest.NewServer(e.authed())
	defer srv.Close()

	resp, err := http.Get(fmt.Sprintf("%s/tracks/%d/stream?quality=medium", srv.URL, first))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if _, err := io.ReadFull(resp.Body, make([]byte, len(fakeOpus))); err != nil {
		t.Fatal(err)
	}

	rec := e.get(fmt.Sprintf("/tracks/%d/stream?quality=medium", second))
	assertError(t, rec, http.StatusServiceUnavailable, "unavailable")
	if rec.Header().Get("Retry-After") == "" {
		t.Error("503 without Retry-After")
	}
}

// Criterion: transcoded streams are not cut off by the server's read and
// write timeouts. Both a first play (progressive, from the growing temporary
// file) and a cached play last several times longer than the timeouts here,
// and the output is larger than loopback socket buffers, so the slow reader
// really blocks the handler.
func TestTranscodedStreamsOutliveServerTimeouts(t *testing.T) {
	const size = 24 << 20
	ft := newFakeTools(t, false)
	slow := `#!/bin/sh
case "$*" in *encoder=libopus*) echo 'Encoder libopus [libopus Opus]:'; exit 0;; esac
i=0
while [ $i -lt 24 ]; do head -c 1048576 /dev/zero; sleep 0.03; i=$((i+1)); done
`
	if err := os.WriteFile(ft.ffmpeg, []byte(slow), 0o755); err != nil {
		t.Fatal(err)
	}
	tc, _ := newFakeTranscoder(t, ft)
	e := newEnv(t, withTranscoder(tc))
	id, _ := e.addFLAC("long")

	const timeout = 200 * time.Millisecond
	srv := NewServer("", e.authed(), discardLogger())
	srv.WriteTimeout = timeout
	srv.ReadTimeout = timeout
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr, _ := startServer(t, ctx, srv, time.Second)
	url := fmt.Sprintf("http://%s/tracks/%d/stream?quality=medium", addr, id)

	get := func(label string, progressive bool, pause time.Duration) {
		t.Helper()
		begin := time.Now()
		resp, err := http.Get(url)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if got := resp.Header.Get("X-Transcode-Cache"); got != label {
			t.Fatalf("%s: X-Transcode-Cache = %q", label, got)
		}
		if got := resp.ContentLength < 0; got != progressive {
			t.Fatalf("%s: Content-Length %d, progressive %v", label, resp.ContentLength, progressive)
		}
		total := 0
		buf := make([]byte, 256<<10)
		for {
			n, err := resp.Body.Read(buf)
			total += n
			if err == io.EOF {
				break
			}
			if err != nil {
				t.Fatalf("%s: read %d of %d bytes: %v", label, total, size, err)
			}
			time.Sleep(pause)
		}
		if took := time.Since(begin); took < 2*timeout {
			t.Fatalf("%s: took %v, too fast to prove the %v timeouts were lifted", label, took, timeout)
		}
		if total != size {
			t.Fatalf("%s: got %d bytes, want %d", label, total, size)
		}
	}
	get("MISS", true, 0)
	waitFor(t, "the transcode to be cached", func() bool { return tc.Stats().Jobs == 0 })
	get("HIT", false, 20*time.Millisecond)
}
