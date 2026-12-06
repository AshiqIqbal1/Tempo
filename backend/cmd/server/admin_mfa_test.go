package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// A real, supplied key for the tests that need to enrol someone.
var testMFAKey = strings.Repeat("a1", 32)

// enrolled is an account that has two-step verification on, with the secrets the
// tests must never see in the CLI's output.
type enrolled struct {
	user    models.User
	token   string
	secret  []byte
	backups []string
}

// mfaWorld is a database file with a few accounts, some of them enrolled.
type mfaWorld struct {
	t      *testing.T
	dbPath string
	d      *db.DB
	ring   *mfa.Keyring
	now    time.Time
}

func newMFAWorld(t *testing.T) *mfaWorld {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "tempo.db")
	d, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	keys, err := mfa.NewKeys(mfa.KeysOptions{Supplied: testMFAKey, Dir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	ring, _ := keys.Ring()
	return &mfaWorld{t: t, dbPath: dbPath, d: d, ring: ring, now: time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)}
}

// close releases the database so that the CLI can open the file.
func (w *mfaWorld) close() { w.t.Helper(); _ = w.d.Close() }

func (w *mfaWorld) account(name, role string, enrol bool) enrolled {
	w.t.Helper()
	hash, err := auth.NewDefaultHasher().Hash(context.Background(), "password for "+name)
	if err != nil {
		w.t.Fatal(err)
	}
	u, err := w.d.CreateUser(name, hash, role, w.now)
	if err != nil {
		w.t.Fatal(err)
	}
	token, tokenHash, _ := auth.NewToken()
	if err := w.d.CreateSession(db.NewSession{TokenHash: tokenHash, UserID: u.ID, CreatedAt: w.now, ExpiresAt: w.now.Add(time.Hour)}); err != nil {
		w.t.Fatal(err)
	}
	e := enrolled{user: u, token: token}
	if !enrol {
		return e
	}
	e.secret, _ = totp.NewSecret()
	sealed, keyID, err := w.ring.Seal(u.ID, e.secret)
	if err != nil {
		w.t.Fatal(err)
	}
	if err := w.d.StartMFAEnrollment(u.ID, sealed, keyID, w.now); err != nil {
		w.t.Fatal(err)
	}
	codes, hashes, _ := mfa.NewBackupCodes()
	e.backups = codes
	code, _ := mfa.ParseCode(totp.CodeAt(e.secret, w.now))
	if err := w.d.ConfirmMFAEnrollment(u.ID, code, hashes, w.now, w.ring, tokenHash); err != nil {
		w.t.Fatal(err)
	}
	return e
}

func (w *mfaWorld) sessionAlive(e enrolled) bool {
	_, _, err := w.d.GetSession(auth.HashToken(e.token), w.now)
	return err == nil
}

func (w *mfaWorld) status(e enrolled) db.MFAStatus {
	st, err := w.d.GetMFAStatus(e.user.ID, w.now)
	if err != nil {
		w.t.Fatal(err)
	}
	return st
}

// reopen opens the file again after the CLI has run.
func (w *mfaWorld) reopen() {
	w.t.Helper()
	d, err := db.New(w.dbPath)
	if err != nil {
		w.t.Fatal(err)
	}
	w.t.Cleanup(func() { d.Close() })
	w.d = d
}

// noSecrets fails the test if the output carries anything the CLI must not print.
func noSecrets(t *testing.T, output string, accounts ...enrolled) {
	t.Helper()
	leaks := []string{testMFAKey, base64.StdEncoding.EncodeToString([]byte(testMFAKey)), "otpauth://"}
	for _, a := range accounts {
		if a.secret != nil {
			leaks = append(leaks, string(a.secret), totp.EncodeSecret(a.secret), hex.EncodeToString(a.secret))
		}
		for _, b := range a.backups {
			leaks = append(leaks, b, strings.ReplaceAll(b, "-", ""))
		}
	}
	for _, l := range leaks {
		if l != "" && strings.Contains(output, l) {
			t.Errorf("the output contains a secret: %q", l)
		}
	}
}

