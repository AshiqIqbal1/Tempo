package auth

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var testNow = time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)

func openStore(t *testing.T) *db.DB {
	t.Helper()
	database, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	return database
}

func writeFile(t *testing.T, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "admin-password")
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestReadPasswordFileTrimsOneTrailingNewline(t *testing.T) {
	for content, want := range map[string]string{
		"hunter22-hunter22":     "hunter22-hunter22",
		"hunter22-hunter22\n":   "hunter22-hunter22",
		"hunter22-hunter22\r\n": "hunter22-hunter22",
		"with space \n":         "with space ",
		"two\n\n":               "two\n",
	} {
		got, err := ReadPasswordFile(writeFile(t, content))
		if err != nil || got != want {
			t.Errorf("ReadPasswordFile(%q) = %q, %v; want %q", content, got, err, want)
		}
	}
	if _, err := ReadPasswordFile(filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Errorf("ReadPasswordFile of a missing file succeeded")
	}
}

func TestBootstrapAdminCreatesTheAdminFromAPasswordFile(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	file := writeFile(t, "a-long-enough-password\n")

	created, err := BootstrapAdmin(context.Background(), store, hasher, "owner", file, testNow)
	if err != nil || !created {
		t.Fatalf("BootstrapAdmin: created=%v err=%v, want true nil", created, err)
	}
	user, hash, err := store.GetUserCredentials("OWNER")
	if err != nil {
		t.Fatal(err)
	}
	if user.Role != models.RoleAdmin || user.Username != "owner" {
		t.Errorf("user = %+v, want admin owner", user)
	}
	if ok, _, err := hasher.Verify(context.Background(), hash, "a-long-enough-password"); err != nil || !ok {
		t.Errorf("the stored hash does not match the password in the file (the trailing newline must be dropped)")
	}
	if has, err := store.HasAdmin(); err != nil || !has {
		t.Errorf("HasAdmin = %v, %v, want true", has, err)
	}
}

func TestBootstrapAdminDoesNothingWhenAnAdminExists(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	ctx := context.Background()
	hash, err := hasher.Hash(ctx, "existing admin pw")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.CreateFirstAdmin("first", hash, testNow); err != nil {
		t.Fatal(err)
	}

	created, err := BootstrapAdmin(ctx, store, hasher, "second", writeFile(t, "another-long-password"), testNow)
	if err != nil || created {
		t.Fatalf("BootstrapAdmin with an admin present: created=%v err=%v, want false nil", created, err)
	}
	if _, _, err := store.GetUserCredentials("second"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("a second admin was created (err=%v)", err)
	}
}

func TestBootstrapAdminRejectsBadInputWithoutEchoingTheSecret(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	for name, tc := range map[string]struct{ user, file string }{
		"short password":   {"owner", writeFile(t, "p4ss!\n")},
		"empty file":       {"owner", writeFile(t, "\n")},
		"missing file":     {"owner", filepath.Join(t.TempDir(), "nope")},
		"invalid username": {"bad name!", writeFile(t, "a-long-enough-password")},
	} {
		created, err := BootstrapAdmin(context.Background(), store, hasher, tc.user, tc.file, testNow)
		if err == nil || created {
			t.Errorf("%s: created=%v err=%v, want an error", name, created, err)
			continue
		}
		if strings.Contains(err.Error(), "p4ss!") {
			t.Errorf("%s: error repeats the password: %v", name, err)
		}
	}
	if has, _ := store.HasAdmin(); has {
		t.Errorf("an admin exists after only invalid bootstrap attempts")
	}
}

func TestResetPasswordReplacesTheHashAndEndsEverySession(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	ctx := context.Background()
	oldHash, _ := hasher.Hash(ctx, "old password 1")
	admin, err := store.CreateFirstAdmin("owner", oldHash, testNow)
	if err != nil {
		t.Fatal(err)
	}
	token, tokenHash, _ := NewToken()
	_ = token
	if err := store.CreateSession(db.NewSession{TokenHash: tokenHash, UserID: admin.ID, CreatedAt: testNow, ExpiresAt: testNow.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}

	if err := ResetPassword(ctx, store, hasher, "Owner", "brand new password"); err != nil {
		t.Fatalf("ResetPassword: %v", err)
	}
	_, hash, err := store.GetUserCredentials("owner")
	if err != nil {
		t.Fatal(err)
	}
	if ok, _, _ := hasher.Verify(ctx, hash, "old password 1"); ok {
		t.Errorf("the old password still works")
	}
	if ok, _, _ := hasher.Verify(ctx, hash, "brand new password"); !ok {
		t.Errorf("the new password does not work")
	}
	if _, _, err := store.GetSession(tokenHash, testNow); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("the session survived a password reset (err=%v)", err)
	}
}

// lookupFailure is a store whose account lookup fails with a database error.
type lookupFailure struct{ AccountStore }

var errDatabaseLocked = errors.New("database is locked")

func (lookupFailure) GetUserCredentials(string) (models.User, string, error) {
	return models.User{}, "", errDatabaseLocked
}

func TestResetPasswordDoesNotCallADatabaseFailureAMissingAccount(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	ctx := context.Background()

	err := ResetPassword(ctx, lookupFailure{store}, hasher, "owner", "brand new password")
	if !errors.Is(err, errDatabaseLocked) {
		t.Fatalf("ResetPassword error = %v, want the database error wrapped", err)
	}
	if strings.Contains(err.Error(), "no account named") {
		t.Errorf("a database failure is reported as a missing account: %v", err)
	}

	err = ResetPassword(ctx, store, hasher, "nobody", "brand new password")
	if err == nil || !strings.Contains(err.Error(), "no account named") {
		t.Errorf("unknown account: ResetPassword error = %v, want a no-account message", err)
	}
}

func TestResetPasswordRejectsUnknownUsersAndWeakPasswords(t *testing.T) {
	store := openStore(t)
	hasher := NewHasher(fastParams, 2)
	ctx := context.Background()
	hash, _ := hasher.Hash(ctx, "old password 1")
	if _, err := store.CreateFirstAdmin("owner", hash, testNow); err != nil {
		t.Fatal(err)
	}
	if err := ResetPassword(ctx, store, hasher, "nobody", "a good long password"); err == nil {
		t.Errorf("reset for an unknown user succeeded")
	}
	if err := ResetPassword(ctx, store, hasher, "owner", "p4ss!"); err == nil {
		t.Errorf("reset to a weak password succeeded")
	}
	_, stored, _ := store.GetUserCredentials("owner")
	if ok, _, _ := hasher.Verify(ctx, stored, "old password 1"); !ok {
		t.Errorf("a rejected reset changed the password")
	}
}
