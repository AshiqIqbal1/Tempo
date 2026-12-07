package main

import (
	"bytes"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func mfaLogger() (*slog.Logger, *bytes.Buffer) {
	var b bytes.Buffer
	return slog.New(slog.NewTextHandler(&b, nil)), &b
}

// cfgFor is a configuration for a database file, with a key if one is given.
func cfgFor(dbPath, key string) config.Config {
	return config.Config{DBPath: dbPath, MFAKey: config.Secret(key)}
}

// ---- AC-O2: fail closed at startup ----

func TestStartupRefusesWhenAnAccountIsEnrolledAndTheKeyIsGone(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleAdmin, true)
	logger, _ := mfaLogger()
	_, err := prepareMFA(cfgFor(w.dbPath, ""), w.d, logger) // the key was only ever supplied, and is not any more
	if err == nil {
		t.Fatal("the server would start with an enrolled account and no key: sign-in would skip the second step")
	}
	for _, want := range []string{"1 account", "TEMPO_MFA_KEY", "reset-mfa --all"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("the message does not mention %q: %v", want, err)
		}
	}
}

func TestStartupPassesWithTheKeyThatEnrolledThem(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleAdmin, true)
	logger, logs := mfaLogger()
	if _, err := prepareMFA(cfgFor(w.dbPath, testMFAKey), w.d, logger); err != nil {
		t.Errorf("err = %v", err)
	}
	if logs.Len() != 0 {
		t.Errorf("a normal start logged: %s", logs.String())
	}
}

func TestStartupPassesWithTheKeyFileInTheDataFolder(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleAdmin, true)
	// The key in the data folder next to the database is where a generated key lives.
	if err := os.WriteFile(filepath.Join(filepath.Dir(w.dbPath), mfa.KeyFileName), []byte(testMFAKey+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	logger, _ := mfaLogger()
	if _, err := prepareMFA(cfgFor(w.dbPath, ""), w.d, logger); err != nil {
		t.Errorf("err = %v", err)
	}
}

func TestStartupRefusesAWrongKeyEvenWhenOneExists(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleAdmin, true)
	logger, _ := mfaLogger()
	if _, err := prepareMFA(cfgFor(w.dbPath, strings.Repeat("b2", 32)), w.d, logger); err == nil {
		t.Error("the server would start with a key that cannot open the enrolment")
	}
}

func TestStartupRefusesACorruptKeyFile(t *testing.T) {
	w := newMFAWorld(t)
	keyFile := filepath.Join(filepath.Dir(w.dbPath), mfa.KeyFileName)
	if err := os.WriteFile(keyFile, []byte("not a key"), 0o600); err != nil {
		t.Fatal(err)
	}
	logger, _ := mfaLogger()
	_, err := prepareMFA(cfgFor(w.dbPath, ""), w.d, logger)
	if err == nil || !strings.Contains(err.Error(), keyFile) {
		t.Errorf("err = %v, want one that names the key file", err)
	}
}

// No behaviour change for any existing user: with nobody enrolled the check is
// silent, creates no file and needs no key.
func TestStartupChangesNothingWhenNobodyIsEnrolled(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "tempo.db")
	d, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	if _, err := d.CreateUser("alice", "hash", models.RoleAdmin, time.Now()); err != nil {
		t.Fatal(err)
	}
	before := dirNames(t, dir)
	logger, logs := mfaLogger()
	keys, err := prepareMFA(cfgFor(dbPath, ""), d, logger)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := keys.Ring(); !errors.Is(err, mfa.ErrNoKey) {
		t.Errorf("a key appeared out of nowhere: %v", err)
	}
	if after := dirNames(t, dir); strings.Join(after, ",") != strings.Join(before, ",") {
		t.Errorf("the data folder changed: %v -> %v", before, after)
	}
	if logs.Len() != 0 {
		t.Errorf("startup logged: %s", logs.String())
	}
}

func dirNames(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		// SQLite's own files come and go with open connections; the key file is what matters.
		if strings.HasPrefix(e.Name(), "tempo.db") {
			continue
		}
		names = append(names, e.Name())
	}
	return names
}

// ---- the real server process ----

// startMFAServer runs the real server as a child process (TestMain runs main when
// the variable is set) against a database file.
func startMFAServer(t *testing.T, dbPath string, extraEnv ...string) (cmd *exec.Cmd, logs *syncBuffer, exited chan error, port int) {
	t.Helper()
	port = freePort(t)
	cmd = exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), serverChildEnv+"=1", "MUSIC_DIR="+t.TempDir(), "DB_PATH="+dbPath,
		fmt.Sprintf("TEMPO_PORT=%d", port), "TEMPO_LOG_FORMAT=json", "TEMPO_SCAN_INTERVAL=off",
		"TEMPO_MFA_KEY=", "TEMPO_MFA_KEY_FILE=") // a developer's own environment must not leak in
	cmd.Env = append(cmd.Env, extraEnv...)
	logs = &syncBuffer{}
	cmd.Stderr = logs
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	exited = make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	t.Cleanup(func() { _ = cmd.Process.Kill() })
	return cmd, logs, exited, port
}

