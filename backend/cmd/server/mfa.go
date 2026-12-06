package main

import (
	"fmt"
	"log/slog"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
)

// prepareMFA finds the key that seals authenticator secrets and runs the check
// that must pass before the server listens: if any account has two-step
// verification on and the key that opens its secret is not available, the
// server refuses to start rather than let that account in with a password alone.
//
// It creates nothing and logs nothing when nobody is enrolled, so a server that
// does not use two-step verification behaves exactly as it did.
func prepareMFA(cfg config.Config, store mfa.KeyUsage, logger *slog.Logger) (*mfa.Keys, error) {
	keys, err := mfa.NewKeys(mfa.KeysOptions{Supplied: cfg.MFAKey.Reveal(), Dir: dataDir(cfg.DBPath), Logger: logger})
	if err != nil {
		return nil, fmt.Errorf("two-step verification key: %w", err)
	}
	if err := mfa.CheckStartup(store, keys); err != nil {
		return nil, err
	}
	return keys, nil
}
