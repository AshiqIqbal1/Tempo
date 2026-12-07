package transcode

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

// sourceInfo describes the first audio stream of a source file.
type sourceInfo struct {
	Codec    string  // ffmpeg codec name; empty when there is no audio stream
	Bitrate  int64   // bits per second, 0 when unknown
	Duration float64 // seconds, 0 when unknown
	Channels int
	Size     int64 // file size in bytes
}

// probeTimeout bounds each probe; a variable so tests can shorten it.
var probeTimeout = 15 * time.Second

// sampleSeconds bounds how much audio is read to measure a bitrate.
const sampleSeconds = 120

// probe runs ffprobe on the source. Results are cached per path, size and
// modification time, so repeat plays skip the subprocess. A failure is
// remembered for failedTTL, unless it was a timeout or cancellation. A
// lossy stream that declares no bitrate (Opus and often Vorbis in Ogg) is
// measured from the audio packets of its first sampleSeconds, because the
// file size also counts cover art and tags.
func (m *Manager) probe(ctx context.Context, path string, st os.FileInfo) (sourceInfo, error) {
	pk := probeKey{path: path, size: st.Size(), mtime: st.ModTime().UnixNano()}
	if r, ok := m.probes.get(pk); ok {
		return r.info, r.err
	}
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	info, err := m.runProbe(ctx, path)
	if err == nil || ctx.Err() == nil {
		info.Size = st.Size()
		m.probes.put(pk, probeResult{info: info, err: err, at: time.Now()})
	}
	return info, err
}

func (m *Manager) runProbe(ctx context.Context, path string) (sourceInfo, error) {
	cmd := exec.CommandContext(ctx, m.cfg.FFprobePath,
		"-v", "error", "-select_streams", "a:0",
		"-show_entries", "stream=codec_name,bit_rate,channels:format=duration",
		"-of", "json", "file:"+path)
	cmd.WaitDelay = time.Second
	out, err := cmd.Output()
	if err != nil {
		return sourceInfo{}, fmt.Errorf("ffprobe: %w%s", err, stderrOf(err))
	}
	info, err := parseProbe(out)
	if err != nil {
		return sourceInfo{}, err
	}
	if info.Bitrate <= 0 && info.Codec != "" && !isLossless(info.Codec) {
		info.Bitrate, err = m.audioBitrate(ctx, path)
		if err != nil {
			return sourceInfo{}, err
		}
	}
	return info, nil
}

// audioBitrate measures the first audio stream from the sizes and durations
// of its packets in the first sampleSeconds. It returns 0 when the packets
// carry no durations.
func (m *Manager) audioBitrate(ctx context.Context, path string) (int64, error) {
	cmd := exec.CommandContext(ctx, m.cfg.FFprobePath,
		"-v", "error", "-select_streams", "a:0",
		"-read_intervals", "%+"+strconv.Itoa(sampleSeconds),
		"-show_entries", "packet=size,duration_time", "-of", "default=nw=1", "file:"+path)
	cmd.WaitDelay = time.Second
	var stderr tailBuffer
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return 0, err
	}
	if err := cmd.Start(); err != nil {
		return 0, fmt.Errorf("ffprobe packets: %w", err)
	}
	var bytes int64
	var seconds float64
	sc := bufio.NewScanner(stdout)
	for sc.Scan() {
		k, v, _ := strings.Cut(sc.Text(), "=")
		switch k {
		case "size":
			n, _ := strconv.ParseInt(v, 10, 64)
			bytes += n
		case "duration_time":
			d, _ := strconv.ParseFloat(v, 64)
			seconds += d
		}
	}
	_, _ = io.Copy(io.Discard, stdout)
	if err := cmd.Wait(); err != nil {
		return 0, fmt.Errorf("ffprobe packets: %w: %s", err, stderr.String())
	}
	if seconds <= 0 {
		return 0, nil
	}
	return int64(float64(bytes) * 8 / seconds), nil
}

func parseProbe(out []byte) (sourceInfo, error) {
	var raw struct {
		Streams []struct {
			CodecName string `json:"codec_name"`
			BitRate   string `json:"bit_rate"`
			Channels  int    `json:"channels"`
		} `json:"streams"`
		Format struct {
			Duration string `json:"duration"`
		} `json:"format"`
	}
	if err := json.Unmarshal(out, &raw); err != nil {
		return sourceInfo{}, fmt.Errorf("parsing ffprobe output: %w", err)
	}
	var info sourceInfo
	info.Duration, _ = strconv.ParseFloat(raw.Format.Duration, 64)
	if len(raw.Streams) == 0 {
		return info, nil
	}
	s := raw.Streams[0]
	info.Codec, info.Channels = s.CodecName, s.Channels
	info.Bitrate, _ = strconv.ParseInt(s.BitRate, 10, 64)
	return info, nil
}

func stderrOf(err error) string {
	if ee, ok := err.(*exec.ExitError); ok && len(ee.Stderr) > 0 {
		return ": " + string(tail(ee.Stderr, 300))
	}
	return ""
}

type probeKey struct {
	path  string
	size  int64
	mtime int64
}

type probeResult struct {
	info sourceInfo
	err  error
	at   time.Time
}

// probeCache is a small bounded map; it is reset when full, which keeps the
// memory use flat on large libraries at the cost of an occasional re-probe.
type probeCache struct {
	mu sync.Mutex
	m  map[probeKey]probeResult
}

const maxProbes = 4096

func (c *probeCache) get(k probeKey) (probeResult, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	r, ok := c.m[k]
	if ok && r.err != nil && time.Since(r.at) > failedTTL {
		delete(c.m, k)
		return probeResult{}, false
	}
	return r, ok
}

func (c *probeCache) put(k probeKey, r probeResult) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.m == nil || len(c.m) >= maxProbes {
		c.m = make(map[probeKey]probeResult)
	}
	c.m[k] = r
}

// tail returns the last n bytes of b.
func tail(b []byte, n int) []byte {
	if len(b) > n {
		return b[len(b)-n:]
	}
	return b
}
