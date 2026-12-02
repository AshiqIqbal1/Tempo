package config

import (
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func env(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

func TestDefaults(t *testing.T) {
	music := t.TempDir()
	cfg, err := Load(env(map[string]string{"MUSIC_DIR": music}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MusicDir != music || cfg.DBPath != "./tempo.db" || cfg.Port != 8081 ||
		cfg.LogLevel != slog.LevelInfo || cfg.LogFormat != "text" {
		t.Fatalf("defaults = %+v", cfg)
	}
	if cfg.Addr() != ":8081" {
		t.Fatalf("Addr = %q", cfg.Addr())
	}
}

// MUSIC_DIR and DB_PATH keep working exactly as before.
func TestExistingVariablesAndOverrides(t *testing.T) {
	music := t.TempDir()
	data := t.TempDir()
	cfg, err := Load(env(map[string]string{
		"MUSIC_DIR":        music + "/",
		"DB_PATH":          filepath.Join(data, "tempo.db"),
		"TEMPO_PORT":       " 9090 ",
		"TEMPO_LOG_LEVEL":  "DEBUG",
		"TEMPO_LOG_FORMAT": "json",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MusicDir != music+"/" {
		t.Errorf("MusicDir = %q; the value must be passed through unchanged because stored track paths start with it", cfg.MusicDir)
	}
	if cfg.DBPath != filepath.Join(data, "tempo.db") || cfg.Port != 9090 || cfg.Addr() != ":9090" ||
		cfg.LogLevel != slog.LevelDebug || cfg.LogFormat != "json" {
		t.Fatalf("cfg = %+v", cfg)
	}
}

func TestValidationErrors(t *testing.T) {
	music := t.TempDir()
	file := filepath.Join(t.TempDir(), "file.txt")
	if err := os.WriteFile(file, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name string
		env  map[string]string
		want []string
	}{
		{"music dir unset", map[string]string{}, []string{"MUSIC_DIR is not set"}},
		{"music dir blank", map[string]string{"MUSIC_DIR": "  "}, []string{"MUSIC_DIR is not set"}},
		{"music dir missing", map[string]string{"MUSIC_DIR": "/definitely/not/here"}, []string{"MUSIC_DIR", "/definitely/not/here", "does not exist"}},
		{"music dir is a file", map[string]string{"MUSIC_DIR": file}, []string{"MUSIC_DIR", "not a directory"}},
		{"port text", map[string]string{"MUSIC_DIR": music, "TEMPO_PORT": "http"}, []string{"TEMPO_PORT", `"http"`, "1 and 65535"}},
		{"port zero", map[string]string{"MUSIC_DIR": music, "TEMPO_PORT": "0"}, []string{"TEMPO_PORT"}},
		{"port too big", map[string]string{"MUSIC_DIR": music, "TEMPO_PORT": "70000"}, []string{"TEMPO_PORT"}},
		{"db dir missing", map[string]string{"MUSIC_DIR": music, "DB_PATH": "/no/such/dir/tempo.db"}, []string{"DB_PATH", "/no/such/dir", "does not exist"}},
		{"db path is a dir", map[string]string{"MUSIC_DIR": music, "DB_PATH": music}, []string{"DB_PATH", "is a directory"}},
		{"log level", map[string]string{"MUSIC_DIR": music, "TEMPO_LOG_LEVEL": "loud"}, []string{"TEMPO_LOG_LEVEL", "debug, info, warn, error"}},
		{"log format", map[string]string{"MUSIC_DIR": music, "TEMPO_LOG_FORMAT": "xml"}, []string{"TEMPO_LOG_FORMAT", "text or json"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := Load(env(c.env))
			if err == nil {
				t.Fatal("Load succeeded, want an error")
			}
			for _, w := range c.want {
				if !strings.Contains(err.Error(), w) {
					t.Errorf("error %q does not mention %q", err, w)
				}
			}
		})
	}
}

// Every problem is reported at once so the operator can fix them in one go.
func TestAllErrorsReportedTogether(t *testing.T) {
	_, err := Load(env(map[string]string{"TEMPO_PORT": "x", "TEMPO_LOG_LEVEL": "y"}))
	if err == nil {
		t.Fatal("want error")
	}
	for _, w := range []string{"MUSIC_DIR", "TEMPO_PORT", "TEMPO_LOG_LEVEL"} {
		if !strings.Contains(err.Error(), w) {
			t.Errorf("error %q does not mention %s", err, w)
		}
	}
}

func TestUnreadableMusicDir(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root can read anything")
	}
	dir := filepath.Join(t.TempDir(), "locked")
	if err := os.Mkdir(dir, 0o000); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o755) })
	_, err := Load(env(map[string]string{"MUSIC_DIR": dir}))
	if err == nil || !strings.Contains(err.Error(), "cannot be read") {
		t.Fatalf("err = %v, want a readability error", err)
	}
}
