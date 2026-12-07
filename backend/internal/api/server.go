package api

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"time"
)

// ShutdownTimeout is how long in-flight requests get to finish after SIGTERM.
// It is below Docker's default 10 s stop grace period so the forced close and
// a clean exit happen before Docker sends SIGKILL.
const ShutdownTimeout = 8 * time.Second

// NewServer returns an http.Server for h with timeouts that protect against
// slow or stalled clients. Audio streams lift the read and write deadlines for
// their own responses (see streamTrack), so long playback is not cut off. Event
// streams give every event a write deadline of its own (see newEventStream).
func NewServer(addr string, h http.Handler, logger *slog.Logger) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    64 << 10,
		ErrorLog:          slog.NewLogLogger(logger.Handler(), slog.LevelWarn),
	}
}

// Serve serves on ln until ctx is canceled, then shuts down gracefully: the
// listener closes at once so new connections are refused, and in-flight
// requests get up to shutdownTimeout to finish before their connections are
// closed.
func Serve(ctx context.Context, srv *http.Server, ln net.Listener, logger *slog.Logger, shutdownTimeout time.Duration) error {
	served := make(chan error, 1)
	go func() { served <- srv.Serve(ln) }()

	select {
	case err := <-served:
		return err
	case <-ctx.Done():
	}

	logger.Info("shutting down", "timeout", shutdownTimeout.String())
	shutdownCtx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		logger.Warn("requests still running at the shutdown deadline; closing their connections", "error", err)
		if err := srv.Close(); err != nil {
			logger.Warn("closing connections", "error", err)
		}
	}
	if err := <-served; err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	logger.Info("server stopped")
	return nil
}
