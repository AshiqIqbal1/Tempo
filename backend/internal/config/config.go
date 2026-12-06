// Package config loads the server's settings from environment variables and
// validates them at startup.
package config

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
)

// Config holds validated server settings.
type Config struct {
	// MusicDir is MUSIC_DIR exactly as set. It is not cleaned or resolved,
	// because stored track paths start with this value.
	MusicDir string
	// DBPath is DB_PATH, default ./tempo.db.
	DBPath string
	// Port is TEMPO_PORT, default 8081.
	Port int
	// LogLevel is TEMPO_LOG_LEVEL: debug, info (default), warn or error.
	LogLevel slog.Level
	// LogFormat is TEMPO_LOG_FORMAT: text (default) or json.
	LogFormat string
	// AdminUser and AdminPasswordFile are TEMPO_ADMIN_USER and
	// TEMPO_ADMIN_PASSWORD_FILE: an optional way to create the first admin
	// without the setup code. Both are set or neither is. The file is read
	// only when no admin exists yet, so it may be removed afterwards.
	AdminUser         string
	AdminPasswordFile string
	// TrustedProxies is TEMPO_TRUSTED_PROXIES: the reverse proxies whose
	// X-Forwarded-For header is believed when counting sign-in attempts per
	// client. Empty trusts no one.
	TrustedProxies []netip.Prefix
	// ScanInterval is TEMPO_SCAN_INTERVAL: how often the library is scanned on a
	// schedule, default 6h. Zero turns the schedule off.
	ScanInterval time.Duration
	// Assistant holds the TEMPO_ASSISTANT_* settings: provider, model, key and
	// spending limits for the chat assistant. It is off unless a provider is set.
	Assistant Assistant
	// MFAKey is TEMPO_MFA_KEY or the file named by TEMPO_MFA_KEY_FILE: the key
	// that seals the authenticator secrets of two-step verification, as 64 hex
	// characters or as base64 for 32 bytes. It is empty when neither is set, and
	// then the server uses a key file of its own in the data folder (see package
	// mfa). It is checked here, so a bad key stops the server at startup.
	MFAKey Secret
	// MFARequireAdmin is TEMPO_MFA_REQUIRE_ADMIN: administrators must use
	// two-step verification. An admin who has not set it up can set it up and do
	// nothing else until they have. It is read once at startup, so it holds for
	// the life of the process, and it is off unless set. A value that is not a
	// yes or a no stops the server: a typo must not leave the policy off unseen.
	MFARequireAdmin bool
}

// Addr is the listen address for the configured port on all interfaces.
func (c Config) Addr() string { return ":" + strconv.Itoa(c.Port) }