// AC-D5: an admin who lost the authenticator and the backup codes is let back in
// from the server's shell: MFA is off and every session of that account ends.
func TestResetMFAForOneAccountTurnsItOffAndEndsItsSessions(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	bob := w.account("bob", models.RoleUser, true)
	w.close()

	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if !strings.Contains(r.out.String(), "alice") || !strings.Contains(r.out.String(), "session") {
		t.Errorf("stdout = %q, want it to say what happened to alice", r.out.String())
	}
	noSecrets(t, r.out.String()+r.errOut.String(), alice, bob)

	w.reopen()
	if st := w.status(alice); st != (db.MFAStatus{}) {
		t.Errorf("alice's status = %+v, want the zero status", st)
	}
	if w.sessionAlive(alice) {
		t.Errorf("alice's session survived the reset")
	}
	if st := w.status(bob); !st.Enabled || st.BackupCodesRemaining != 10 || !w.sessionAlive(bob) {
		t.Errorf("bob was touched by alice's reset: %+v", st)
	}
	// She signs in with the password alone again: the account, password and role are as they were.
	u, hash, err := w.d.GetUserCredentials("alice")
	if err != nil || u.Role != models.RoleAdmin || u.Disabled {
		t.Fatalf("alice = %+v, %v", u, err)
	}
	if ok, _, _ := auth.NewDefaultHasher().Verify(context.Background(), hash, "password for alice"); !ok {
		t.Errorf("alice's password no longer works after reset-mfa")
	}
}

func TestResetMFAIsCaseInsensitiveLikeSignIn(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("Alice", models.RoleUser, true)
	w.close()
	if r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "ALICE"); r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	if w.status(alice).Enabled {
		t.Errorf("MFA is still on")
	}
}

func TestResetMFAOfAPendingEnrolmentClearsIt(t *testing.T) {
	w := newMFAWorld(t)
	a := w.account("alice", models.RoleUser, false)
	secret, _ := totp.NewSecret()
	sealed, keyID, _ := w.ring.Seal(a.user.ID, secret)
	if err := w.d.StartMFAEnrollment(a.user.ID, sealed, keyID, w.now); err != nil {
		t.Fatal(err)
	}
	w.close()
	if r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "alice"); r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	if w.status(a).Pending {
		t.Errorf("the pending enrolment is still there")
	}
}

func TestResetMFAOfAnAccountWithoutMFAChangesNothing(t *testing.T) {
	w := newMFAWorld(t)
	carol := w.account("carol", models.RoleUser, false)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "carol")
	if r.code != 0 || !strings.Contains(r.out.String(), "no two-step verification") || !strings.Contains(r.out.String(), "Nothing was changed") {
		t.Errorf("exit %d stdout %q stderr %q", r.code, r.out.String(), r.errOut.String())
	}
	w.reopen()
	if !w.sessionAlive(carol) {
		t.Errorf("the session of an account without MFA was ended")
	}
}

func TestResetMFAForAnUnknownAccountFails(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleUser, true)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "nobody")
	if r.code != 1 || !strings.Contains(r.errOut.String(), `no account named "nobody"`) {
		t.Errorf("exit %d stderr %q, want 1 and a clear message", r.code, r.errOut.String())
	}
}

// The recovery for a lost key: clear every enrolment, end only those sessions.
func TestResetMFAAllClearsEveryEnrolmentAndEndsOnlyTheirSessions(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	bob := w.account("bob", models.RoleUser, true)
	carol := w.account("carol", models.RoleUser, false)
	w.close()

	// Nothing here supplies the key the accounts were set up with: it is lost.
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--all", "--yes")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if !strings.Contains(r.out.String(), "2 accounts") {
		t.Errorf("stdout = %q, want the number of accounts reset", r.out.String())
	}
	noSecrets(t, r.out.String()+r.errOut.String(), alice, bob)
	w.reopen()
	for _, a := range []enrolled{alice, bob} {
		if w.status(a).Enabled || w.sessionAlive(a) {
			t.Errorf("%s: MFA still on or session alive", a.user.Username)
		}
	}
	if !w.sessionAlive(carol) {
		t.Errorf("carol never had MFA and her session was ended")
	}
}

func TestResetMFAAllWhenNobodyIsEnrolled(t *testing.T) {
	w := newMFAWorld(t)
	carol := w.account("carol", models.RoleUser, false)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--all")
	if r.code != 0 || !strings.Contains(r.out.String(), "Nothing was changed") {
		t.Errorf("exit %d stdout %q", r.code, r.out.String())
	}
	w.reopen()
	if !w.sessionAlive(carol) {
		t.Errorf("a session was ended although nothing was reset")
	}
}

