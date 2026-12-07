package transcode

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// Acceptance: quality=original or no quality parameter serves the original
// file unchanged, with Range support, and never runs ffmpeg.
func TestOriginalServedUnchanged(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	src, original := writeSource(t, t.TempDir(), "song.flac", defaultFakeSpec())
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	for _, q := range []string{"", "original"} {
		resp, body := mustFetch(t, streamURL(srv, 1, q), nil)
		if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
			t.Fatalf("quality %q: status %d, body equal %v", q, resp.StatusCode, bytes.Equal(body, original))
		}
		resp, body = mustFetch(t, streamURL(srv, 1, q), map[string]string{"Range": "bytes=10-19"})
		if resp.StatusCode != http.StatusPartialContent || !bytes.Equal(body, original[10:20]) {
			t.Fatalf("quality %q range: status %d body %q", q, resp.StatusCode, body)
		}
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times for original quality", n)
	}
}

// Acceptance: the first request transcodes, the second is served from the
// cache file with Content-Length and Range support.
func TestCacheMissThenHitWithRange(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	src, _ := writeSource(t, t.TempDir(), "song.flac", spec)
	lib.add(7, src)
	srv := newTestServer(t, m, lib)
	want := fakeOutput(spec.Bytes)

	resp, body := mustFetch(t, streamURL(srv, 7, "medium"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" {
		t.Fatalf("first: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
	if !bytes.Equal(body, want) {
		t.Fatalf("first body: got %d bytes, want %d", len(body), len(want))
	}
	if ct := resp.Header.Get("Content-Type"); ct != "audio/ogg" {
		t.Fatalf("content type %q", ct)
	}
	waitNoJobs(t, m)

	resp, body = mustFetch(t, streamURL(srv, 7, "medium"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "HIT" {
		t.Fatalf("second: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
	if resp.ContentLength != int64(len(want)) || !bytes.Equal(body, want) {
		t.Fatalf("second: content length %d, body equal %v", resp.ContentLength, bytes.Equal(body, want))
	}

	resp, body = mustFetch(t, streamURL(srv, 7, "medium"), map[string]string{"Range": "bytes=100-199"})
	if resp.StatusCode != http.StatusPartialContent {
		t.Fatalf("range: status %d", resp.StatusCode)
	}
	if got := resp.Header.Get("Content-Range"); got != fmt.Sprintf("bytes 100-199/%d", len(want)) {
		t.Fatalf("Content-Range %q", got)
	}
	if !bytes.Equal(body, want[100:200]) {
		t.Fatal("range body mismatch")
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times, want 1", n)
	}
	entries, temps := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 1 || len(temps) != 0 {
		t.Fatalf("cache dir: entries %v temps %v", entries, temps)
	}
}

// Acceptance: an uncached play streams progressively from the growing
// temporary file, then the file is renamed into the cache.
func TestFirstPlayStreamsBeforeTranscodeCompletes(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 8<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	want := fakeOutput(spec.Bytes)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK || resp.ContentLength != -1 {
		t.Fatalf("status %d content length %d", resp.StatusCode, resp.ContentLength)
	}
	first := readN(t, resp.Body, 8<<10)
	if !bytes.Equal(first, want[:8<<10]) {
		t.Fatal("first bytes mismatch")
	}
	entries, temps := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 0 || len(temps) != 1 {
		t.Fatalf("mid-transcode cache dir: entries %v temps %v", entries, temps)
	}
	release(t, gate)
	rest, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(append(first, rest...), want) {
		t.Fatal("full progressive body mismatch")
	}
	waitNoJobs(t, m)
	entries, temps = cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 1 || len(temps) != 0 {
		t.Fatalf("after completion: entries %v temps %v", entries, temps)
	}
}

// Edge case: a seek (Range) during the first transcode waits for completion
// and is then answered from the cache file.
func TestRangeDuringTranscodeWaitsForCompletion(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	want := fakeOutput(spec.Bytes)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	first := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer first.Body.Close()
	readN(t, first.Body, 4<<10)

	type result struct {
		resp *http.Response
		body []byte
		err  error
	}
	done := make(chan result, 1)
	go func() {
		resp, body, err := fetch(t, streamURL(srv, 1, "medium"), map[string]string{"Range": "bytes=10000-10999"})
		done <- result{resp, body, err}
	}()
	select {
	case r := <-done:
		t.Fatalf("range request returned before the transcode finished: %+v", r.resp)
	case <-time.After(150 * time.Millisecond):
	}
	release(t, gate)
	r := <-done
	if r.err != nil {
		t.Fatal(r.err)
	}
	if r.resp.StatusCode != http.StatusPartialContent || !bytes.Equal(r.body, want[10000:11000]) {
		t.Fatalf("range: status %d, body equal %v", r.resp.StatusCode, bytes.Equal(r.body, want[10000:11000]))
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times, want 1", n)
	}
}

// Acceptance: never transcode a lossy source already at or below the target
// bitrate (128 kbps MP3 with quality=high serves the original).
func TestNoUpscaleOfLowBitrateLossySource(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"mp3","channels":2,"bit_rate":"128000"}],"format":{"duration":"240.0","bit_rate":"131000"}}`
	src, original := writeSource(t, t.TempDir(), "song.mp3", spec)
	lib.add(3, src)
	srv := newTestServer(t, m, lib)

	resp, body := mustFetch(t, streamURL(srv, 3, "high"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
		t.Fatalf("high: status %d, original %v", resp.StatusCode, bytes.Equal(body, original))
	}
	if resp.Header.Get("X-Transcode-Cache") != "" {
		t.Fatalf("original response carried X-Transcode-Cache %q", resp.Header.Get("X-Transcode-Cache"))
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times for a source below the target", n)
	}

	resp, body = mustFetch(t, streamURL(srv, 3, "low"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" || bytes.Equal(body, original) {
		t.Fatalf("low: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
}

// Acceptance: an Opus file whose container is inflated by embedded cover art
// is judged by its audio packets alone. Packets of 240 bytes every 20 ms are
// exactly 96 kbps, so at medium it is served as is, even though the whole
// file (here 3.3 MB over 240 s, about 110 kbps) would look larger.
func TestCoverArtDoesNotInflateLossyBitrate(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"opus","channels":2}],"format":{"duration":"240.0","bit_rate":"110000"}}`
	spec.Packets = []fakePackets{{Count: 12000, Seconds: 0.02, Size: 240}}
	src, original := writeSource(t, t.TempDir(), "song.opus", spec)
	lib.add(3, src)
	srv := newTestServer(t, m, lib)

	resp, body := mustFetch(t, streamURL(srv, 3, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) || resp.Header.Get("X-Transcode-Cache") != "" {
		t.Fatalf("medium: status %d cache %q original %v", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"), bytes.Equal(body, original))
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times for a 96 kbps Opus at medium", n)
	}
	resp, _ = mustFetch(t, streamURL(srv, 3, "low"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" {
		t.Fatalf("low: status %d cache %q", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
}

// Edge case: the bitrate of a long file is measured from its first two
// minutes only, so a 20-hour audiobook is not scanned in full before playback.
// This file is exactly 96 kbps (240 bytes per 20 ms) for its first 120 s and
// 320 kbps for the rest, so a full scan would measure about 319 kbps and
// transcode it at medium, while the bounded sample serves the original.
func TestLossyBitrateIsMeasuredFromABoundedSample(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"opus","channels":2}],"format":{"duration":"72000.0"}}`
	spec.Packets = []fakePackets{
		{Count: 6000, Seconds: 0.02, Size: 240},
		{Count: 3594000, Seconds: 0.02, Size: 800},
	}
	src, original := writeSource(t, t.TempDir(), "audiobook.opus", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) || resp.Header.Get("X-Transcode-Cache") != "" {
		t.Fatalf("medium: status %d cache %q original %v", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"), bytes.Equal(body, original))
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times", n)
	}
}

// Edge case: when measuring a lossy file fails, the original is served and
// the failure is remembered for that version of the file, so later plays do
// not run ffprobe again.
func TestFailedBitrateProbeIsCached(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"vorbis","channels":2}],"format":{"duration":"240.0"}}`
	spec.ProbeFail = true
	src, original := writeSource(t, t.TempDir(), "song.ogg", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	for i := range 3 {
		resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
		if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
			t.Fatalf("play %d: status %d, original %v", i, resp.StatusCode, bytes.Equal(body, original))
		}
	}
	probes := func() int {
		raw, _ := os.ReadFile(src + ".probes")
		return len(strings.Split(strings.TrimSpace(string(raw)), "\n"))
	}
	if n := probes(); n != 2 {
		t.Fatalf("ffprobe ran %d times over three plays, want 2 (stream info and packets, once)", n)
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times", n)
	}

	// A new version of the file is probed again.
	future := time.Now().Add(time.Hour)
	if err := os.Chtimes(src, future, future); err != nil {
		t.Fatal(err)
	}
	mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if n := probes(); n != 4 {
		t.Fatalf("ffprobe ran %d times after the file changed, want 4", n)
	}

	// The failure is forgotten after failedTTL, so a passing problem does
	// not stop the track from being transcoded until a restart.
	m.probes.mu.Lock()
	for k, r := range m.probes.m {
		r.at = r.at.Add(-failedTTL - time.Second)
		m.probes.m[k] = r
	}
	m.probes.mu.Unlock()
	mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if n := probes(); n != 6 {
		t.Fatalf("ffprobe ran %d times after the failure expired, want 6", n)
	}
}

// Edge case: a probe that times out (a slow disk, a busy CPU) serves the
// original without being remembered, so the next play probes again and
// transcodes.
func TestProbeTimeoutIsNotCached(t *testing.T) {
	old := probeTimeout
	probeTimeout = 300 * time.Millisecond
	t.Cleanup(func() { probeTimeout = old })
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"vorbis","channels":2}],"format":{"duration":"240.0"}}`
	spec.Packets = []fakePackets{{Count: 6000, Seconds: 0.02, Size: 800}}
	spec.ProbeDelayMS = 3000
	src, original := writeSource(t, t.TempDir(), "song.ogg", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
		t.Fatalf("timed-out probe: status %d, original %v", resp.StatusCode, bytes.Equal(body, original))
	}
	spec.ProbeDelayMS = 0
	writeSpec(t, src, spec)
	resp, _ = mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || resp.Header.Get("X-Transcode-Cache") != "MISS" {
		t.Fatalf("after the timeout: status %d cache %q, want a 320 kbps source transcoded", resp.StatusCode, resp.Header.Get("X-Transcode-Cache"))
	}
}

// Edge case: rapid skips on a single slot. Each abandoned transcode lingers
// for reconnects, but must give up the slot as soon as another track needs
// it, so skipping A, B, C plays C at once instead of waiting out the linger
// periods and getting 503.
func TestRapidSkipsFreeTheOnlySlot(t *testing.T) {
	m := newTestManager(t, func(c *Config) {
		c.MaxConcurrent = 1
		c.Linger = 30 * time.Second
		c.QueueTimeout = 3 * time.Second
	})
	lib := &library{}
	dir := t.TempDir()
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = filepath.Join(dir, "gate-never"), 4<<10
	var srcs []string
	for id := int64(1); id <= 2; id++ {
		src, _ := writeSource(t, dir, fmt.Sprintf("t%d.flac", id), spec)
		lib.add(id, src)
		srcs = append(srcs, src)
	}
	last, _ := writeSource(t, dir, "t3.flac", defaultFakeSpec())
	lib.add(3, last)
	srv := newTestServer(t, m, lib)

	for id := int64(1); id <= 2; id++ {
		ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
		resp := openStream(t, ctx, streamURL(srv, id, "medium"))
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("track %d: status %d", id, resp.StatusCode)
		}
		readN(t, resp.Body, 4<<10)
		cancel()
		resp.Body.Close()
	}
	start := time.Now()
	resp, body := mustFetch(t, streamURL(srv, 3, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, fakeOutput(defaultFakeSpec().Bytes)) {
		t.Fatalf("track 3: status %d, %d bytes after %v", resp.StatusCode, len(body), time.Since(start))
	}
	for _, src := range srcs {
		for _, pid := range runPIDs(src) {
			eventually(t, "abandoned ffmpeg to be killed", func() bool { return !processAlive(pid) })
		}
	}
	if got := m.maxRunning.Load(); got != 1 {
		t.Fatalf("max concurrent ffmpeg processes %d, want 1", got)
	}
}

// Acceptance: when a completed transcode pushes the cache over its cap, the
// least recently served entries are evicted until it is under the cap.
func TestLRUEvictionByLastServed(t *testing.T) {
	const size = 150 << 10
	m := newTestManager(t, func(c *Config) { c.MaxCacheBytes = 500 << 10 })
	lib := &library{}
	dir := t.TempDir()
	spec := defaultFakeSpec()
	spec.Bytes = size
	spec.Probe = `{"streams":[{"codec_name":"flac","channels":2}],"format":{"duration":"2.0"}}`
	for id := int64(1); id <= 4; id++ {
		src, _ := writeSource(t, dir, fmt.Sprintf("t%d.flac", id), spec)
		lib.add(id, src)
	}
	srv := newTestServer(t, m, lib)
	get := func(id int64) string {
		resp, body := mustFetch(t, streamURL(srv, id, "medium"), nil)
		if resp.StatusCode != http.StatusOK || len(body) != size {
			t.Fatalf("track %d: status %d len %d", id, resp.StatusCode, len(body))
		}
		waitNoJobs(t, m)
		return resp.Header.Get("X-Transcode-Cache")
	}
	get(1)
	get(2)
	get(3)
	if got := get(1); got != "HIT" { // track 1 is now the most recently served
		t.Fatalf("track 1 second play: %s", got)
	}
	get(4) // 4 x 150 KiB > 500 KiB: track 2 is the least recently served

	st := m.Stats()
	if st.Bytes > 500<<10 || st.Entries != 3 {
		t.Fatalf("stats after eviction: %+v", st)
	}
	for _, id := range []int64{1, 3, 4} {
		if got := get(id); got != "HIT" {
			t.Fatalf("track %d: cache %s, want HIT", id, got)
		}
	}
	if got := get(2); got != "MISS" {
		t.Fatalf("evicted track 2: cache %s, want MISS", got)
	}
}

// Acceptance: partial temporary files are deleted on start; completed
// entries survive a restart and keep their last-served order.
func TestStartupDeletesTempFilesAndIndexesCache(t *testing.T) {
	cacheDir := filepath.Join(t.TempDir(), "cache")
	if err := os.MkdirAll(cacheDir, 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name string, size int, mtime time.Time) {
		p := filepath.Join(cacheDir, name)
		if err := os.WriteFile(p, make([]byte, size), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, mtime, mtime); err != nil {
			t.Fatal(err)
		}
	}
	now := time.Now()
	write("tmp-123456.part", 1000, now)
	write("tmp-abc.part", 1000, now)
	write("notes.txt", 10, now)
	write("1_100_5_medium.opus", 300, now.Add(-3*time.Hour)) // oldest: evicted to fit the cap
	write("2_100_5_medium.opus", 300, now.Add(-2*time.Hour))
	write("3_100_5_high.opus", 300, now.Add(-1*time.Hour))

	m := newTestManager(t, func(c *Config) {
		c.CacheDir = cacheDir
		c.MaxCacheBytes = 700
	})
	st := m.Stats()
	if st.Entries != 2 || st.Bytes != 600 {
		t.Fatalf("stats %+v", st)
	}
	names, _ := os.ReadDir(cacheDir)
	var got []string
	for _, n := range names {
		got = append(got, n.Name())
	}
	want := []string{"2_100_5_medium.opus", "3_100_5_high.opus", "notes.txt"}
	if !slices.Equal(got, want) {
		t.Fatalf("cache dir after start: %v, want %v", got, want)
	}
}

// Acceptance: with concurrency limit N, N+1 simultaneous uncached requests
// run at most N ffmpeg processes and the extra request gets 503 with
// Retry-After once its wait expires.
func TestConcurrencyCapReturns503WithRetryAfter(t *testing.T) {
	m := newTestManager(t, func(c *Config) {
		c.MaxConcurrent = 2
		c.QueueTimeout = 200 * time.Millisecond
	})
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	for id := int64(1); id <= 3; id++ {
		src, _ := writeSource(t, dir, fmt.Sprintf("t%d.flac", id), spec)
		lib.add(id, src)
	}
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	var open []*http.Response
	for id := int64(1); id <= 2; id++ {
		resp := openStream(t, ctx, streamURL(srv, id, "medium"))
		defer resp.Body.Close()
		readN(t, resp.Body, 4<<10)
		open = append(open, resp)
	}
	resp, _ := mustFetch(t, streamURL(srv, 3, "medium"), nil)
	if resp.StatusCode != http.StatusServiceUnavailable || resp.Header.Get("Retry-After") == "" {
		t.Fatalf("third request: status %d Retry-After %q", resp.StatusCode, resp.Header.Get("Retry-After"))
	}
	release(t, gate)
	for _, r := range open {
		if _, err := io.ReadAll(r.Body); err != nil {
			t.Fatal(err)
		}
	}
	waitNoJobs(t, m)
	if got := m.maxRunning.Load(); got != 2 {
		t.Fatalf("max concurrent ffmpeg processes %d, want 2", got)
	}
	// The slot is free again, so a retry succeeds.
	resp, _ = mustFetch(t, streamURL(srv, 3, "medium"), nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("retry: status %d", resp.StatusCode)
	}
}

// Acceptance: the extra request waits briefly for a slot instead of failing
// when one frees up within the queue timeout.
func TestConcurrencyCapQueuesBriefly(t *testing.T) {
	m := newTestManager(t, func(c *Config) {
		c.MaxConcurrent = 1
		c.QueueTimeout = 10 * time.Second
	})
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src1, _ := writeSource(t, dir, "t1.flac", spec)
	src2, _ := writeSource(t, dir, "t2.flac", defaultFakeSpec())
	lib.add(1, src1)
	lib.add(2, src2)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	first := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer first.Body.Close()
	readN(t, first.Body, 4<<10)

	done := make(chan int, 1)
	go func() {
		resp, _, err := fetch(t, streamURL(srv, 2, "medium"), nil)
		if err != nil {
			done <- -1
			return
		}
		done <- resp.StatusCode
	}()
	time.Sleep(100 * time.Millisecond)
	if runCount(src2) != 0 {
		t.Fatal("second ffmpeg started while the only slot was busy")
	}
	release(t, gate)
	if code := <-done; code != http.StatusOK {
		t.Fatalf("queued request: status %d", code)
	}
	if got := m.maxRunning.Load(); got != 1 {
		t.Fatalf("max concurrent ffmpeg processes %d, want 1", got)
	}
}

// Acceptance: two simultaneous requests for the same track and preset share
// one ffmpeg process and both are served in full.
func TestSingleFlightSharesOneTranscode(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	want := fakeOutput(spec.Bytes)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	var wg sync.WaitGroup
	bodies := make([][]byte, 2)
	errs := make([]error, 2)
	started := make(chan struct{}, 2)
	for i := range 2 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req, _ := http.NewRequestWithContext(ctx, http.MethodGet, streamURL(srv, 1, "medium"), nil)
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				errs[i] = err
				started <- struct{}{}
				return
			}
			defer resp.Body.Close()
			head := make([]byte, 1024)
			_, err = io.ReadFull(resp.Body, head)
			started <- struct{}{}
			if err != nil {
				errs[i] = err
				return
			}
			rest, err := io.ReadAll(resp.Body)
			bodies[i], errs[i] = append(head, rest...), err
		}()
	}
	<-started
	<-started
	release(t, gate)
	wg.Wait()
	for i := range 2 {
		if errs[i] != nil || !bytes.Equal(bodies[i], want) {
			t.Fatalf("client %d: err %v, body equal %v", i, errs[i], bytes.Equal(bodies[i], want))
		}
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times, want 1", n)
	}
}

// Acceptance: a changed source (mtime or size) is never served from a stale
// cache entry, and the stale entry is removed.
func TestSourceChangeInvalidatesCache(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	src, _ := writeSource(t, t.TempDir(), "song.flac", defaultFakeSpec())
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	play := func() string {
		resp, _ := mustFetch(t, streamURL(srv, 1, "medium"), nil)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status %d", resp.StatusCode)
		}
		waitNoJobs(t, m)
		return resp.Header.Get("X-Transcode-Cache")
	}
	if got := play(); got != "MISS" {
		t.Fatalf("first play %s", got)
	}
	if got := play(); got != "HIT" {
		t.Fatalf("second play %s", got)
	}

	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(src, later, later); err != nil {
		t.Fatal(err)
	}
	if got := play(); got != "MISS" {
		t.Fatalf("after mtime change: %s", got)
	}

	f, err := os.OpenFile(src, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString("more"); err != nil {
		t.Fatal(err)
	}
	f.Close()
	if err := os.Chtimes(src, later, later); err != nil { // same mtime, new size
		t.Fatal(err)
	}
	if got := play(); got != "MISS" {
		t.Fatalf("after size change: %s", got)
	}
	if n := runCount(src); n != 3 {
		t.Fatalf("ffmpeg ran %d times, want 3", n)
	}
	entries, _ := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 1 {
		t.Fatalf("stale entries kept: %v", entries)
	}
}

// Edge case: the only client disconnects mid-transcode, so ffmpeg is killed
// and the temporary file is removed.
func TestDisconnectCancelsUnwatchedTranscode(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = filepath.Join(dir, "gate-never"), 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithCancel(context.Background())
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	readN(t, resp.Body, 4<<10)
	pids := runPIDs(src)
	if len(pids) != 1 || !processAlive(pids[0]) {
		t.Fatalf("ffmpeg pids %v", pids)
	}
	cancel()
	resp.Body.Close()

	eventually(t, "ffmpeg to be killed", func() bool { return !processAlive(pids[0]) })
	waitNoJobs(t, m)
	entries, temps := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 0 || len(temps) != 0 {
		t.Fatalf("after disconnect: entries %v temps %v", entries, temps)
	}
}

// Edge case: when one of two clients disconnects, the shared transcode keeps
// running for the other and is cached.
func TestDisconnectKeepsSharedTranscodeForOthers(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	want := fakeOutput(spec.Bytes)

	ctx1, cancel1 := context.WithCancel(context.Background())
	a := openStream(t, ctx1, streamURL(srv, 1, "medium"))
	readN(t, a.Body, 4<<10)
	ctx2, cancel2 := context.WithTimeout(context.Background(), testTimeout)
	defer cancel2()
	b := openStream(t, ctx2, streamURL(srv, 1, "medium"))
	defer b.Body.Close()
	head := readN(t, b.Body, 4<<10)

	cancel1()
	a.Body.Close()
	time.Sleep(50 * time.Millisecond)
	release(t, gate)
	rest, err := io.ReadAll(b.Body)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(append(head, rest...), want) {
		t.Fatal("remaining client got a truncated body")
	}
	waitNoJobs(t, m)
	if entries, _ := cacheFiles(t, m.cfg.CacheDir); len(entries) != 1 {
		t.Fatalf("entries %v", entries)
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times", n)
	}
}

// Edge case: shutdown with a transcode in flight kills ffmpeg, removes the
// temporary file and ends the client's response.
func TestCloseKillsInFlightTranscodes(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = filepath.Join(dir, "gate-never"), 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp.Body.Close()
	readN(t, resp.Body, 4<<10)
	pids := runPIDs(src)

	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	if processAlive(pids[0]) {
		t.Fatal("ffmpeg still running after Close")
	}
	entries, temps := cacheFiles(t, m.cfg.CacheDir)
	if len(entries) != 0 || len(temps) != 0 {
		t.Fatalf("after Close: entries %v temps %v", entries, temps)
	}
	if _, err := io.ReadAll(resp.Body); err == nil {
		t.Fatal("client saw a clean end of a truncated stream")
	}
}

// Edge case: ffmpeg missing means transcoding is disabled and the original
// stays playable.
func TestMissingFFmpegServesOriginal(t *testing.T) {
	m := newTestManager(t, func(c *Config) { c.FFmpegPath = filepath.Join(t.TempDir(), "no-ffmpeg") })
	if m.Enabled() {
		t.Fatal("manager enabled without ffmpeg")
	}
	lib := &library{}
	src, original := writeSource(t, t.TempDir(), "song.flac", defaultFakeSpec())
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
		t.Fatalf("status %d, original %v", resp.StatusCode, bytes.Equal(body, original))
	}
}

// Edge case: ffmpeg failing before any output falls back to the original,
// and the failure is remembered so the next play does not retry at once.
func TestFFmpegFailureBeforeOutputServesOriginal(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	spec := defaultFakeSpec()
	spec.FailAfter = 0
	src, original := writeSource(t, t.TempDir(), "broken.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	for i := range 2 {
		resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
		if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
			t.Fatalf("play %d: status %d, original %v", i, resp.StatusCode, bytes.Equal(body, original))
		}
		waitNoJobs(t, m)
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times, want 1 (failure should be remembered)", n)
	}
	if entries, temps := cacheFiles(t, m.cfg.CacheDir); len(entries)+len(temps) != 0 {
		t.Fatalf("cache dir: %v %v", entries, temps)
	}
}

// Edge case: ffmpeg failing mid-stream aborts the response (no clean end),
// and leaves no temporary or cache file.
func TestFFmpegFailureMidStreamAborts(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	spec.FailAfter = 16 << 10
	src, _ := writeSource(t, dir, "broken.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp.Body.Close()
	readN(t, resp.Body, 4<<10)
	release(t, gate)
	if _, err := io.ReadAll(resp.Body); err == nil {
		t.Fatal("clean end on a failed transcode")
	}
	waitNoJobs(t, m)
	if entries, temps := cacheFiles(t, m.cfg.CacheDir); len(entries)+len(temps) != 0 {
		t.Fatalf("cache dir: %v %v", entries, temps)
	}
}

// failingTemp simulates a disk that fills up after limit bytes.
type failingTemp struct {
	*os.File
	limit   int
	written int
}

func (f *failingTemp) Write(p []byte) (int, error) {
	if f.written+len(p) > f.limit {
		return 0, &os.PathError{Op: "write", Path: f.Name(), Err: syscall.ENOSPC}
	}
	f.written += len(p)
	return f.File.Write(p)
}

// Edge case: disk full while writing the cache fails cleanly (ffmpeg killed,
// temporary file removed, no cache entry) and does not block later plays.
func TestDiskFullDuringWriteFailsCleanly(t *testing.T) {
	m := newTestManager(t, nil)
	var fail sync.Mutex
	failing := true
	m.createTemp = func(dir, pattern string) (tempFile, error) {
		f, err := os.CreateTemp(dir, pattern)
		if err != nil {
			return nil, err
		}
		fail.Lock()
		defer fail.Unlock()
		if failing {
			return &failingTemp{File: f, limit: 8 << 10}, nil
		}
		return f, nil
	}
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp.Body.Close()
	readN(t, resp.Body, 4<<10)
	release(t, gate)
	if _, err := io.ReadAll(resp.Body); err == nil {
		t.Fatal("clean end of a response whose cache write failed")
	}
	waitNoJobs(t, m)
	pids := runPIDs(src)
	eventually(t, "ffmpeg to exit", func() bool { return !processAlive(pids[0]) })
	if entries, temps := cacheFiles(t, m.cfg.CacheDir); len(entries)+len(temps) != 0 {
		t.Fatalf("cache dir: %v %v", entries, temps)
	}

	fail.Lock()
	failing = false
	fail.Unlock()
	resp2, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp2.StatusCode != http.StatusOK || !bytes.Equal(body, fakeOutput(spec.Bytes)) {
		t.Fatalf("after disk freed: status %d", resp2.StatusCode)
	}
}

// Edge case: low free disk space evicts cache entries before writing, and
// serves the original when even an empty cache would not leave enough room.
func TestLowDiskSpaceEvictsBeforeWriting(t *testing.T) {
	const out = 100 << 10
	spec := defaultFakeSpec()
	spec.Bytes = out
	spec.Probe = `{"streams":[{"codec_name":"flac","channels":2}],"format":{"duration":"2.0"}}`
	m := newTestManager(t, func(c *Config) { c.MinFreeBytes = 64 << 10 })
	var disk sync.Mutex
	diskSize := uint64(600 << 10)
	m.diskFree = func(dir string) (uint64, error) {
		used := dirBytes(t, dir)
		disk.Lock()
		defer disk.Unlock()
		if used > diskSize {
			return 0, nil
		}
		return diskSize - used, nil
	}
	lib := &library{}
	dir := t.TempDir()
	for id := int64(1); id <= 5; id++ {
		src, _ := writeSource(t, dir, fmt.Sprintf("t%d.flac", id), spec)
		lib.add(id, src)
	}
	srv := newTestServer(t, m, lib)
	play := func(id int64) *http.Response {
		resp, _ := mustFetch(t, streamURL(srv, id, "medium"), nil)
		waitNoJobs(t, m)
		return resp
	}
	for id := int64(1); id <= 4; id++ {
		if resp := play(id); resp.Header.Get("X-Transcode-Cache") != "MISS" {
			t.Fatalf("track %d not transcoded", id)
		}
	}
	// 400 KiB cached on a 600 KiB disk: a new ~42 KiB estimate plus the
	// 64 KiB reserve fits without eviction, but shrinking the disk forces it.
	disk.Lock()
	diskSize = 450 << 10
	disk.Unlock()
	if resp := play(5); resp.Header.Get("X-Transcode-Cache") != "MISS" {
		t.Fatal("track 5 not transcoded")
	}
	if st := m.Stats(); st.Entries >= 5 {
		t.Fatalf("nothing evicted under disk pressure: %+v", st)
	}

	disk.Lock()
	diskSize = 32 << 10 // smaller than the reserve: transcoding is impossible
	disk.Unlock()
	src6, original := writeSource(t, dir, "t6.flac", spec)
	lib.add(6, src6)
	resp, body := mustFetch(t, streamURL(srv, 6, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
		t.Fatalf("no space: status %d, original %v", resp.StatusCode, bytes.Equal(body, original))
	}
	if n := runCount(src6); n != 0 {
		t.Fatalf("ffmpeg ran without disk space")
	}
}

// Bytes an in-flight transcode has already written are taken from the free
// space once, not again as part of its reservation.
func TestInFlightBytesAreNotCountedTwiceAgainstFreeSpace(t *testing.T) {
	spec := defaultFakeSpec()
	spec.Bytes = 40 << 10
	spec.Probe = `{"streams":[{"codec_name":"flac","channels":2}],"format":{"duration":"2.0"}}`
	m := newTestManager(t, func(c *Config) { c.MinFreeBytes = 64 << 10 })
	// Each medium transcode of 2 s reserves 2*96000/8*1.1 + 16 KiB = 42784 bytes.
	const reserve = 42784
	const firstWritten = 36 << 10
	// Room for the second reservation, the first one's unwritten rest and the
	// reserve, but not for the first one's whole reservation again.
	free := uint64(reserve + (reserve - firstWritten) + 64<<10 + 4<<10)
	m.diskFree = func(dir string) (uint64, error) {
		used := dirBytes(t, dir)
		total := free + firstWritten
		if used > total {
			return 0, nil
		}
		return total - used, nil
	}
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	first := spec
	first.Gate, first.GateAfter = gate, firstWritten
	src1, _ := writeSource(t, dir, "one.flac", first)
	src2, _ := writeSource(t, dir, "two.flac", spec)
	lib.add(1, src1)
	lib.add(2, src2)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	resp1 := openStream(t, ctx, streamURL(srv, 1, "medium"))
	defer resp1.Body.Close()
	readN(t, resp1.Body, firstWritten)

	resp2, body := mustFetch(t, streamURL(srv, 2, "medium"), nil)
	if resp2.Header.Get("X-Transcode-Cache") != "MISS" || !bytes.Equal(body, fakeOutput(spec.Bytes)) {
		t.Fatalf("second track: cache %q, status %d; want it transcoded", resp2.Header.Get("X-Transcode-Cache"), resp2.StatusCode)
	}
	release(t, gate)
	if _, err := io.ReadAll(resp1.Body); err != nil {
		t.Fatal(err)
	}
	waitNoJobs(t, m)
}

// Edge case: a very long file whose estimated transcode exceeds the whole
// cache cap is served as the original instead of thrashing the cache.
func TestTranscodeLargerThanCacheServesOriginal(t *testing.T) {
	m := newTestManager(t, func(c *Config) { c.MaxCacheBytes = 10 << 20 })
	lib := &library{}
	spec := defaultFakeSpec()
	spec.Probe = `{"streams":[{"codec_name":"aac","channels":2,"bit_rate":"256000"}],"format":{"duration":"7200.0"}}`
	src, original := writeSource(t, t.TempDir(), "book.m4b", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	resp, body := mustFetch(t, streamURL(srv, 1, "medium"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, original) {
		t.Fatalf("status %d, original %v", resp.StatusCode, bytes.Equal(body, original))
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("ffmpeg ran %d times", n)
	}
}

// Edge case: names starting with "-" or holding spaces and unicode reach
// ffmpeg as a single file: argument, never as an option or through a shell.
func TestUnusualFileNamesArePassedSafely(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	dir := t.TempDir()
	name := "-y -i song; rm -rf ünïcödé 曲 $(x).flac"
	src, _ := writeSource(t, dir, name, defaultFakeSpec())
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	resp, body := mustFetch(t, streamURL(srv, 1, "low"), nil)
	if resp.StatusCode != http.StatusOK || !bytes.Equal(body, fakeOutput(64<<10)) {
		t.Fatalf("status %d", resp.StatusCode)
	}
	raw, err := os.ReadFile(src + ".args")
	if err != nil {
		t.Fatal(err)
	}
	var args []string
	if err := json.Unmarshal(raw, &args); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(args, "file:"+src) {
		t.Fatalf("args %q lack file:%s", args, src)
	}
	for _, want := range [][]string{{"-threads", "1"}, {"-c:a", "libopus"}, {"-b:a", "64000"}, {"-f", "ogg"}} {
		i := slices.Index(args, want[0])
		if i < 0 || i+1 >= len(args) || args[i+1] != want[1] {
			t.Fatalf("args %q lack %q", args, want)
		}
	}
}

// HEAD on an uncached transcode answers without starting ffmpeg.
func TestHeadDoesNotStartTranscode(t *testing.T) {
	m := newTestManager(t, nil)
	lib := &library{}
	src, _ := writeSource(t, t.TempDir(), "song.flac", defaultFakeSpec())
	lib.add(1, src)
	srv := newTestServer(t, m, lib)
	resp, err := http.Head(streamURL(srv, 1, "medium"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || resp.Header.Get("Content-Type") != "audio/ogg" {
		t.Fatalf("status %d type %q", resp.StatusCode, resp.Header.Get("Content-Type"))
	}
	if n := runCount(src); n != 0 {
		t.Fatalf("HEAD ran ffmpeg %d times", n)
	}
}

func TestFFmpegArgsDownmixMultichannel(t *testing.T) {
	args := ffmpegArgs("/m/a.flac", sourceInfo{Codec: "flac", Channels: 6}, Medium)
	i := slices.Index(args, "-ac")
	if i < 0 || args[i+1] != "2" {
		t.Fatalf("6-channel source not downmixed: %q", args)
	}
	args = ffmpegArgs("/m/a.flac", sourceInfo{Codec: "flac", Channels: 2}, Medium)
	if slices.Contains(args, "-ac") {
		t.Fatalf("stereo source got -ac: %q", args)
	}
	if args[len(args)-1] != "pipe:1" || !slices.Contains(args, "file:/m/a.flac") {
		t.Fatalf("args %q", args)
	}
	if !strings.Contains(strings.Join(args, " "), "-threads 1") {
		t.Fatalf("args %q lack -threads 1", args)
	}
}

func TestEstimateSizeForLongFiles(t *testing.T) {
	// A 2-hour audiobook at 96 kbps is about 86 MB; the estimate adds headroom.
	got := estimateSize(sourceInfo{Duration: 7200, Size: 400 << 20}, Medium)
	if got < 86_000_000 || got > 100_000_000 {
		t.Fatalf("estimate %d", got)
	}
	// Unknown duration falls back to the source size as an upper bound.
	if got := estimateSize(sourceInfo{Size: 5 << 20}, Medium); got != 5<<20 {
		t.Fatalf("estimate without duration %d", got)
	}
}

func TestServeIgnoresOriginalPresetAndNilManager(t *testing.T) {
	var m *Manager
	if served, _ := m.Serve(nil, nil, 1, "/x", Medium); served {
		t.Fatal("nil manager served")
	}
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	real := newTestManager(t, nil)
	req, _ := http.NewRequest(http.MethodGet, "/", nil)
	if served, _ := real.Serve(nil, req, 1, "/does/not/matter", Original); served {
		t.Fatal("original preset handled by the transcoder")
	}
	if served, _ := real.Serve(nil, req, 1, filepath.Join(t.TempDir(), "missing.flac"), Medium); served {
		t.Fatal("missing source handled by the transcoder")
	}
}

// A job that finishes after a superseded job for the same key already stored
// its result replaces the file without deleting it or double counting it.
func TestCompleteReplacesSameKeyEntry(t *testing.T) {
	m := newTestManager(t, nil)
	k := key{track: 9, size: 100, mtime: 5, preset: "medium"}
	stale := key{track: 9, size: 99, mtime: 4, preset: "medium"}
	store := func(k key, data string) {
		tmp, err := os.CreateTemp(m.cfg.CacheDir, tmpPrefix+"*"+tmpSuffix)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := tmp.WriteString(data); err != nil {
			t.Fatal(err)
		}
		tmp.Close()
		j := &job{key: k, final: filepath.Join(m.cfg.CacheDir, k.name()), tmpPath: tmp.Name(), changed: make(chan struct{})}
		m.complete(j, int64(len(data)), 0)
	}
	store(stale, "old source")
	store(k, "first")
	store(k, "second!")
	st := m.Stats()
	if st.Entries != 1 || st.Bytes != int64(len("second!")) {
		t.Fatalf("stats %+v", st)
	}
	got, err := os.ReadFile(filepath.Join(m.cfg.CacheDir, k.name()))
	if err != nil || string(got) != "second!" {
		t.Fatalf("cache file %q, %v", got, err)
	}
	if _, err := os.Stat(filepath.Join(m.cfg.CacheDir, stale.name())); !os.IsNotExist(err) {
		t.Fatalf("stale entry still on disk: %v", err)
	}
}

// Edge case: a player that disconnects and reconnects (to seek) within the
// linger period rejoins the running transcode instead of restarting it.
func TestLingerLetsReconnectRejoin(t *testing.T) {
	m := newTestManager(t, func(c *Config) { c.Linger = 2 * time.Second })
	lib := &library{}
	dir := t.TempDir()
	gate := filepath.Join(dir, "gate")
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = gate, 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx1, cancel1 := context.WithCancel(context.Background())
	a := openStream(t, ctx1, streamURL(srv, 1, "medium"))
	readN(t, a.Body, 4<<10)
	cancel1()
	a.Body.Close()

	ctx2, cancel2 := context.WithTimeout(context.Background(), testTimeout)
	defer cancel2()
	b := openStream(t, ctx2, streamURL(srv, 1, "medium"))
	defer b.Body.Close()
	head := readN(t, b.Body, 4<<10)
	release(t, gate)
	rest, err := io.ReadAll(b.Body)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(append(head, rest...), fakeOutput(spec.Bytes)) {
		t.Fatal("rejoined stream mismatch")
	}
	if n := runCount(src); n != 1 {
		t.Fatalf("ffmpeg ran %d times, want 1", n)
	}
}

// Edge case: with nobody reconnecting, the transcode is cancelled once the
// linger period expires.
func TestLingerExpiryCancelsTranscode(t *testing.T) {
	m := newTestManager(t, func(c *Config) { c.Linger = 100 * time.Millisecond })
	lib := &library{}
	dir := t.TempDir()
	spec := defaultFakeSpec()
	spec.Gate, spec.GateAfter = filepath.Join(dir, "gate-never"), 4<<10
	src, _ := writeSource(t, dir, "song.flac", spec)
	lib.add(1, src)
	srv := newTestServer(t, m, lib)

	ctx, cancel := context.WithCancel(context.Background())
	resp := openStream(t, ctx, streamURL(srv, 1, "medium"))
	readN(t, resp.Body, 4<<10)
	pid := runPIDs(src)[0]
	cancel()
	resp.Body.Close()
	eventually(t, "ffmpeg to be killed after the linger period", func() bool { return !processAlive(pid) })
	waitNoJobs(t, m)
	if entries, temps := cacheFiles(t, m.cfg.CacheDir); len(entries)+len(temps) != 0 {
		t.Fatalf("cache dir: %v %v", entries, temps)
	}
}
