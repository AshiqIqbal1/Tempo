package config

import (
	"log/slog"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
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
		{"trusted proxy not an address", map[string]string{"MUSIC_DIR": music, "TEMPO_TRUSTED_PROXIES": "127.0.0.1,not-an-ip"}, []string{"TEMPO_TRUSTED_PROXIES", `"not-an-ip"`}},
		{"trusted proxy bad prefix", map[string]string{"MUSIC_DIR": music, "TEMPO_TRUSTED_PROXIES": "10.0.0.0/33"}, []string{"TEMPO_TRUSTED_PROXIES", `"10.0.0.0/33"`}},
		{"trusted proxy empty entry", map[string]string{"MUSIC_DIR": music, "TEMPO_TRUSTED_PROXIES": "127.0.0.1,"}, []string{"TEMPO_TRUSTED_PROXIES"}},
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

func TestAdminBootstrapSettings(t *testing.T) {
	music := t.TempDir()
	pw := filepath.Join(t.TempDir(), "admin-password")
	if err := os.WriteFile(pw, []byte("a-long-enough-password\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	cfg, err := Load(env(map[string]string{"MUSIC_DIR": music}))
	if err != nil || cfg.AdminUser != "" || cfg.AdminPasswordFile != "" {
		t.Fatalf("defaults: %+v, %v; the admin settings are optional", cfg, err)
	}

	cfg, err = Load(env(map[string]string{"MUSIC_DIR": music, "TEMPO_ADMIN_USER": " owner ", "TEMPO_ADMIN_PASSWORD_FILE": pw}))
	if err != nil || cfg.AdminUser != "owner" || cfg.AdminPasswordFile != pw {
		t.Fatalf("both set: %+v, %v", cfg, err)
	}
}

func TestTrustedProxiesAcceptAddressesAndRanges(t *testing.T) {
	cfg, err := Load(env(map[string]string{"MUSIC_DIR": t.TempDir(), "TEMPO_TRUSTED_PROXIES": " 127.0.0.1, 172.18.5.9/16 ,::1"}))
	want := []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32"), netip.MustParsePrefix("172.18.0.0/16"), netip.MustParsePrefix("::1/128")}
	if err != nil || !slices.Equal(cfg.TrustedProxies, want) {
		t.Fatalf("TrustedProxies = %v, %v; want %v", cfg.TrustedProxies, err, want)
	}

	cfg, err = Load(env(map[string]string{"MUSIC_DIR": t.TempDir()}))
	if err != nil || len(cfg.TrustedProxies) != 0 {
		t.Fatalf("unset TEMPO_TRUSTED_PROXIES: %v, %v; want no proxies trusted", cfg.TrustedProxies, err)
	}
}

// An IPv4-mapped entry names the IPv4 proxy a request arrives from, so it must
// match the unmapped peer address.
func TestTrustedProxyIPv4MappedEntryIsIPv4(t *testing.T) {
	cfg, err := Load(env(map[string]string{"MUSIC_DIR": t.TempDir(), "TEMPO_TRUSTED_PROXIES": "::ffff:127.0.0.1"}))
	want := []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32")}
	if err != nil || !slices.Equal(cfg.TrustedProxies, want) {
		t.Fatalf("TrustedProxies = %v, %v; want %v", cfg.TrustedProxies, err, want)
	}
}

// The password file is only read when the server has no admin, so a start
// after the secret was removed must not fail on it.
func TestAdminPasswordFileNeedNotExist(t *testing.T) {
	cfg, err := Load(env(map[string]string{
		"MUSIC_DIR": t.TempDir(), "TEMPO_ADMIN_USER": "owner",
		"TEMPO_ADMIN_PASSWORD_FILE": filepath.Join(t.TempDir(), "removed-after-first-start"),
	}))
	if err != nil || cfg.AdminUser != "owner" {
		t.Fatalf("Load = %+v, %v", cfg, err)
	}
}

func TestAdminBootstrapSettingsAreValidated(t *testing.T) {
	music := t.TempDir()
	dir := t.TempDir()
	pw := filepath.Join(dir, "admin-password")
	if err := os.WriteFile(pw, []byte("a-long-enough-password"), 0o600); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name string
		env  map[string]string
		want []string
	}{
		{"user without file", map[string]string{"TEMPO_ADMIN_USER": "owner"}, []string{"TEMPO_ADMIN_USER", "TEMPO_ADMIN_PASSWORD_FILE", "both"}},
		{"file without user", map[string]string{"TEMPO_ADMIN_PASSWORD_FILE": pw}, []string{"TEMPO_ADMIN_PASSWORD_FILE", "TEMPO_ADMIN_USER", "both"}},
		{"bad username", map[string]string{"TEMPO_ADMIN_USER": "bad name!", "TEMPO_ADMIN_PASSWORD_FILE": pw}, []string{"TEMPO_ADMIN_USER"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			c.env["MUSIC_DIR"] = music
			_, err := Load(env(c.env))
			if err == nil {
				t.Fatal("Load succeeded, want an error")
			}
			for _, w := range c.want {
				if !strings.Contains(err.Error(), w) {
					t.Errorf("error %q does not mention %q", err, w)
				}
			}
			if strings.Contains(err.Error(), "a-long-enough-password") {
				t.Errorf("error %q reveals the password", err)
			}
		})
	}
}