// The recovery for a lost key must work with the key gone: the key variables
// are not even read, so a TEMPO_MFA_KEY_FILE that points at a deleted file, which
// is exactly the situation, does not stop it.
func TestResetMFADoesNotNeedTheKeyAndIgnoresABrokenKeySetting(t *testing.T) {
	for name, extra := range map[string]map[string]string{
		"key file that is gone": {"TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"},
		"key that is garbage":   {"TEMPO_MFA_KEY": "garbage"},
		"both set":              {"TEMPO_MFA_KEY": "garbage", "TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"},
		"no key at all":         {},
	} {
		t.Run(name, func(t *testing.T) {
			w := newMFAWorld(t)
			alice := w.account("alice", models.RoleUser, true)
			w.close()
			vars := map[string]string{"MUSIC_DIR": t.TempDir(), "DB_PATH": w.dbPath}
			for k, v := range extra {
				vars[k] = v
			}
			r := &adminRun{}
			r.code = adminCommand([]string{"reset-mfa", "--all", "--yes"}, adminIO{
				stdin: strings.NewReader(""), stdout: &r.out, stderr: &r.errOut,
				getenv: func(k string) string { return vars[k] },
			})
			if r.code != 0 {
				t.Fatalf("exit %d: %s", r.code, r.errOut.String())
			}
			w.reopen()
			if w.status(alice).Enabled {
				t.Errorf("MFA is still on")
			}
		})
	}
}

func TestResetMFAUsageErrors(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleUser, true)
	w.close()
	for name, args := range map[string][]string{
		"no name":                  {"reset-mfa"},
		"two names":                {"reset-mfa", "alice", "bob"},
		"all with a name":          {"reset-mfa", "--all", "alice"},
		"an unknown flag":          {"reset-mfa", "--everyone"},
		"a password file flag":     {"reset-mfa", "--password-file", "x", "alice"},
		"a blank name":             {"reset-mfa", "  "},
		"the verb with a typo":     {"reset-mf", "alice"},
		"the verb in upper case":   {"RESET-MFA", "alice"},
		"another verb of the sort": {"disable-mfa", "alice"},
		"yes without all":          {"reset-mfa", "--yes", "alice"},
		"force without all":        {"reset-mfa", "--force", "alice"},
		"all with unlock":          {"reset-mfa", "--all", "--unlock"},
		"unlock with all and name": {"reset-mfa", "--unlock", "--all", "alice"},
		"unlock with yes":          {"reset-mfa", "--unlock", "--yes", "alice"},
		"unlock with force":        {"reset-mfa", "--unlock", "--force", "alice"},
		"unlock without a name":    {"reset-mfa", "--unlock"},
		"unlock with two names":    {"reset-mfa", "--unlock", "alice", "bob"},
		"unlock with a blank name": {"reset-mfa", "--unlock", "  "},
	} {
		r := runAdmin(t, w.dbPath, "", false, args...)
		if r.code != 2 {
			t.Errorf("%s: exit %d, want 2 (stderr %q)", name, r.code, r.errOut.String())
		}
		if r.code == 2 && !strings.Contains(r.errOut.String(), "usage") {
			t.Errorf("%s: stderr %q does not show the usage", name, r.errOut.String())
		}
	}
	w.reopen()
	if st := w.status(enrolled{user: models.User{ID: 1}}); !st.Enabled {
		t.Errorf("a usage error reset someone's MFA")
	}
}

func TestResetMFAHelpPrintsUsageAndSucceeds(t *testing.T) {
	r := runAdmin(t, filepath.Join(t.TempDir(), "tempo.db"), "", false, "reset-mfa", "-h")
	if r.code != 0 || !strings.Contains(r.errOut.String(), "reset-mfa") {
		t.Errorf("exit %d stderr %q", r.code, r.errOut.String())
	}
}

func TestTheAdminUsageNamesBothCommands(t *testing.T) {
	r := runAdmin(t, filepath.Join(t.TempDir(), "tempo.db"), "", false)
	for _, want := range []string{"reset-password", "reset-mfa", "--all", "--yes", "--force", "--unlock", "USERNAME"} {
		if r.code != 2 || !strings.Contains(r.errOut.String(), want) {
			t.Errorf("exit %d: the usage does not mention %q:\n%s", r.code, want, r.errOut.String())
		}
	}
}

func TestResetMFANeedsAValidEnvironment(t *testing.T) {
	r := &adminRun{}
	r.code = adminCommand([]string{"reset-mfa", "alice"}, adminIO{
		stdin: strings.NewReader(""), stdout: &r.out, stderr: &r.errOut,
		getenv: func(string) string { return "" }, // no MUSIC_DIR
	})
	if r.code != 2 || !strings.Contains(r.errOut.String(), "MUSIC_DIR") {
		t.Errorf("exit %d stderr %q, want 2 naming MUSIC_DIR", r.code, r.errOut.String())
	}
}

