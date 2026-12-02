// Package config loads the server's settings from environment variables and
// validates them at startup.
package config

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"strings"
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
}

// Addr is the listen address for the configured port on all interfaces.
func (c Config) Addr() string { return ":" + strconv.Itoa(c.Port) }

// Load reads settings through getenv (os.Getenv in production) and reports
// every invalid setting at once.
func Load(getenv func(string) string) (Config, error) {
	cfg := Config{DBPath: "./tempo.db", Port: 8081, LogLevel: slog.LevelInfo, LogFormat: "text"}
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

	return cfg, errors.Join(errs...)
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
	// SQLite URIs and in-memory databases are passed through unchecked.
	if strings.HasPrefix(path, "file:") || path == ":memory:" {
		return nil
	}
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
