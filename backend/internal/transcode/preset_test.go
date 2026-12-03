package transcode

import (
	"errors"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func TestParseQuality(t *testing.T) {
	for in, want := range map[string]Preset{
		"":         Original,
		"original": Original,
		"high":     High,
		"medium":   Medium,
		"low":      Low,
	} {
		got, err := ParseQuality(in)
		if err != nil || got != want {
			t.Errorf("ParseQuality(%q) = %v, %v; want %v", in, got, err, want)
		}
	}
	for _, in := range []string{"ultra", "128k", "96", " medium", "lossless", "Medium", "HIGH"} {
		if _, err := ParseQuality(in); !errors.Is(err, ErrUnknownQuality) {
			t.Errorf("ParseQuality(%q) error = %v, want ErrUnknownQuality", in, err)
		}
	}
	if High.Bitrate != 128_000 || Medium.Bitrate != 96_000 || Low.Bitrate != 64_000 || Original.Bitrate != 0 {
		t.Fatal("preset bitrates changed")
	}
}

func TestShouldTranscode(t *testing.T) {
	cases := []struct {
		name string
		info sourceInfo
		p    Preset
		want bool
	}{
		{"flac to high", sourceInfo{Codec: "flac"}, High, true},
		{"alac to low", sourceInfo{Codec: "alac"}, Low, true},
		{"wav to medium", sourceInfo{Codec: "pcm_s16le"}, Medium, true},
		{"wavpack", sourceInfo{Codec: "wavpack"}, Medium, true},
		{"mp3 128k to high", sourceInfo{Codec: "mp3", Bitrate: 128_000}, High, false},
		{"mp3 128k to medium", sourceInfo{Codec: "mp3", Bitrate: 128_000}, Medium, true},
		{"mp3 320k to high", sourceInfo{Codec: "mp3", Bitrate: 320_000}, High, true},
		{"vbr mp3 just above 128k to high", sourceInfo{Codec: "mp3", Bitrate: 131_000}, High, false},
		{"aac 64k to low", sourceInfo{Codec: "aac", Bitrate: 64_000}, Low, false},
		{"opus 96k to medium", sourceInfo{Codec: "opus", Bitrate: 96_000}, Medium, false},
		{"opus 160k to medium", sourceInfo{Codec: "opus", Bitrate: 160_000}, Medium, true},
		{"lossy with unknown bitrate and duration", sourceInfo{Codec: "aac"}, Medium, true},
		{"no audio stream", sourceInfo{}, Medium, false},
	}
	for _, c := range cases {
		if got := shouldTranscode(c.info, c.p); got != c.want {
			t.Errorf("%s: shouldTranscode = %v, want %v", c.name, got, c.want)
		}
	}
}

func TestParseProbe(t *testing.T) {
	info, err := parseProbe([]byte(`{"programs":[],"streams":[{"codec_name":"mp3","channels":2,"bit_rate":"128000"}],"format":{"duration":"241.5","bit_rate":"130000"}}`))
	if err != nil {
		t.Fatal(err)
	}
	if info.Codec != "mp3" || info.Bitrate != 128_000 || info.Duration != 241.5 || info.Channels != 2 {
		t.Fatalf("info %+v", info)
	}
	// Stream bit rate missing: the container's, which counts cover art and
	// tags, is not used.
	info, err = parseProbe([]byte(`{"streams":[{"codec_name":"opus","channels":2}],"format":{"duration":"10","bit_rate":"112000"}}`))
	if err != nil || info.Bitrate != 0 || info.Duration != 10 {
		t.Fatalf("info %+v err %v", info, err)
	}
	info, err = parseProbe([]byte(`{"streams":[],"format":{"duration":"10"}}`))
	if err != nil || info.Codec != "" {
		t.Fatalf("no audio: %+v %v", info, err)
	}
	if _, err := parseProbe([]byte("not json")); err == nil {
		t.Fatal("garbage parsed")
	}
}

func TestConfigFromEnvDefaults(t *testing.T) {
	cfg, err := ConfigFromEnv("/data", func(string) string { return "" })
	if err != nil {
		t.Fatal(err)
	}
	if cfg.CacheDir != filepath.Join("/data", "transcode-cache") {
		t.Errorf("cache dir %q", cfg.CacheDir)
	}
	if cfg.MaxCacheBytes != 2<<30 {
		t.Errorf("cache max %d", cfg.MaxCacheBytes)
	}
	if want := max(1, runtime.GOMAXPROCS(0)/2); cfg.MaxConcurrent != want {
		t.Errorf("concurrency %d, want %d", cfg.MaxConcurrent, want)
	}
	if cfg.QueueTimeout <= 0 || cfg.QueueTimeout > 30*time.Second {
		t.Errorf("queue timeout %v", cfg.QueueTimeout)
	}
	if cfg.FFmpegPath != "ffmpeg" || cfg.FFprobePath != "ffprobe" {
		t.Errorf("binaries %q %q", cfg.FFmpegPath, cfg.FFprobePath)
	}
}

func TestConfigFromEnvOverrides(t *testing.T) {
	env := map[string]string{
		"TEMPO_TRANSCODE_CACHE_DIR":   "/cache/tempo",
		"TEMPO_TRANSCODE_CACHE_MAX":   "512M",
		"TEMPO_TRANSCODE_CONCURRENCY": "3",
	}
	cfg, err := ConfigFromEnv("/data", func(k string) string { return env[k] })
	if err != nil {
		t.Fatal(err)
	}
	if cfg.CacheDir != "/cache/tempo" || cfg.MaxCacheBytes != 512<<20 || cfg.MaxConcurrent != 3 {
		t.Fatalf("cfg %+v", cfg)
	}
	for _, bad := range []map[string]string{
		{"TEMPO_TRANSCODE_CACHE_MAX": "lots"},
		{"TEMPO_TRANSCODE_CACHE_MAX": "0"},
		{"TEMPO_TRANSCODE_CACHE_MAX": "-1G"},
		{"TEMPO_TRANSCODE_CONCURRENCY": "0"},
		{"TEMPO_TRANSCODE_CONCURRENCY": "two"},
	} {
		if _, err := ConfigFromEnv("/data", func(k string) string { return bad[k] }); err == nil {
			t.Errorf("env %v accepted", bad)
		}
	}
}

func TestParseSize(t *testing.T) {
	for in, want := range map[string]int64{
		"1048576": 1 << 20,
		"2G":      2 << 30,
		"750M":    750 << 20,
		"64K":     64 << 10,
		"1T":      1 << 40,
	} {
		got, err := parseSize(in)
		if err != nil || got != want {
			t.Errorf("parseSize(%q) = %d, %v; want %d", in, got, err, want)
		}
	}
	for _, in := range []string{"", "G", "1X", "-5", "+5", "0", "1e400", "2GB", "2gib", "1.5G", "64KiB", "2g", " 10M", "10M ", "9999999T"} {
		if _, err := parseSize(in); err == nil {
			t.Errorf("parseSize(%q) accepted", in)
		}
	}
}