// AC-D6: a password reset is never an MFA bypass. The account keeps its second
// step, so the new password alone still does not open it.
func TestResetPasswordLeavesMFAOn(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	w.close()
	r := runAdmin(t, w.dbPath, "a brand new password\n", false, "reset-password", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	if st := w.status(alice); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status after a password reset = %+v, want MFA untouched", st)
	}
	if w.sessionAlive(alice) {
		t.Errorf("a password reset must still end the sessions")
	}
	// The backup codes still work.
	code, _ := mfa.ParseCode(alice.backups[0])
	if _, err := w.d.VerifyMFA(alice.user.ID, code, w.now, w.ring); err != nil {
		t.Errorf("a backup code after a password reset: %v", err)
	}
}

// A password reset needs no key, and it worked before the key settings existed:
// a bad TEMPO_MFA_KEY or a TEMPO_MFA_KEY_FILE that points at a deleted file must
// not stop an operator who is locked out from getting back in.
func TestResetPasswordIgnoresABrokenKeySetting(t *testing.T) {
	for name, extra := range map[string]map[string]string{
		"key file that is gone": {"TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"},
		"key that is garbage":   {"TEMPO_MFA_KEY": "garbage"},
		"both set":              {"TEMPO_MFA_KEY": "garbage", "TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"},
	} {
		t.Run(name, func(t *testing.T) {
			w := newMFAWorld(t)
			alice := w.account("alice", models.RoleAdmin, true)
			w.close()
			vars := map[string]string{"MUSIC_DIR": t.TempDir(), "DB_PATH": w.dbPath}
			for k, v := range extra {
				vars[k] = v
			}
			r := &adminRun{}
			r.code = adminCommand([]string{"reset-password", "alice"}, adminIO{
				stdin: strings.NewReader("a brand new password\n"), stdout: &r.out, stderr: &r.errOut,
				getenv: func(k string) string { return vars[k] },
			})
			if r.code != 0 {
				t.Fatalf("exit %d: %s", r.code, r.errOut.String())
			}
			w.reopen()
			if !w.status(alice).Enabled {
				t.Errorf("a password reset must leave two-step verification on")
			}
		})
	}
}

// The new password goes in on standard input, as before: reading the verb did
// not change how reset-password gets it.
func TestResetPasswordStillReadsStandardInputAfterTheVerbSplit(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleUser, false)
	w.close()
	r := runAdmin(t, w.dbPath, "another new password\n", false, "reset-password", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if !bytes.Contains(r.out.Bytes(), []byte("Password changed for alice")) {
		t.Errorf("stdout = %q", r.out.String())
	}
}

// ---- reset-mfa --all asks before it deletes (SF-1) ----

// runAdminWith is runAdmin with more settings in the environment, such as the
// key an operator supplied.
func runAdminWith(t *testing.T, dbPath, stdin string, tty bool, extra map[string]string, args ...string) *adminRun {
	t.Helper()
	vars := map[string]string{"MUSIC_DIR": t.TempDir(), "DB_PATH": dbPath}
	for k, v := range extra {
		vars[k] = v
	}
	r := &adminRun{}
	r.code = adminCommand(args, adminIO{
		stdin: strings.NewReader(stdin), stdinIsTTY: tty, stdout: &r.out, stderr: &r.errOut,
		getenv: func(k string) string { return vars[k] },
	})
	return r
}

// stillEnrolled fails the test unless every account still has two-step
// verification, its ten backup codes and its session: nothing was reset.
func (w *mfaWorld) stillEnrolled(accounts ...enrolled) {
	w.t.Helper()
	for _, a := range accounts {
		if st := w.status(a); !st.Enabled || st.BackupCodesRemaining != 10 {
			w.t.Errorf("%s: status = %+v, want two-step verification untouched", a.user.Username, st)
		}
		if !w.sessionAlive(a) {
			w.t.Errorf("%s: the session was ended", a.user.Username)
		}
	}
}

// enrolledWorld is a database with two accounts that have two-step
// verification on, closed so that the CLI can open it.
func enrolledWorld(t *testing.T) (w *mfaWorld, alice, bob enrolled) {
	t.Helper()
	w = newMFAWorld(t)
	alice = w.account("alice", models.RoleAdmin, true)
	bob = w.account("bob", models.RoleUser, true)
	w.close()
	return w, alice, bob
}

