package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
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
	if err := w.d.ConfirmMFAEnrollment(u.ID, code, hashes, w.now, w.ring); err != nil {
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

	r := runAdmin(t, w.dbPath, "", false, "reset-mfa", "--all")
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
			r.code = adminCommand([]string{"reset-mfa", "--all"}, adminIO{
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
	for _, want := range []string{"reset-password", "reset-mfa", "--all", "USERNAME"} {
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
