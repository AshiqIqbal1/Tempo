package main

import (
	"bytes"
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// fastHasher keeps these tests quick: the cost parameters are not what they
// test.
func fastHasher() *auth.Hasher {
	return auth.NewHasher(auth.Params{MemoryKiB: 8, Iterations: 1, Parallelism: 1}, 2)
}

func openDB(t *testing.T) *db.DB {
	t.Helper()
	d, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	return d
}

type logs struct {
	buf    bytes.Buffer
	logger *slog.Logger
}

func newLogs() *logs {
	l := &logs{}
	l.logger = slog.New(slog.NewJSONHandler(&l.buf, &slog.HandlerOptions{Level: slog.LevelDebug}))
	return l
}

// Criterion: a setup code is logged at startup.
// Criterion: a setup code is printed at startup. It goes to stderr, not the
// log, so it is still printed when TEMPO_LOG_LEVEL hides warnings.
func TestSetupCodeIsPrintedWhateverTheLogLevel(t *testing.T) {
	database := openDB(t)
	var logBuf, notice bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, &slog.HandlerOptions{Level: slog.LevelError}))
	code, err := prepareAccounts(context.Background(), database, fastHasher(), config.Config{}, logger, &notice, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if !regexp.MustCompile(`^[0-9A-Z]{5}(-[0-9A-Z]{5}){3}$`).MatchString(code) {
		t.Fatalf("setup code %q has the wrong shape", code)
	}
	if lines := strings.Split(strings.TrimSpace(notice.String()), "\n"); len(lines) != 1 || !strings.Contains(lines[0], code) {
		t.Errorf("stderr = %q, want one line that contains the setup code %q", notice.String(), code)
	}
	if strings.Contains(logBuf.String(), code) {
		t.Errorf("the setup code also went to the log:\n%s", logBuf.String())
	}
}

func TestEachStartMakesANewSetupCode(t *testing.T) {
	database := openDB(t)
	a, _ := prepareAccounts(context.Background(), database, fastHasher(), config.Config{}, newLogs().logger, io.Discard, time.Now())
	b, _ := prepareAccounts(context.Background(), database, fastHasher(), config.Config{}, newLogs().logger, io.Discard, time.Now())
	if a == "" || a == b {
		t.Errorf("codes %q and %q: want two different codes", a, b)
	}
}

func TestStartupWithAnAdminPrintsNoSetupCode(t *testing.T) {
	database, l := openDB(t), newLogs()
	var notice bytes.Buffer
	if _, err := database.CreateFirstAdmin("owner", "hash", time.Now()); err != nil {
		t.Fatal(err)
	}
	code, err := prepareAccounts(context.Background(), database, fastHasher(), config.Config{}, l.logger, &notice, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if code != "" || notice.Len() != 0 {
		t.Errorf("code %q, stderr %q: an existing admin must leave no setup code", code, notice.String())
	}
}

func writePasswordFile(t *testing.T, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "admin-password")
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestStartupCreatesTheAdminFromTheEnvironmentAndSkipsTheSetupCode(t *testing.T) {
	database, l := openDB(t), newLogs()
	file := writePasswordFile(t, "correct horse battery\n")
	cfg := config.Config{AdminUser: "owner", AdminPasswordFile: file}

	code, err := prepareAccounts(context.Background(), database, fastHasher(), cfg, l.logger, io.Discard, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if code != "" {
		t.Errorf("setup code %q was made although the admin was created", code)
	}
	user, hash, err := database.GetUserCredentials("owner")
	if err != nil || user.Role != "admin" {
		t.Fatalf("admin not created: %+v, %v", user, err)
	}
	if ok, _, err := fastHasher().Verify(context.Background(), hash, "correct horse battery"); err != nil || !ok {
		t.Errorf("stored hash does not verify the password (ok %v, err %v)", ok, err)
	}
	if strings.Contains(l.buf.String(), "correct horse battery") {
		t.Errorf("the password was logged:\n%s", l.buf.String())
	}
}

func TestStartupDoesNotNeedThePasswordFileOnceAnAdminExists(t *testing.T) {
	database := openDB(t)
	file := writePasswordFile(t, "correct horse battery")
	cfg := config.Config{AdminUser: "owner", AdminPasswordFile: file}
	if _, err := prepareAccounts(context.Background(), database, fastHasher(), cfg, newLogs().logger, io.Discard, time.Now()); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if _, err := prepareAccounts(context.Background(), database, fastHasher(), cfg, newLogs().logger, io.Discard, time.Now()); err != nil {
		t.Errorf("restart after the secret was removed: %v", err)
	}
}

func TestStartupFailsClearlyWhenTheAdminPasswordIsUnusable(t *testing.T) {
	for name, cfg := range map[string]config.Config{
		"missing file": {AdminUser: "owner", AdminPasswordFile: filepath.Join(t.TempDir(), "nope")},
		"short":        {AdminUser: "owner", AdminPasswordFile: writePasswordFile(t, "short")},
	} {
		database := openDB(t)
		_, err := prepareAccounts(context.Background(), database, fastHasher(), cfg, newLogs().logger, io.Discard, time.Now())
		if err == nil || !strings.Contains(err.Error(), "TEMPO_ADMIN_PASSWORD_FILE") {
			t.Errorf("%s: error = %v, want one that names TEMPO_ADMIN_PASSWORD_FILE", name, err)
		}
		if has, _ := database.HasAdmin(); has {
			t.Errorf("%s: an admin was created", name)
		}
	}
}

// Option OQ5: plain HTTP is allowed, with a warning.
func TestPlainHTTPWarningNamesTheRemedy(t *testing.T) {
	l := newLogs()
	warnPlainHTTP(l.logger, "[::]:8081")
	out := l.buf.String()
	for _, want := range []string{`"level":"WARN"`, "plain HTTP", "HTTPS", "tailscale serve"} {
		if !strings.Contains(out, want) {
			t.Errorf("warning lacks %q:\n%s", want, out)
		}
	}
}
