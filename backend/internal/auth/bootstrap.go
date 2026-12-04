package auth

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// AccountStore is what the startup and recovery routines need from the
// database. *db.DB implements it.
type AccountStore interface {
	HasAdmin() (bool, error)
	CreateFirstAdmin(username, passwordHash string, now time.Time) (models.User, error)
	GetUserCredentials(username string) (models.User, string, error)
	SetPasswordHash(userID int64, passwordHash string) error
	DeleteSessions(userID int64, except []byte) error
}

// ReadPasswordFile returns the contents of a secret file with one trailing
// newline removed, the way Docker and Kubernetes secrets are usually written.
func ReadPasswordFile(path string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	b = bytes.TrimSuffix(b, []byte("\n"))
	b = bytes.TrimSuffix(b, []byte("\r"))
	return string(b), nil
}

// BootstrapAdmin creates the admin account named by TEMPO_ADMIN_USER with the
// password in the file named by TEMPO_ADMIN_PASSWORD_FILE, when the server has
// no admin yet. It reports whether it created one. When an admin exists it does
// nothing and does not read the file, so the secret can be removed after the
// first start.
func BootstrapAdmin(ctx context.Context, store AccountStore, hasher *Hasher, username, passwordFile string, now time.Time) (created bool, err error) {
	if has, err := store.HasAdmin(); err != nil || has {
		return false, err
	}
	if err := ValidateUsername(username); err != nil {
		return false, fmt.Errorf("TEMPO_ADMIN_USER: %w", err)
	}
	password, err := ReadPasswordFile(passwordFile)
	if err != nil {
		return false, fmt.Errorf("TEMPO_ADMIN_PASSWORD_FILE: %w", err)
	}
	if err := ValidatePassword(password); err != nil {
		return false, fmt.Errorf("TEMPO_ADMIN_PASSWORD_FILE %s: %w", passwordFile, err)
	}
	hash, err := hasher.Hash(ctx, password)
	if err != nil {
		return false, err
	}
	switch _, err := store.CreateFirstAdmin(username, hash, now); {
	case errors.Is(err, db.ErrSetupDone):
		return false, nil // another start created it first
	case err != nil:
		return false, err
	}
	return true, nil
}

// ResetPassword sets a new password for an account and ends all of its
// sessions. It is the way back in for an admin who forgot theirs, run on the
// server (tempo admin reset-password).
func ResetPassword(ctx context.Context, store AccountStore, hasher *Hasher, username, newPassword string) error {
	if err := ValidatePassword(newPassword); err != nil {
		return err
	}
	user, _, err := store.GetUserCredentials(username)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return fmt.Errorf("no account named %q", username)
	case err != nil:
		return fmt.Errorf("look up account %q: %w", username, err)
	}
	hash, err := hasher.Hash(ctx, newPassword)
	if err != nil {
		return err
	}
	if err := store.SetPasswordHash(user.ID, hash); err != nil {
		return err
	}
	return store.DeleteSessions(user.ID, nil)
}