func waitHealthy(t *testing.T, port int, exited chan error, logs *syncBuffer) {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case err := <-exited:
			t.Fatalf("the server exited early: %v\n%s", err, logs.String())
		default:
		}
		resp, err := http.Get(fmt.Sprintf("http://127.0.0.1:%d/health", port))
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("the server did not become healthy\n%s", logs.String())
}

// AC-O2 end to end: the real binary, a database with an enrolled account, no
// key: it exits with an error, says what to do, and never listens.
func TestTheServerProcessRefusesToStartWithoutTheKeyOfAnEnrolledAccount(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	w := newMFAWorld(t)
	w.account("alice", models.RoleAdmin, true)
	w.close()

	_, logs, exited, port := startMFAServer(t, w.dbPath)
	select {
	case err := <-exited:
		var ee *exec.ExitError
		if !errors.As(err, &ee) || ee.ExitCode() == 0 {
			t.Errorf("the server exited with %v, want a non-zero status", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatalf("the server kept running without the key\n%s", logs.String())
	}
	out := logs.String()
	for _, want := range []string{"reset-mfa --all", "TEMPO_MFA_KEY"} {
		if !strings.Contains(out, want) {
			t.Errorf("the log does not say %q:\n%s", want, out)
		}
	}
	if strings.Contains(out, "server started") {
		t.Errorf("the server logged that it started:\n%s", out)
	}
	if resp, err := http.Get(fmt.Sprintf("http://127.0.0.1:%d/health", port)); err == nil {
		resp.Body.Close()
		t.Errorf("something answers on the server's port")
	}
	noSecrets(t, out)
}

// With the key it starts, and shuts down cleanly. Then the recovery path: the
// key is lost, reset-mfa --all clears the enrolments, and the server starts.
func TestTheServerProcessStartsWithTheKeyAndAfterAResetWithout(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	w.close()

	cmd, logs, exited, port := startMFAServer(t, w.dbPath, "TEMPO_MFA_KEY="+testMFAKey)
	waitHealthy(t, port, exited, logs)
	_ = cmd.Process.Signal(syscall.SIGTERM)
	if err := <-exited; err != nil {
		t.Errorf("the server did not stop cleanly: %v\n%s", err, logs.String())
	}
	noSecrets(t, logs.String(), alice)

	// Lost the key: the documented recovery.
	if r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--all", "--yes"); r.code != 0 {
		t.Fatalf("reset-mfa --all: exit %d: %s", r.code, r.errOut.String())
	}
	cmd, logs, exited, port = startMFAServer(t, w.dbPath)
	waitHealthy(t, port, exited, logs)
	_ = cmd.Process.Signal(syscall.SIGTERM)
	<-exited
}

// No behaviour change: a server nobody enrolled on starts as before and leaves
// no key file, no log line and no trace of two-step verification.
func TestTheServerProcessWithNobodyEnrolledWritesNoKeyFile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "tempo.db")
	cmd, logs, exited, port := startMFAServer(t, dbPath)
	waitHealthy(t, port, exited, logs)
	_ = cmd.Process.Signal(syscall.SIGTERM)
	if err := <-exited; err != nil {
		t.Errorf("the server did not stop cleanly: %v\n%s", err, logs.String())
	}
	if _, err := os.Stat(filepath.Join(dir, mfa.KeyFileName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a key file exists in the data folder (stat err %v)", err)
	}
	// The migration log line of a new database names migration 13, which is
	// expected; nothing else about two-step verification may be logged.
	for _, line := range strings.Split(logs.String(), "\n") {
		if strings.Contains(line, `"database: applied migration`) {
			continue
		}
		for _, word := range []string{"two-step", "TEMPO_MFA", mfa.KeyFileName, "key file"} {
			if strings.Contains(line, word) {
				t.Errorf("the log mentions %q although nobody uses two-step verification:\n%s", word, line)
			}
		}
	}
}

// A bad TEMPO_MFA_KEY stops the server at startup like any other bad setting.
func TestTheServerProcessRefusesABadMFAKeySetting(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	_, logs, exited, _ := startMFAServer(t, filepath.Join(t.TempDir(), "tempo.db"), "TEMPO_MFA_KEY=not-a-key-but-secret-looking")
	select {
	case err := <-exited:
		var ee *exec.ExitError
		if !errors.As(err, &ee) || ee.ExitCode() != 2 {
			t.Errorf("exit = %v, want status 2 like any invalid setting", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatalf("the server started with an invalid key\n%s", logs.String())
	}
	if !strings.Contains(logs.String(), "TEMPO_MFA_KEY") || strings.Contains(logs.String(), "not-a-key-but-secret-looking") {
		t.Errorf("log = %s", logs.String())
	}
}
