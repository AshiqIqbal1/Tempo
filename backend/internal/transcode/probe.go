package transcode

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strconv"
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

const probeTimeout = 15 * time.Second

// probe runs ffprobe on the source. Results are cached per path, size and
// modification time, so repeat plays skip the subprocess.
func (m *Manager) probe(ctx context.Context, path string, st os.FileInfo) (sourceInfo, error) {
	pk := probeKey{path: path, size: st.Size(), mtime: st.ModTime().UnixNano()}
	if info, ok := m.probes.get(pk); ok {
		return info, nil
	}
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, m.cfg.FFprobePath,
		"-v", "error", "-select_streams", "a:0",
		"-show_entries", "stream=codec_name,bit_rate,channels:format=duration,bit_rate",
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
	info.Size = st.Size()
	m.probes.put(pk, info)
	return info, nil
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
			BitRate  string `json:"bit_rate"`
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
	if info.Bitrate <= 0 {
		info.Bitrate, _ = strconv.ParseInt(raw.Format.BitRate, 10, 64)
	}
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

// probeCache is a small bounded map; it is reset when full, which keeps the
// memory use flat on large libraries at the cost of an occasional re-probe.
type probeCache struct {
	mu sync.Mutex
	m  map[probeKey]sourceInfo
}

const maxProbes = 4096

func (c *probeCache) get(k probeKey) (sourceInfo, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	info, ok := c.m[k]
	return info, ok
}

func (c *probeCache) put(k probeKey, info sourceInfo) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.m == nil || len(c.m) >= maxProbes {
		c.m = make(map[probeKey]sourceInfo)
	}
	c.m[k] = info
}

// tail returns the last n bytes of b.
func tail(b []byte, n int) []byte {
	if len(b) > n {
		return b[len(b)-n:]
	}
	return b
}
