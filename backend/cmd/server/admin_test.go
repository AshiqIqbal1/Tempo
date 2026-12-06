package main

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

type adminRun struct {
	out, errOut bytes.Buffer
	code        int
}

// runAdmin runs "tempo admin ..." against a database file in a fresh folder.
func runAdmin(t *testing.T, dbPath string, stdin string, tty bool, args ...string) *adminRun {
	t.Helper()
	music := t.TempDir()
	r := &adminRun{}
	r.code = adminCommand(args, adminIO{
		stdin:      strings.NewReader(stdin),
		stdinIsTTY: tty,
		stdout:     &r.out,
		stderr:     &r.errOut,
		getenv: func(k string) string {
			return map[string]string{"MUSIC_DIR": music, "DB_PATH": dbPath}[k]
		},
	})
	return r
}

// accountWithSession makes alice, with a live session, in the database file.
func accountWithSession(t *testing.T) (dbPath string, user models.User, token string) {
	t.Helper()
	dbPath = filepath.Join(t.TempDir(), "tempo.db")
	d, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	hash, err := auth.NewDefaultHasher().Hash(context.Background(), "old password 123")
	if err != nil {
		t.Fatal(err)
	}
	user, err = d.CreateFirstAdmin("alice", hash, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	token, tokenHash, err := auth.NewToken()
	if err != nil {
		t.Fatal(err)
	}
	if err := d.CreateSession(db.NewSession{TokenHash: tokenHash, UserID: user.ID, CreatedAt: time.Now(), ExpiresAt: time.Now().Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	return dbPath, user, token
}

func TestResetPasswordFromStandardInputChangesItAndEndsSessions(t *testing.T) {
	dbPath, user, token := accountWithSession(t)

	r := runAdmin(t, dbPath, "a brand new password\n", false, "reset-password", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if strings.Contains(r.out.String()+r.errOut.String(), "a brand new password") {
		t.Errorf("the new password was printed")
	}

	d, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	_, hash, err := d.GetUserCredentials("alice")
	if err != nil {
		t.Fatal(err)
	}
	h := auth.NewDefaultHasher()
	if ok, _, _ := h.Verify(context.Background(), hash, "a brand new password"); !ok {
		t.Errorf("the new password does not work")
	}
	if ok, _, _ := h.Verify(context.Background(), hash, "old password 123"); ok {
		t.Errorf("the old password still works")
	}
	if _, _, err := d.GetSession(auth.HashToken(token), time.Now()); err == nil {
		t.Errorf("the session of user %d survived a password reset", user.ID)
	}
}

func TestResetPasswordFromAFile(t *testing.T) {
	dbPath, _, _ := accountWithSession(t)
	file := writePasswordFile(t, "from a file 12345\n")
	r := runAdmin(t, dbPath, "", true, "reset-password", "--password-file", file, "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
}

func TestResetPasswordRefusesToReadFromATerminal(t *testing.T) {
	dbPath, _, _ := accountWithSession(t)
	r := runAdmin(t, dbPath, "typed password 123\n", true, "reset-password", "alice")
	if r.code != 2 || !strings.Contains(r.errOut.String(), "--password-file") {
		t.Errorf("exit %d, stderr %q: want 2 and a pointer to --password-file", r.code, r.errOut.String())
	}
}

func TestResetPasswordFailures(t *testing.T) {
	dbPath, _, _ := accountWithSession(t)
	for name, tc := range map[string]struct {
		stdin string
		args  []string
		code  int
		said  string
	}{
		"no such user":   {"a brand new password\n", []string{"reset-password", "bob"}, 1, "no account"},
		"short password": {"short\n", []string{"reset-password", "alice"}, 1, "at least"},
		"no username":    {"x\n", []string{"reset-password"}, 2, "usage"},
		"two usernames":  {"x\n", []string{"reset-password", "a", "b"}, 2, "usage"},
		"unknown verb":   {"", []string{"delete-everything"}, 2, "usage"},
		"no verb":        {"", nil, 2, "usage"},
	} {
		r := runAdmin(t, dbPath, tc.stdin, false, tc.args...)
		if r.code != tc.code || !strings.Contains(r.errOut.String(), tc.said) {
			t.Errorf("%s: exit %d stderr %q, want %d and %q", name, r.code, r.errOut.String(), tc.code, tc.said)
		}
		if strings.Contains(r.errOut.String(), "short\n") {
			t.Errorf("%s: the password was echoed", name)
		}
	}
}

func TestResetPasswordNeedsAValidEnvironment(t *testing.T) {
	r := &adminRun{}
	r.code = adminCommand([]string{"reset-password", "alice"}, adminIO{
		stdin:  strings.NewReader("a brand new password\n"),
		stdout: &r.out,
		stderr: &r.errOut,
		getenv: func(string) string { return "" }, // no MUSIC_DIR
	})
	if r.code != 2 || !strings.Contains(r.errOut.String(), "MUSIC_DIR") {
		t.Errorf("exit %d stderr %q, want 2 naming MUSIC_DIR", r.code, r.errOut.String())
	}
}

func TestOnlyARealTerminalCountsAsATerminal(t *testing.T) {
	devNull, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	defer devNull.Close()
	file, err := os.Open(writePasswordFile(t, "x"))
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	for name, f := range map[string]*os.File{"/dev/null": devNull, "a file": file} {
		if isTerminal(f) {
			t.Errorf("%s was taken for a terminal", name)
		}
	}
}
