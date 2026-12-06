package main

import (
	"fmt"
	"log/slog"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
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

// userLister is what logAdminPolicy needs of the database.
type userLister interface {
	ListUsers() ([]models.UserListItem, error)
}

// logAdminPolicy tells the operator, once, at startup, that two-step verification
// is required for administrators, and how many admins who can sign in have not
// set it up yet: each of them can set it up and do nothing else until they have.
// It names nobody. With the policy off it logs nothing, so a server that does not
// use it behaves exactly as before.
func logAdminPolicy(cfg config.Config, store userLister, logger *slog.Logger) {
	if !cfg.MFARequireAdmin {
		return
	}
	users, err := store.ListUsers()
	if err != nil {
		logger.Warn("two-step verification is required for administrators, but the accounts could not be counted", "error", err)
		return
	}
	without := 0
	for _, u := range users {
		if u.Role == models.RoleAdmin && !u.Disabled && !u.MFAEnabled {
			without++
		}
	}
	const msg = "two-step verification is required for administrators: an admin who has not set it up can only set it up until they do"
	if without > 0 {
		// Until they have, whoever knows such an admin's password can set it up
		// first and so hold the account: that is not news, it is a risk.
		logger.Warn(msg, "admins_without_it", without)
		return
	}
	logger.Info(msg, "admins_without_it", without)
}
