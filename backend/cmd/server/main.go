package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/api"
	"github.com/AshiqIqbal1/Tempo/backend/internal/artistphoto"
	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
	"github.com/AshiqIqbal1/Tempo/backend/internal/voice"
	"github.com/AshiqIqbal1/Tempo/backend/internal/waveform"
)

// version is reported by GET /health. Release builds set it with
// -ldflags "-X main.version=<version>".
var version = "dev"

// scanStopTimeout is how long shutdown waits for a running scan to stop between
// two transactions. With the 8 s the HTTP server gets (api.ShutdownTimeout) it
// keeps the whole shutdown under Docker's 10 s stop grace period.
const scanStopTimeout = 1500 * time.Millisecond

func main() {
	// "tempo admin ..." is the way back in for an admin who lost their
	// password. It never starts the server.
	if len(os.Args) > 1 && os.Args[1] == "admin" {
		os.Exit(adminCommand(os.Args[2:], adminIO{
			stdin:      os.Stdin,
			stdinIsTTY: isTerminal(os.Stdin),
			stdout:     os.Stdout,
			stderr:     os.Stderr,
			getenv:     os.Getenv,
		}))
	}

	cfg, err := config.Load(os.Getenv)
	// Transcodes are cached next to the database unless configured otherwise.
	tcCfg, tcErr := transcode.ConfigFromEnv(dataDir(cfg.DBPath), os.Getenv)
	if err := errors.Join(err, tcErr); err != nil {
		fmt.Fprintf(os.Stderr, "tempo: invalid configuration:\n  - %s\n",
			strings.ReplaceAll(err.Error(), "\n", "\n  - "))
		os.Exit(2)
	}
	logger := newLogger(cfg)
	slog.SetDefault(logger) // also routes the standard log package through slog
	logAssistant(logger, cfg.Assistant)

	if err := run(cfg, tcCfg, logger); err != nil {
		logger.Error("server failed", "error", err)
		os.Exit(1)
	}
}

func run(cfg config.Config, tcCfg transcode.Config, logger *slog.Logger) error {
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
	defer func() {
		if err := database.Close(); err != nil {
			logger.Warn("closing the database", "error", err)
		}
	}()

	// Two-step verification must never be skipped: with an account enrolled and
	// the key that opens its secret missing, the server does not start. Nothing
	// happens when nobody is enrolled.
	mfaKeys, err := prepareMFA(cfg, database, logger)
	if err != nil {
		return err
	}
	logAdminPolicy(cfg, database, logger)

	// Covers stored before cover colours existed get theirs in the background.
	// It writes to the database, so it stops (with ctx) and is waited for before
	// the database closes, on every way out of run.
	accents := startAccentBackfill(ctx, database, logger)
	defer func() {
		stop()
		stopCtx, cancel := context.WithTimeout(context.Background(), scanStopTimeout)
		defer cancel()
		if err := accents.Wait(stopCtx); err != nil {
			logger.Warn("the cover colour work did not stop in time", "error", err)
		}
	}()

	hasher := auth.NewDefaultHasher()
	setupCode, err := prepareAccounts(ctx, database, hasher, cfg, logger, os.Stderr, time.Now())
	if err != nil {
		return err
	}

	// Artist photos are looked up at an outside service, and only once an admin
	// has turned that on: the setting is off on a new server, and while it is off
	// the service makes no request. It runs on its own goroutine, so a scan never
	// waits for it, and it stops before the database closes because it writes
	// its records there.
	photos := artistphoto.New(artistphoto.Options{
		Store:  database,
		Source: artistphoto.NewClient(artistphoto.ClientOptions{}),
		Dir:    filepath.Join(dataDir(cfg.DBPath), "artist-photos"),
		Logger: logger,
	})
	defer photos.Close()
	if photos.Enabled() {
		logger.Info("artist photos on: artist names are looked up at Deezer, turn this off in the app's Settings")
	}

	// One manager owns the only scan goroutine. The startup scan, POST /scan, the
	// file watcher and the schedule all go through it. A watcher scan covers
	// only the directories that changed. A scan that ends well asks the photo
	// service to look up the artists it may have added; that returns at once.
	scans := scanner.NewManager(ctx, func(ctx context.Context, p *scanner.Progress) (scanner.Summary, error) {
		sum, err := scanner.Scan(ctx, cfg.MusicDir, database, scanner.Options{Progress: p, Logger: logger, Dirs: scanner.DirsFrom(ctx)})
		if err == nil {
			photos.Kick()
		}
		return sum, err
	}, logger)

	transcoder, err := transcode.New(tcCfg)
	if err != nil {
		// Originals stay playable; only quality requests lose transcoding.
		logger.Warn("transcoding disabled, quality requests will get the original file", "error", err)
		transcoder = nil
	}
	// The router stops the transcoder as soon as ctx is canceled. Closing it
	// again here waits until ffmpeg has exited and its temporary files are
	// gone, and also covers an early return.
	defer func() {
		if err := transcoder.Close(); err != nil {
			logger.Warn("stopping the transcoder", "error", err)
		}
	}()

	// Waveforms are computed on first request with the same ffmpeg as the
	// transcoder. Without ffmpeg the app keeps its plain seek bar.
	waveforms := waveform.New(ctx, database, tcCfg.FFmpegPath)

	// The assistant is off until a provider and its key are configured. It
	// stops before the database closes, because it purges old conversations in
	// the background.
	assist := startAssistant(cfg.Assistant, database, logger)
	if assist != nil {
		defer assist.Close()
	}

	// Voice commands run on the server's own library, with no provider or key,
	// so they are always on.
	voiceCommands := voice.NewResolver(voice.NewStoreLibrary(database))

	router := api.NewRouter(api.Options{
		Store:          database,
		MusicDir:       cfg.MusicDir,
		Version:        version,
		Logger:         logger,
		Scans:          scans,
		Context:        ctx,
		Transcoder:     transcoder,
		Waveforms:      waveforms,
		Assistant:      assist,
		Voice:          voiceCommands,
		ArtistPhotos:   photos,
		Hasher:         hasher,
		SetupCode:      setupCode,
		TrustedProxies: cfg.TrustedProxies,
		MFAKeys:        mfaKeys,

		RequireAdminMFA: cfg.MFARequireAdmin,
	})

	ln, err := net.Listen("tcp", cfg.Addr())
	if err != nil {
		return fmt.Errorf("listen on port %d (set TEMPO_PORT to use another port): %w", cfg.Port, err)
	}
	logger.Info("server started", "addr", ln.Addr().String(), "version", version,
		"music_dir", cfg.MusicDir, "db_path", cfg.DBPath)
	warnPlainHTTP(logger, ln.Addr().String())

	// The watcher starts before the startup scan so that nothing copied in
	// meanwhile is missed. New music appears on its own: a watcher scans the folders that change, and
	// a schedule scans everything now and then. Both stop with ctx, before the
	// scan manager is waited for.
	auto := scanner.StartAuto(ctx, scans, scanner.AutoOptions{
		Root:     cfg.MusicDir,
		Interval: cfg.ScanInterval,
		Logger:   logger,
	})

	// Scan in the background so the API is available immediately.
	if _, _, err := scans.Start("startup"); err != nil {
		logger.Warn("startup scan skipped", "error", err)
	}

	serveErr := api.Serve(ctx, api.NewServer(cfg.Addr(), router, logger), ln, logger, api.ShutdownTimeout)

	// Serve returns after a signal (ctx is canceled) or when the server fails.
	// Either way, stop the scan between two transactions and let it finish the
	// one it is in before the database closes.
	stop()
	auto.Close()
	if assist != nil {
		assist.Close()
	}
	photos.Close()
	stopCtx, cancel := context.WithTimeout(context.Background(), scanStopTimeout)
	defer cancel()
	if err := scans.Wait(stopCtx); err != nil {
		logger.Warn("the scan did not stop in time; exiting without closing the database", "error", err)
		return serveErr
	}
	if err := accents.Wait(stopCtx); err != nil {
		logger.Warn("the cover colour work did not stop in time; exiting without closing the database", "error", err)
		return serveErr
	}
	if err := database.Close(); err != nil {
		logger.Warn("closing the database", "error", err)
	}
	return serveErr
}

