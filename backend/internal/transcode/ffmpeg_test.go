package transcode

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

// These tests run the real ffmpeg and ffprobe. They skip when either is not
// installed; the backend Docker image has both, so run them there with:
//
//	docker run --rm -v "$PWD":/src -w /src golang:1.26-alpine \
//	  sh -c 'apk add --no-cache ffmpeg && go test ./internal/transcode/'
func requireFFmpeg(t *testing.T) (ffmpeg, ffprobe string) {
	t.Helper()
	ffmpeg, err1 := exec.LookPath("ffmpeg")
	ffprobe, err2 := exec.LookPath("ffprobe")
	if err1 != nil || err2 != nil {
		t.Skip("SKIP: ffmpeg/ffprobe not installed; these tests run in the Docker image (see ffmpeg_test.go)")
	}
	return ffmpeg, ffprobe
}

func newRealManager(t *testing.T) *Manager {
	t.Helper()
	ffmpeg, ffprobe := requireFFmpeg(t)
	return newTestManager(t, func(c *Config) {
		c.FFmpegPath = ffmpeg
		c.FFprobePath = ffprobe
	})
}

// genAudio renders a pink-noise-plus-tones source with ffmpeg.
func genAudio(t *testing.T, path string, seconds int, codecArgs ...string) {
	t.Helper()
	ffmpeg, _ := requireFFmpeg(t)
	d := strconv.Itoa(seconds)
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-y",
		"-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.3:sample_rate=44100:duration=" + d,
		"-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=" + d,
		"-f", "lavfi", "-i", "sine=frequency=660:sample_rate=44100:duration=" + d,
		"-filter_complex", "[0][1]amix=inputs=2[a];[a][2]join=inputs=2:channel_layout=stereo",
	}
	args = append(args, codecArgs...)
	args = append(args, "file:"+path)
	if out, err := exec.Command(ffmpeg, args...).CombinedOutput(); err != nil {
		t.Fatalf("generating %s: %v\n%s", path, err, out)
	}
}

type probed struct {
	Streams []struct {
		CodecName  string `json:"codec_name"`
		SampleRate string `json:"sample_rate"`
		Channels   int    `json:"channels"`
	} `json:"streams"`
	Format struct {
		FormatName string `json:"format_name"`
		Duration   string `json:"duration"`
		Size       string `json:"size"`
	} `json:"format"`
}

func probeFile(t *testing.T, path string) probed {
	t.Helper()
	_, ffprobe := requireFFmpeg(t)
	out, err := exec.Command(ffprobe, "-v", "error", "-show_entries",
		"stream=codec_name,sample_rate,channels:format=format_name,duration,size",
		"-of", "json", "file:"+path).Output()
	if err != nil {
		t.Fatalf("ffprobe %s: %v", path, err)
	}
	var p probed
	if err := json.Unmarshal(out, &p); err != nil {
		t.Fatal(err)
	}
	return p
}

// Acceptance: a FLAC track requested twice with quality=medium is served from
// the cache the second time, supports Range, and is Ogg Opus at ~96 kbps.
func TestRealFLACMediumIsCachedOggOpus96k(t *testing.T) {
	m := newRealManager(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "-01 ünïcödé 曲 track.flac")
	genAudio(t, src, 30, "-c:a", "flac")
	lib := &library{}
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	start := time.Now()
	resp, first := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	elapsed := time.Since(start)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" {
		t.Fatalf("first: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
	t.Logf("30 s FLAC -> Opus 96k: %d bytes in %v (%.0fx realtime, includes HTTP)", len(first), elapsed, 30/elapsed.Seconds())
	waitNoJobs(t, m)

	resp, second := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "HIT" {
		t.Fatalf("second: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
	if !bytes.Equal(first, second) {
		t.Fatal("progressive body differs from the cached file")
	}
	resp, part := mustFetch(t, streamURL(srv, 1, "medium"), map[string]string{"Range": "bytes=1000-1999"})
	if resp.StatusCode != http.StatusPartialContent || !bytes.Equal(part, second[1000:2000]) {
		t.Fatalf("range: status %d", resp.StatusCode)
	}

	entries, _ := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 1 {
		t.Fatalf("entries %v", entries)
	}
	p := probeFile(t, filepath.Join(m.cfg.CacheDir, entries[0]))
	if p.Format.FormatName != "ogg" || len(p.Streams) != 1 || p.Streams[0].CodecName != "opus" {
		t.Fatalf("cached file is %s/%v, want ogg/opus", p.Format.FormatName, p.Streams)
	}
	dur, _ := strconv.ParseFloat(p.Format.Duration, 64)
	if dur < 29.5 || dur > 30.5 {
		t.Fatalf("duration %v", dur)
	}
	kbps := float64(len(second)) * 8 / dur / 1000
	t.Logf("cached Ogg Opus: %.1f kbps over %.1f s", kbps, dur)
	if kbps < 80 || kbps > 112 {
		t.Fatalf("bitrate %.1f kbps, want about 96", kbps)
	}
}

// Acceptance: a 128 kbps MP3 requested at high (Opus 128k) is served as the
// original file.
func TestRealMP3At128kIsNotUpscaled(t *testing.T) {
	m := newRealManager(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "song 128.mp3")
	genAudio(t, src, 10, "-c:a", "libmp3lame", "-b:a", "128k")
	original, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	lib := &library{}
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	resp, body := mustFetch(t, streamURL(srv, 1, "high"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) || resp.Header.Get("X-Transcode-Cache") != "" {
		t.Fatalf("high: status %d cache %q original %v", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"), bytes.Equal(body, original))
	}
	resp, body = mustFetch(t, streamURL(srv, 1, "low"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" || len(body) >= len(original) {
		t.Fatalf("low: status %d cache %q size %d vs %d", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"), len(body), len(original))
	}
}

// Edge case: a real ffmpeg killed by shutdown leaves no temporary file.
func TestRealCloseMidTranscode(t *testing.T) {
	m := newRealManager(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "long.flac")
	genAudio(t, src, 600, "-c:a", "flac")
	lib := &library{}
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp.Body.Close()
	readN(t, resp.Body, 1024)
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	entries, temps := cacheFiles(t, m.cfg.CacheDir)
	if len(entries)+len(temps) != 0 {
		t.Fatalf("after Close: %v %v", entries, temps)
	}
}

// TestRealTranscodeSpeed reports single-transcode throughput on this machine
// for a 4-minute stereo FLAC, matching the assessment's measurement.
func TestRealTranscodeSpeed(t *testing.T) {
	if testing.Short() {
		t.Skip("speed measurement skipped in -short mode")
	}
	ffmpeg, _ := requireFFmpeg(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "four-minutes.flac")
	genAudio(t, src, 240, "-c:a", "flac")
	srcInfo, _ := os.Stat(src)
	for _, p := range []Preset{High, Medium, Low} {
		out := filepath.Join(dir, p.Name+".opus")
		f, err := os.Create(out)
		if err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command(ffmpeg, ffmpegArgs(src, sourceInfo{Codec: "flac", Channels: 2}, p)...)
		cmd.Stdout = f
		start := time.Now()
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
		elapsed := time.Since(start)
		f.Close()
		st, _ := os.Stat(out)
		t.Logf("%s: 240 s FLAC (%.1f MB) -> %.2f MB in %.2fs (%.0fx realtime, -threads 1)",
			p.Name, float64(srcInfo.Size())/1e6, float64(st.Size())/1e6, elapsed.Seconds(), 240/elapsed.Seconds())
	}
}