// Load reads settings through getenv (os.Getenv in production) and reports
// every invalid setting at once.
func Load(getenv func(string) string) (Config, error) {
	cfg := Config{DBPath: "./tempo.db", Port: 8081, LogLevel: slog.LevelInfo, LogFormat: "text", ScanInterval: DefaultScanInterval}
	var errs []error

	cfg.MusicDir = getenv("MUSIC_DIR")
	if strings.TrimSpace(cfg.MusicDir) == "" {
		errs = append(errs, errors.New("MUSIC_DIR is not set: set it to the folder that holds your music, for example MUSIC_DIR=/music"))
	} else if err := checkMusicDir(cfg.MusicDir); err != nil {
		errs = append(errs, err)
	}

	if v := getenv("DB_PATH"); v != "" {
		cfg.DBPath = v
	}
	if err := checkDBPath(cfg.DBPath); err != nil {
		errs = append(errs, err)
	}

	if v := strings.TrimSpace(getenv("TEMPO_PORT")); v != "" {
		port, err := strconv.Atoi(v)
		if err != nil || port < 1 || port > 65535 {
			errs = append(errs, fmt.Errorf("TEMPO_PORT %q is not a valid port: use a number between 1 and 65535", v))
		} else {
			cfg.Port = port
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_LOG_LEVEL")); v != "" {
		switch strings.ToLower(v) {
		case "debug":
			cfg.LogLevel = slog.LevelDebug
		case "info":
			cfg.LogLevel = slog.LevelInfo
		case "warn", "warning":
			cfg.LogLevel = slog.LevelWarn
		case "error":
			cfg.LogLevel = slog.LevelError
		default:
			errs = append(errs, fmt.Errorf("TEMPO_LOG_LEVEL %q is not valid: use one of debug, info, warn, error", v))
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_LOG_FORMAT")); v != "" {
		switch f := strings.ToLower(v); f {
		case "text", "json":
			cfg.LogFormat = f
		default:
			errs = append(errs, fmt.Errorf("TEMPO_LOG_FORMAT %q is not valid: use text or json", v))
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_SCAN_INTERVAL")); v != "" {
		d, err := parseScanInterval(v)
		if err != nil {
			errs = append(errs, err)
		} else {
			cfg.ScanInterval = d
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_TRUSTED_PROXIES")); v != "" {
		proxies, err := parseTrustedProxies(v)
		if err != nil {
			errs = append(errs, err)
		} else {
			cfg.TrustedProxies = proxies
		}
	}

	cfg.AdminUser = strings.TrimSpace(getenv("TEMPO_ADMIN_USER"))
	cfg.AdminPasswordFile = strings.TrimSpace(getenv("TEMPO_ADMIN_PASSWORD_FILE"))
	switch {
	case cfg.AdminUser != "" && cfg.AdminPasswordFile == "":
		errs = append(errs, errors.New("TEMPO_ADMIN_USER is set but TEMPO_ADMIN_PASSWORD_FILE is not: set both to create the admin at startup, or neither to use the setup code from the log"))
	case cfg.AdminUser == "" && cfg.AdminPasswordFile != "":
		errs = append(errs, errors.New("TEMPO_ADMIN_PASSWORD_FILE is set but TEMPO_ADMIN_USER is not: set both to create the admin at startup, or neither to use the setup code from the log"))
	case cfg.AdminUser != "":
		if err := auth.ValidateUsername(cfg.AdminUser); err != nil {
			errs = append(errs, fmt.Errorf("TEMPO_ADMIN_USER %q is not valid: %w", cfg.AdminUser, err))
		}
	}

	assistant, assistantErrs := loadAssistant(getenv)
	cfg.Assistant = assistant
	errs = append(errs, assistantErrs...)

	mfaKey, err := loadMFAKey(getenv)
	if err != nil {
		errs = append(errs, err)
	}
	cfg.MFAKey = mfaKey

	if v := strings.TrimSpace(getenv("TEMPO_MFA_REQUIRE_ADMIN")); v != "" {
		on, err := ParseSwitch("TEMPO_MFA_REQUIRE_ADMIN", v)
		if err != nil {
			errs = append(errs, err)
		}
		cfg.MFARequireAdmin = on
	}

	return cfg, errors.Join(errs...)
}

// ParseSwitch reads the value of an on-or-off setting: true, 1, yes or on, or
// false, 0, no or off, in any case. Anything else is an error that names the
// variable and what it accepts, and never decides for the caller.
func ParseSwitch(name, v string) (bool, error) {
	switch strings.ToLower(v) {
	case "true", "1", "yes", "on":
		return true, nil
	case "false", "0", "no", "off":
		return false, nil
	}
	return false, fmt.Errorf("%s %q is not valid: use true or false", name, v)
}

// loadMFAKey reads TEMPO_MFA_KEY or TEMPO_MFA_KEY_FILE and checks that it is a
// key. It returns an empty Secret when neither is set. An error names the
// variable (and the file) and never contains the value.
func loadMFAKey(getenv func(string) string) (Secret, error) {
	key, err := readSecret(getenv, "TEMPO_MFA_KEY")
	if err != nil || !key.IsSet() {
		return "", err
	}
	if _, err := mfa.ParseKey(key.Reveal()); err != nil {
		if path := strings.TrimSpace(getenv("TEMPO_MFA_KEY_FILE")); path != "" {
			return "", fmt.Errorf("TEMPO_MFA_KEY_FILE %q does not hold a valid key: %w", path, err)
		}
		return "", fmt.Errorf("TEMPO_MFA_KEY is not valid: %w", err)
	}
	return key, nil
}

// DefaultScanInterval is how often the library is scanned when
// TEMPO_SCAN_INTERVAL is not set.
const DefaultScanInterval = 6 * time.Hour

// minScanInterval keeps a typo from turning the schedule into a busy loop.
const minScanInterval = time.Minute

// parseScanInterval reads TEMPO_SCAN_INTERVAL: a duration such as 30m or 12h of
// at least a minute, or 0 or off to turn the schedule off.
func parseScanInterval(v string) (time.Duration, error) {
	switch strings.ToLower(v) {
	case "0", "off", "disabled":
		return 0, nil
	}
	d, err := time.ParseDuration(v)
	if err != nil || d < minScanInterval {
		return 0, fmt.Errorf("TEMPO_SCAN_INTERVAL %q is not valid: use a duration of at least 1m such as 30m or 12h, or off to turn scheduled scans off", v)
	}
	return d, nil
}

// parseTrustedProxies reads a comma-separated list of IP addresses or CIDR
// ranges. Any entry that is neither is an error.
func parseTrustedProxies(v string) ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, entry := range strings.Split(v, ",") {
		entry = strings.TrimSpace(entry)
		p, err := netip.ParsePrefix(entry)
		if err != nil {
			addr, addrErr := netip.ParseAddr(entry)
			if addrErr != nil {
				return nil, fmt.Errorf("TEMPO_TRUSTED_PROXIES entry %q is not an IP address or CIDR range: use a list such as 127.0.0.1,172.18.0.0/16", entry)
			}
			p = netip.PrefixFrom(addr, addr.BitLen())
		}
		if a := p.Addr(); a.Is4In6() && p.Bits() >= 96 {
			p = netip.PrefixFrom(a.Unmap(), p.Bits()-96)
		}
		out = append(out, p.Masked())
	}
	return out, nil
}

func checkMusicDir(dir string) error {
	info, err := os.Stat(dir)
	switch {
	case errors.Is(err, os.ErrNotExist):
		return fmt.Errorf("MUSIC_DIR %q does not exist: check the path, or mount your music folder there", dir)
	case err != nil:
		return fmt.Errorf("MUSIC_DIR %q cannot be read: %w", dir, err)
	case !info.IsDir():
		return fmt.Errorf("MUSIC_DIR %q is not a directory", dir)
	}
	f, err := os.Open(dir)
	if err == nil {
		_, err = f.Readdirnames(1)
		_ = f.Close()
	}
	if err != nil && !errors.Is(err, io.EOF) {
		return fmt.Errorf("MUSIC_DIR %q cannot be read: %w", dir, err)
	}
	return nil
}

func checkDBPath(path string) error {
	if info, err := os.Stat(path); err == nil && info.IsDir() {
		return fmt.Errorf("DB_PATH %q is a directory: point it at a database file such as %s", path, filepath.Join(path, "tempo.db"))
	}
	dir := filepath.Dir(path)
	info, err := os.Stat(dir)
	switch {
	case errors.Is(err, os.ErrNotExist):
		return fmt.Errorf("DB_PATH %q: the directory %q does not exist; create it first", path, dir)
	case err != nil:
		return fmt.Errorf("DB_PATH %q: cannot access %q: %w", path, dir, err)
	case !info.IsDir():
		return fmt.Errorf("DB_PATH %q: %q is not a directory", path, dir)
	}
	return nil
}