// isTerminal reports whether f is an interactive terminal. /dev/null is a
// character device too, but nobody types into it.
func isTerminal(f *os.File) bool {
	info, err := f.Stat()
	if err != nil || info.Mode()&os.ModeCharDevice == 0 {
		return false
	}
	null, err := os.Stat(os.DevNull)
	return err != nil || !os.SameFile(info, null)
}

// dataDir is the folder that holds the database file. DB_PATH may be a plain
// path or a SQLite "file:" URI; an in-memory database uses the working folder.
func dataDir(dbPath string) string {
	p, _, _ := strings.Cut(strings.TrimPrefix(dbPath, "file:"), "?")
	if p == "" || p == ":memory:" {
		return "."
	}
	return filepath.Dir(p)
}

// startAssistant returns the assistant service, or nil while it is off. The
// claude and ollama providers pass the settings check but have no adapter yet,
// so they leave the assistant off, with a warning that says why.
func startAssistant(settings config.Assistant, database *db.DB, logger *slog.Logger) *assistant.Service {
	if !settings.Enabled() {
		return nil
	}
	cfg := assistant.FromSettings(settings)
	if !cfg.Enabled() {
		logger.Warn("the assistant stays off: its provider has no adapter yet or no key is set", "provider", settings.Provider)
		return nil
	}
	logger.Info("assistant on", "provider", cfg.Provider, "model", cfg.Model,
		"daily_cap", cfg.DailyCap, "calls_per_minute", cfg.CallsPerMinute)
	return assistant.New(assistant.Options{
		Config:  cfg,
		Model:   assistant.NewOpenAIClient(cfg, nil),
		Library: assistant.NewStoreLibrary(database),
		Store:   database,
		Logger:  logger,
	})
}

// logAssistant records which assistant settings were loaded, so the operator
// can see them take effect. It says only whether a key is set, never the key.
// While the assistant is off it logs nothing.
func logAssistant(logger *slog.Logger, a config.Assistant) {
	if !a.Enabled() {
		return
	}
	logger.Info("assistant settings loaded", "provider", a.Provider, "base_url", a.BaseURL, "model", a.Model,
		"api_key_set", a.APIKey.IsSet(), "monthly_budget_usd", a.MonthlyBudgetUSD, "daily_call_limit", a.DailyCallLimit)
}

func newLogger(cfg config.Config) *slog.Logger {
	opts := &slog.HandlerOptions{Level: cfg.LogLevel}
	if cfg.LogFormat == "json" {
		return slog.New(slog.NewJSONHandler(os.Stderr, opts))
	}
	return slog.New(slog.NewTextHandler(os.Stderr, opts))
}