// Nobody can answer a question in a script, so without --yes it refuses, after
// saying how many accounts it would have reset, and changes nothing.
func TestResetMFAAllRefusesWithoutYesWhenItCannotAsk(t *testing.T) {
	w, alice, bob := enrolledWorld(t)
	r := runAdmin(t, w.dbPath, "yes\n", false, "reset-mfa", "--all") // the "yes" on stdin is not an answer
	if r.code != 2 {
		t.Errorf("exit %d, want 2", r.code)
	}
	if !strings.Contains(r.errOut.String(), "--yes") {
		t.Errorf("stderr = %q, want it to say to pass --yes", r.errOut.String())
	}
	if !strings.Contains(r.out.String(), "2 accounts") {
		t.Errorf("stdout = %q, want the number of accounts it would reset", r.out.String())
	}
	noSecrets(t, r.out.String()+r.errOut.String(), alice, bob)
	w.reopen()
	w.stillEnrolled(alice, bob)
}

func TestResetMFAAllAsksOnATerminalAndGoesAheadOnYes(t *testing.T) {
	for _, answer := range []string{"yes\n", "YES\n", " Yes \r\n"} {
		w, alice, bob := enrolledWorld(t)
		r := runAdmin(t, w.dbPath, answer, true, "reset-mfa", "--all")
		if r.code != 0 {
			t.Fatalf("answer %q: exit %d: %s", answer, r.code, r.errOut.String())
		}
		out := r.out.String()
		for _, want := range []string{"2 accounts", "Type yes to continue: ", "Passwords are not changed"} {
			if !strings.Contains(out, want) {
				t.Errorf("answer %q: stdout does not say %q:\n%s", answer, want, out)
			}
		}
		// The number of accounts and the question come before the work.
		if strings.Index(out, "2 accounts") > strings.Index(out, "Type yes to continue: ") {
			t.Errorf("the question came before the count:\n%s", out)
		}
		noSecrets(t, out+r.errOut.String(), alice, bob)
		w.reopen()
		for _, a := range []enrolled{alice, bob} {
			if w.status(a).Enabled || w.sessionAlive(a) {
				t.Errorf("answer %q: %s was not reset", answer, a.user.Username)
			}
		}
	}
}

func TestResetMFAAllStopsOnAnyAnswerButYes(t *testing.T) {
	for name, answer := range map[string]string{
		"y":                 "y\n",
		"no":                "no\n",
		"empty line":        "\n",
		"no input":          "",
		"yes please":        "yes please\n",
		"yes then more":     "yesyes\n",
		"unicode lookalike": "уes\n", // a Cyrillic u
	} {
		t.Run(name, func(t *testing.T) {
			w, alice, bob := enrolledWorld(t)
			r := runAdmin(t, w.dbPath, answer, true, "reset-mfa", "--all")
			if r.code != 1 {
				t.Errorf("exit %d, want 1", r.code)
			}
			if !strings.Contains(r.out.String(), "Nothing was changed") {
				t.Errorf("stdout = %q, want it to say nothing was changed", r.out.String())
			}
			if !strings.Contains(r.out.String(), "2 accounts") || !strings.Contains(r.out.String(), "Type yes to continue: ") {
				t.Errorf("stdout = %q, want the count and the question before the stop", r.out.String())
			}
			w.reopen()
			w.stillEnrolled(alice, bob)
		})
	}
}

