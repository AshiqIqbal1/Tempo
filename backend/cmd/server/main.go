package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/api"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
)

// version is reported by GET /health. Release builds set it with
// -ldflags "-X main.version=<version>".
var version = "dev"

func main() {
	cfg, err := config.Load(os.Getenv)
	if err != nil {
		fmt.Fprintf(os.Stderr, "tempo: invalid configuration:\n  - %s\n",
			strings.ReplaceAll(err.Error(), "\n", "\n  - "))
		os.Exit(2)
	}
	logger := newLogger(cfg)
	slog.SetDefault(logger) // also routes the standard log package through slog

	if err := run(cfg, logger); err != nil {
		logger.Error("server failed", "error", err)
		os.Exit(1)
	}
}

func run(cfg config.Config, logger *slog.Logger) error {
	// The root context is canceled on SIGINT or SIGTERM. A second signal
	// kills the process immediately.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		stop()
	}()

	database, err := db.New(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("open database %q: %w", cfg.DBPath, err)
	}

	scan := func(context.Context) error { return scanner.Scan(cfg.MusicDir, database) }
	router := api.NewRouter(api.Options{
		Store:    database,
		MusicDir: cfg.MusicDir,
		Version:  version,
		Logger:   logger,
		Scan:     scan,
		Context:  ctx,
	})

	ln, err := net.Listen("tcp", cfg.Addr())
	if err != nil {
		return fmt.Errorf("listen on port %d (set TEMPO_PORT to use another port): %w", cfg.Port, err)
	}
	logger.Info("server started", "addr", ln.Addr().String(), "version", version,
		"music_dir", cfg.MusicDir, "db_path", cfg.DBPath)

	// Scan in the background so the API is available immediately.
	go func() {
		start := time.Now()
		logger.Info("scan started", "trigger", "startup")
		if err := scan(ctx); err != nil {
			logger.Error("scan failed", "error", err, "duration_ms", time.Since(start).Milliseconds())
			return
		}
		logger.Info("scan finished", "duration_ms", time.Since(start).Milliseconds())
	}()

	return api.Serve(ctx, api.NewServer(cfg.Addr(), router, logger), ln, logger, api.ShutdownTimeout)
}

func newLogger(cfg config.Config) *slog.Logger {
	opts := &slog.HandlerOptions{Level: cfg.LogLevel}
	if cfg.LogFormat == "json" {
		return slog.New(slog.NewJSONHandler(os.Stderr, opts))
	}
	return slog.New(slog.NewTextHandler(os.Stderr, opts))
}
