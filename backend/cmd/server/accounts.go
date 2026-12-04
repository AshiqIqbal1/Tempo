package main

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
)

// prepareAccounts makes sure the server can be reached by someone. When
// TEMPO_ADMIN_USER and TEMPO_ADMIN_PASSWORD_FILE are set and the server has no
// admin yet, it creates that admin. When there is still no admin afterwards it
// returns a fresh one-time setup code and logs it, so the owner can create the
// admin with POST /setup. The code is empty when an admin already exists.
//
// The code lives only in memory: it is new on every start. It is written to
// notice, the server's stderr, rather than the log, so TEMPO_LOG_LEVEL cannot hide it.
func prepareAccounts(ctx context.Context, store auth.AccountStore, hasher *auth.Hasher, cfg config.Config, logger *slog.Logger, notice io.Writer, now time.Time) (setupCode string, err error) {
	if cfg.AdminUser != "" {
		created, err := auth.BootstrapAdmin(ctx, store, hasher, cfg.AdminUser, cfg.AdminPasswordFile, now)
		if err != nil {
			return "", fmt.Errorf("create the admin account: %w", err)
		}
		if created {
			logger.Info("admin account created from TEMPO_ADMIN_USER and TEMPO_ADMIN_PASSWORD_FILE; the password file is not needed any more")
		}
	}

	has, err := store.HasAdmin()
	if err != nil {
		return "", fmt.Errorf("check for an admin account: %w", err)
	}
	if has {
		return "", nil
	}
	code, err := auth.NewCode()
	if err != nil {
		return "", fmt.Errorf("generate a setup code: %w", err)
	}
	if _, err := fmt.Fprintf(notice, "Setup code: %s. No admin account exists yet. Open Tempo and enter this one-time code, or send it with POST /setup, to create the admin. It changes on every start and stops working once an admin exists.\n", code); err != nil {
		return "", fmt.Errorf("print the setup code: %w", err)
	}
	return code, nil
}

// warnPlainHTTP tells the operator that the server speaks plain HTTP. It
// still runs: a home network or a Tailscale tailnet is a fair place for it.
// What it cannot do is hide a password or a session token from someone who can
// watch the network, so the log says what to put in front of it.
func warnPlainHTTP(logger *slog.Logger, addr string) {
	logger.Warn("serving plain HTTP: passwords and session tokens are not encrypted on the network. "+
		"Use it only on a network you trust, or put HTTPS in front of it (for example tailscale serve, Caddy or nginx)",
		"addr", addr)
}