// The key is what the command exists for. When the key the server is given still
// opens every enrolment, it is not lost, and wiping them would be a mistake.
func TestResetMFAAllRefusesWhenTheConfiguredKeyOpensEveryEnrolment(t *testing.T) {
	keyFileAt := func(t *testing.T, path string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(testMFAKey+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for name, setup := range map[string]func(t *testing.T, dbPath string) map[string]string{
		"supplied in TEMPO_MFA_KEY": func(t *testing.T, dbPath string) map[string]string {
			return map[string]string{"TEMPO_MFA_KEY": testMFAKey}
		},
		"supplied in TEMPO_MFA_KEY_FILE": func(t *testing.T, dbPath string) map[string]string {
			p := filepath.Join(t.TempDir(), "key")
			keyFileAt(t, p)
			return map[string]string{"TEMPO_MFA_KEY_FILE": p}
		},
		"the key file in the data folder": func(t *testing.T, dbPath string) map[string]string {
			keyFileAt(t, filepath.Join(filepath.Dir(dbPath), mfa.KeyFileName))
			return nil
		},
	} {
		t.Run(name, func(t *testing.T) {
			w, alice, bob := enrolledWorld(t)
			env := setup(t, w.dbPath)
			// Even with --yes and a terminal that says yes.
			for _, r := range []*adminRun{
				runAdminWith(t, w.dbPath, "", false, env, "reset-mfa", "--all", "--yes"),
				runAdminWith(t, w.dbPath, "yes\n", true, env, "reset-mfa", "--all"),
			} {
				if r.code != 1 {
					t.Errorf("exit %d, want 1", r.code)
				}
				msg := r.errOut.String()
				for _, want := range []string{"--force", "opens every"} {
					if !strings.Contains(msg, want) {
						t.Errorf("stderr does not say %q:\n%s", want, msg)
					}
				}
				if !strings.Contains(r.out.String(), "2 accounts") {
					t.Errorf("stdout = %q, want the count before the refusal", r.out.String())
				}
				if strings.Contains(r.out.String(), "Type yes") {
					t.Errorf("it asked a question it was going to refuse anyway:\n%s", r.out.String())
				}
				noSecrets(t, r.out.String()+msg, alice, bob)
			}
			w.reopen()
			w.stillEnrolled(alice, bob)
			// Checking the key creates nothing.
			if _, err := os.Stat(filepath.Join(filepath.Dir(w.dbPath), mfa.KeyFileName)); name != "the key file in the data folder" && err == nil {
				t.Errorf("the command made a key file")
			}
		})
	}
}

func TestResetMFAAllForceGoesAheadWhenTheKeyWorks(t *testing.T) {
	env := map[string]string{"TEMPO_MFA_KEY": testMFAKey}

	w, alice, bob := enrolledWorld(t)
	r := runAdminWith(t, w.dbPath, "", false, env, "reset-mfa", "--all", "--yes", "--force")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	noSecrets(t, r.out.String()+r.errOut.String(), alice, bob)
	w.reopen()
	for _, a := range []enrolled{alice, bob} {
		if w.status(a).Enabled || w.sessionAlive(a) {
			t.Errorf("%s was not reset", a.user.Username)
		}
	}

	// --force does not skip the question: it is the key check it overrides.
	w, alice, bob = enrolledWorld(t)
	r = runAdminWith(t, w.dbPath, "", false, env, "reset-mfa", "--all", "--force")
	if r.code != 2 || !strings.Contains(r.errOut.String(), "--yes") {
		t.Errorf("--force alone in a script: exit %d stderr %q, want 2 asking for --yes", r.code, r.errOut.String())
	}
	w.reopen()
	w.stillEnrolled(alice, bob)

	w, alice, bob = enrolledWorld(t)
	r = runAdminWith(t, w.dbPath, "no\n", true, env, "reset-mfa", "--all", "--force")
	if r.code != 1 {
		t.Errorf("--force with the answer no: exit %d, want 1", r.code)
	}
	w.reopen()
	w.stillEnrolled(alice, bob)

	w, alice, _ = enrolledWorld(t)
	if r = runAdminWith(t, w.dbPath, "yes\n", true, env, "reset-mfa", "--all", "--force"); r.code != 0 {
		t.Errorf("--force with the answer yes: exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	if w.status(alice).Enabled {
		t.Errorf("alice was not reset")
	}
}

// A key that is wrong, unreadable or missing is a lost key, and then the reset is
// what the operator needs, with --yes alone.
func TestResetMFAAllCountsABrokenOrWrongKeyAsLost(t *testing.T) {
	garbageFile := func(t *testing.T) string {
		p := filepath.Join(t.TempDir(), "key")
		if err := os.WriteFile(p, []byte("not a key"), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	for name, env := range map[string]func(t *testing.T) map[string]string{
		"a different key supplied": func(t *testing.T) map[string]string {
			return map[string]string{"TEMPO_MFA_KEY": strings.Repeat("b2", 32)}
		},
		"a key that is not a key": func(t *testing.T) map[string]string { return map[string]string{"TEMPO_MFA_KEY": "garbage"} },
		"a key file that is gone": func(t *testing.T) map[string]string {
			return map[string]string{"TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"}
		},
		"a key file that is garbage": func(t *testing.T) map[string]string { return map[string]string{"TEMPO_MFA_KEY_FILE": garbageFile(t)} },
		"nothing configured":         func(t *testing.T) map[string]string { return nil },
	} {
		t.Run(name, func(t *testing.T) {
			w, alice, bob := enrolledWorld(t)
			r := runAdminWith(t, w.dbPath, "", false, env(t), "reset-mfa", "--all", "--yes")
			if r.code != 0 {
				t.Fatalf("exit %d: %s", r.code, r.errOut.String())
			}
			w.reopen()
			for _, a := range []enrolled{alice, bob} {
				if w.status(a).Enabled {
					t.Errorf("%s was not reset", a.user.Username)
				}
			}
		})
	}
}

// A different key in the data folder than the one that enrolled people is lost
// too, even when a good key is supplied for new setups only after it.
func TestResetMFAAllCountsADataFolderKeyOfAnotherSetupAsLost(t *testing.T) {
	w, alice, bob := enrolledWorld(t)
	other := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("\x07", 32)))
	if err := os.WriteFile(filepath.Join(filepath.Dir(w.dbPath), mfa.KeyFileName), []byte(other+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--all", "--yes")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	for _, a := range []enrolled{alice, bob} {
		if w.status(a).Enabled {
			t.Errorf("%s was not reset", a.user.Username)
		}
	}
}

// Only a setup that is not finished enforces nothing, and needs no key, so a
// key that "works" is no reason to refuse to clear it.
func TestResetMFAAllWithOnlyHalfFinishedSetupsIgnoresTheKeyCheck(t *testing.T) {
	w := newMFAWorld(t)
	a := w.account("alice", models.RoleUser, false)
	secret, _ := totp.NewSecret()
	sealed, keyID, _ := w.ring.Seal(a.user.ID, secret)
	if err := w.d.StartMFAEnrollment(a.user.ID, sealed, keyID, w.now); err != nil {
		t.Fatal(err)
	}
	w.close()
	r := runAdminWith(t, w.dbPath, "", false, map[string]string{"TEMPO_MFA_KEY": testMFAKey}, "reset-mfa", "--all", "--yes")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if !strings.Contains(r.out.String(), "1 account") {
		t.Errorf("stdout = %q, want the count of 1 account", r.out.String())
	}
	w.reopen()
	if w.status(a).Pending {
		t.Errorf("the half-finished setup is still there")
	}
}

// With nobody set up there is nothing to ask about, and nothing happens.
func TestResetMFAAllWithNobodyAsksNothing(t *testing.T) {
	w := newMFAWorld(t)
	w.account("carol", models.RoleUser, false)
	w.close()
	r := runAdmin(t, w.dbPath, "", true, "reset-mfa", "--all")
	if r.code != 0 || strings.Contains(r.out.String(), "Type yes") || !strings.Contains(r.out.String(), "Nothing was changed") {
		t.Errorf("exit %d stdout %q, want no question and nothing changed", r.code, r.out.String())
	}
}

// ---- reset-mfa --unlock (SF-2) ----

// wrongCode is a six digit code that matches none of the steps the server accepts.
func wrongCode(secret []byte, now time.Time) db.MFACode {
	cur := totp.Step(now)
	valid := map[string]bool{}
	for s := cur - 2; s <= cur+2; s++ {
		valid[totp.Code(secret, s)] = true
	}
	for i := 0; i < 1000; i++ {
		if c := fmt.Sprintf("%06d", i); !valid[c] {
			return db.MFACode{TOTP: c}
		}
	}
	panic("no wrong code")
}

// lock makes enough wrong guesses to lock the account, as someone who has the
// password and not the authenticator would.
func (w *mfaWorld) lock(a enrolled) {
	w.t.Helper()
	for i := 0; i < db.MFAMaxFailures; i++ {
		if _, err := w.d.VerifyMFA(a.user.ID, wrongCode(a.secret, w.now), w.now, w.ring); !errors.Is(err, db.ErrMFAInvalidCode) {
			w.t.Fatalf("wrong code %d: %v", i+1, err)
		}
	}
	if st := w.status(a); st.LockedUntil.IsZero() {
		w.t.Fatalf("the account is not locked after %d wrong codes", db.MFAMaxFailures)
	}
}

func TestUnlockClearsTheLockAndNothingElse(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	bob := w.account("bob", models.RoleUser, true)
	w.lock(alice)
	w.lock(bob)
	// While locked even the right code is refused.
	later := w.now.Add(time.Duration(totp.Period) * time.Second)
	right := db.MFACode{TOTP: totp.CodeAt(alice.secret, later)}
	if _, err := w.d.VerifyMFA(alice.user.ID, right, later, w.ring); !errors.Is(err, db.ErrMFALocked) {
		t.Fatalf("a right code while locked: %v, want a lock", err)
	}
	w.close()

	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--unlock", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	out := r.out.String()
	for _, want := range []string{"alice", "lock on alice was cleared", "not touched", "tempo admin reset-password alice", "someone has"} {
		if !strings.Contains(out, want) {
			t.Errorf("stdout does not say %q:\n%s", want, out)
		}
	}
	noSecrets(t, out+r.errOut.String(), alice, bob)

	w.reopen()
	if st := w.status(alice); !st.Enabled || st.BackupCodesRemaining != 10 || !st.LockedUntil.IsZero() {
		t.Errorf("alice's status = %+v, want enabled, ten backup codes, not locked", st)
	}
	if !w.sessionAlive(alice) {
		t.Errorf("the unlock ended alice's session")
	}
	// Bob was locked too, and is still locked: the unlock is for one account.
	if st := w.status(bob); st.LockedUntil.IsZero() {
		t.Errorf("bob's lock was cleared by alice's unlock")
	}
	// She can sign in with a code again, and her backup codes still work.
	if _, err := w.d.VerifyMFA(alice.user.ID, right, later, w.ring); err != nil {
		t.Errorf("the right code after the unlock: %v", err)
	}
	backup, _ := mfa.ParseCode(alice.backups[0])
	if _, err := w.d.VerifyMFA(alice.user.ID, backup, later, w.ring); err != nil {
		t.Errorf("a backup code after the unlock: %v", err)
	}
}

// The password is never touched, and the unlock needs no key, like the resets.
func TestUnlockLeavesThePasswordAloneAndIgnoresABrokenKeySetting(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleAdmin, true)
	w.lock(alice)
	w.close()
	r := runAdminWith(t, w.dbPath, "", false, map[string]string{"TEMPO_MFA_KEY": "garbage", "TEMPO_MFA_KEY_FILE": "/definitely/not/here/mfa.key"},
		"reset-mfa", "--unlock", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	_, hash, err := w.d.GetUserCredentials("alice")
	if err != nil {
		t.Fatal(err)
	}
	if ok, _, _ := auth.NewDefaultHasher().Verify(context.Background(), hash, "password for alice"); !ok {
		t.Errorf("the unlock changed alice's password")
	}
	if !w.status(alice).LockedUntil.IsZero() {
		t.Errorf("the lock is still there")
	}
}

func TestUnlockForAnUnknownAccountFails(t *testing.T) {
	w := newMFAWorld(t)
	w.account("alice", models.RoleUser, true)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--unlock", "nobody")
	if r.code != 1 || !strings.Contains(r.errOut.String(), `no account named "nobody"`) {
		t.Errorf("exit %d stderr %q, want 1 and a clear message", r.code, r.errOut.String())
	}
}

func TestUnlockOfAnAccountWithoutMFAChangesNothing(t *testing.T) {
	w := newMFAWorld(t)
	carol := w.account("carol", models.RoleUser, false)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--unlock", "carol")
	if r.code != 0 || !strings.Contains(r.out.String(), "carol has no two-step verification set up. Nothing was changed.") {
		t.Errorf("exit %d stdout %q stderr %q", r.code, r.out.String(), r.errOut.String())
	}
	w.reopen()
	if !w.sessionAlive(carol) {
		t.Errorf("the session of an account without MFA was ended")
	}
}

func TestUnlockIsCaseInsensitiveLikeSignIn(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("Alice", models.RoleUser, true)
	w.lock(alice)
	w.close()
	if r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--unlock", "ALICE"); r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	w.reopen()
	if !w.status(alice).LockedUntil.IsZero() {
		t.Errorf("the lock is still there")
	}
}

// Resetting one account's two-step verification removes what a lock protects, so
// if the lock came from someone who has the password, the password has to change
// too. The command says so.
func TestResettingOneAccountTellsTheAdminAboutThePassword(t *testing.T) {
	w := newMFAWorld(t)
	alice := w.account("alice", models.RoleUser, true)
	w.close()
	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "alice")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	for _, want := range []string{"tempo admin reset-password alice", "someone"} {
		if !strings.Contains(r.out.String(), want) {
			t.Errorf("stdout does not say %q:\n%s", want, r.out.String())
		}
	}
	noSecrets(t, r.out.String()+r.errOut.String(), alice)
}

func TestTheUsageExplainsTheLockAndThePassword(t *testing.T) {
	r := runAdmin(t, filepath.Join(t.TempDir(), "tempo.db"), "", false, "reset-mfa", "-h")
	for _, want := range []string{"--unlock", "reset-password", "someone"} {
		if !strings.Contains(r.errOut.String(), want) {
			t.Errorf("the usage does not mention %q:\n%s", want, r.errOut.String())
		}
	}
}
