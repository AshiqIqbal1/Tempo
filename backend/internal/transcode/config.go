package transcode

import (
	"fmt"
	"math"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// Config controls the transcoder. ConfigFromEnv fills it from the environment.
type Config struct {
	// CacheDir holds finished transcodes and in-progress temporary files.
	CacheDir string
	// MaxCacheBytes caps the total size of finished transcodes.
	MaxCacheBytes int64
	// MaxConcurrent caps how many ffmpeg processes run at once.
	MaxConcurrent int
	// QueueTimeout is how long a request waits for a free slot before it
	// gets 503 with Retry-After.
	QueueTimeout time.Duration
	// Linger keeps a transcode running this long after its last listener
	// disconnects, so a player that reconnects to seek can rejoin it.
	Linger time.Duration
	// MinFreeBytes is free disk space the cache always leaves on its volume,
	// which by default it shares with the database.
	MinFreeBytes int64
	// FFmpegPath and FFprobePath name the binaries (looked up in PATH).
	FFmpegPath  string
	FFprobePath string
}

// Environment variables read by ConfigFromEnv.
const (
	EnvCacheDir    = "TEMPO_TRANSCODE_CACHE_DIR"
	EnvCacheMax    = "TEMPO_TRANSCODE_CACHE_MAX"
	EnvConcurrency = "TEMPO_TRANSCODE_CONCURRENCY"
)

// DefaultConfig returns the defaults for a server whose data lives in dataDir.
// Concurrency defaults to half the CPUs Go may use (GOMAXPROCS, which follows
// container CPU limits), at least one; each ffmpeg runs single-threaded.
func DefaultConfig(dataDir string) Config {
	return Config{
		CacheDir:      filepath.Join(dataDir, "transcode-cache"),
		MaxCacheBytes: 2 << 30,
		MaxConcurrent: max(1, runtime.GOMAXPROCS(0)/2),
		QueueTimeout:  5 * time.Second,
		Linger:        5 * time.Second,
		MinFreeBytes:  256 << 20,
		FFmpegPath:    "ffmpeg",
		FFprobePath:   "ffprobe",
	}
}

// ConfigFromEnv applies TEMPO_TRANSCODE_CACHE_DIR, TEMPO_TRANSCODE_CACHE_MAX
// (bytes, or a number with a K, M, G or T suffix, powers of 1024) and
// TEMPO_TRANSCODE_CONCURRENCY to DefaultConfig(dataDir).
func ConfigFromEnv(dataDir string, getenv func(string) string) (Config, error) {
	cfg := DefaultConfig(dataDir)
	if v := strings.TrimSpace(getenv(EnvCacheDir)); v != "" {
		cfg.CacheDir = v
	}
	if v := getenv(EnvCacheMax); v != "" {
		n, err := parseSize(v)
		if err != nil {
			return cfg, fmt.Errorf("%s: %w", EnvCacheMax, err)
		}
		cfg.MaxCacheBytes = n
	}
	if v := strings.TrimSpace(getenv(EnvConcurrency)); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 {
			return cfg, fmt.Errorf("%s: %q is not a positive integer", EnvConcurrency, v)
		}
		cfg.MaxConcurrent = n
	}
	return cfg, nil
}

// parseSize parses an integer number of bytes with an optional K, M, G or T
// suffix (powers of 1024), such as "2147483648", "2G" or "750M".
func parseSize(s string) (int64, error) {
	num, shift := s, 0
	if n := len(s); n > 0 {
		if i := strings.IndexByte("KMGT", s[n-1]); i >= 0 {
			num, shift = s[:n-1], 10*(i+1)
		}
	}
	v, err := strconv.ParseUint(num, 10, 63)
	if err != nil || v < 1 || v > math.MaxInt64>>(shift+1) {
		return 0, fmt.Errorf("size %q: want a positive whole number of bytes, optionally with a K, M, G or T suffix", s)
	}
	return int64(v) << shift, nil
}
