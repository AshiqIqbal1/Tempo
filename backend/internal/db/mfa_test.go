package db

import (
	"bytes"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// The MFA store never sees a plain secret except through an opener, so these
// tests use a stand-in that "seals" by prefixing. The real AES-GCM sealing is
// tested in package mfa, which also runs the whole flow against a real DB.

const testKeyID = "k1"

type fakeOpener struct {
	fail  error
	calls int
}

func fakeSeal(userID int64, keyID string, secret []byte) []byte {
	return append([]byte(fmt.Sprintf("sealed:%d:%s:", userID, keyID)), secret...)
}

func (f *fakeOpener) Open(userID int64, keyID string, sealed []byte) ([]byte, error) {
	f.calls++
	if f.fail != nil {
		return nil, f.fail
	}
	prefix := []byte(fmt.Sprintf("sealed:%d:%s:", userID, keyID))
	if !bytes.HasPrefix(sealed, prefix) {
		return nil, errors.New("fake opener: wrong user or key")
	}
	return sealed[len(prefix):], nil
}

// mfaEnv is a database with one account, alice, who may enroll. now moves on
// by whole TOTP steps so that each code is fresh. t0 sits on a step boundary.
type mfaEnv struct {
	t      *testing.T
	db     *DB
	path   string
	open   *fakeOpener
	user   models.User
	secret []byte
	now    time.Time
}

func newMFAEnv(t *testing.T) *mfaEnv {
	t.Helper()
	database, path := openTestDB(t)
	e := &mfaEnv{t: t, db: database, path: path, open: &fakeOpener{}, now: t0}
	e.user = mustUser(t, database, "alice", models.RoleUser)
	e.secret = []byte("12345678901234567890")
	if totp.Step(t0)*totp.Period != t0.Unix() {
		t.Fatalf("t0 is not on a TOTP step boundary")
	}
	return e
}

// advance moves the clock on by n TOTP steps.
func (e *mfaEnv) advance(n int) { e.now = e.now.Add(time.Duration(n) * totp.Period * time.Second) }

// code is the valid code for the current step.
func (e *mfaEnv) code() MFACode { return MFACode{TOTP: totp.CodeAt(e.secret, e.now)} }

// wrong is a six digit code that matches none of the steps the server accepts now.
func (e *mfaEnv) wrong() MFACode {
	e.t.Helper()
	cur := totp.Step(e.now)
	valid := map[string]bool{}
	for s := cur - 2; s <= cur+2; s++ {
		valid[totp.Code(e.secret, s)] = true
	}
	for i := 0; i < 1000; i++ {
		if c := fmt.Sprintf("%06d", i); !valid[c] {
			return MFACode{TOTP: c}
		}
	}
	e.t.Fatal("no wrong code")
	return MFACode{}
}

func backupCode(i int) string { return fmt.Sprintf("backup-code-%d", i) }

func backupHashes(n int) [][]byte {
	out := make([][]byte, n)
	for i := range out {
		out[i] = tokenHash(backupCode(i))
	}
	return out
}

func backupCodeOf(i int) MFACode { return MFACode{BackupHash: tokenHash(backupCode(i))} }

func (e *mfaEnv) start() {
	e.t.Helper()
	if err := e.db.StartMFAEnrollment(e.user.ID, fakeSeal(e.user.ID, testKeyID, e.secret), testKeyID, e.now); err != nil {
		e.t.Fatalf("StartMFAEnrollment: %v", err)
	}
}

// enroll turns MFA on with ten backup codes (hash of backupCode(0..9)) and
// leaves the clock one step later, because confirming uses up the current code.
func (e *mfaEnv) enroll() {
	e.t.Helper()
	e.start()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		e.t.Fatalf("ConfirmMFAEnrollment: %v", err)
	}
	e.advance(1)
}

func (e *mfaEnv) status() MFAStatus {
	e.t.Helper()
	s, err := e.db.GetMFAStatus(e.user.ID, e.now)
	if err != nil {
		e.t.Fatalf("GetMFAStatus: %v", err)
	}
	return s
}

// fail submits n wrong codes through VerifyMFA, expecting plain failures.
func (e *mfaEnv) fail(n int) {
	e.t.Helper()
	for i := 0; i < n; i++ {
		if _, err := e.db.VerifyMFA(e.user.ID, e.wrong(), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
			e.t.Fatalf("wrong code %d: err = %v, want ErrMFAInvalidCode", i+1, err)
		}
	}
}

func (e *mfaEnv) row() (failures, level int, lockedUntil, lastStep int64) {
	e.t.Helper()
	err := e.db.read.QueryRow("SELECT failures, lock_level, locked_until, last_step FROM user_mfa WHERE user_id = ?", e.user.ID).
		Scan(&failures, &level, &lockedUntil, &lastStep)
	if err != nil {
		e.t.Fatal(err)
	}
	return
}

func lockedUntil(t *testing.T, err error) time.Time {
	t.Helper()
	var le *MFALockedError
	if !errors.Is(err, ErrMFALocked) || !errors.As(err, &le) {
		t.Fatalf("err = %v, want a lock (ErrMFALocked as *MFALockedError)", err)
	}
	return le.Until
}

// ---- migration 13 ----

func TestMigrationThirteenAddsTheMFATablesAndChangesNothingElse(t *testing.T) {
	if latestVersion() < 13 {
		t.Fatalf("latestVersion = %d, want at least 13", latestVersion())
	}
	// AC-O1: a database at schema 12 with accounts and sessions.
	path := buildFixture(t, t.TempDir(), 12)
	raw := rawDB(t, path)
	if _, err := raw.Exec(`INSERT INTO users (id, username, password_hash, role, created_at) VALUES (7, 'alice', 'hash-a', 'admin', 100), (8, 'bob', 'hash-b', 'user', 100)`); err != nil {
		t.Fatal(err)
	}
	h := tokenHash("tok")
	if _, err := raw.Exec(`INSERT INTO sessions (token_hash, user_id, created_at, last_used_at, expires_at) VALUES (?, 7, 100, 100, 9999999999)`, h); err != nil {
		t.Fatal(err)
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("New on a v12 database: %v", err)
	}
	defer database.Close()

	if got := pragmaString(t, rawDB(t, path+".pre-v13.bak"), "user_version"); got != "12" {
		t.Errorf("pre-v13 backup user_version = %q, want 12", got)
	}
	if got := pragmaString(t, rawDB(t, path), "user_version"); got != fmt.Sprint(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	for table, want := range map[string]string{
		"user_mfa":         "user_id secret_enc key_id created_at confirmed_at last_step failures lock_level locked_until",
		"mfa_backup_codes": "id user_id code_hash used_at",
		"mfa_challenges":   "token_hash user_id created_at expires_at attempts",
	} {
		if got := strings.Join(columnNames(t, raw, table), " "); got != want {
			t.Errorf("%s columns = %q, want %q", table, got, want)
		}
		var n int
		if err := raw.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&n); err != nil || n != 0 {
			t.Errorf("%s has %d rows (err %v), want none: no account may start with MFA", table, n, err)
		}
	}
	// Existing accounts and sessions are exactly as they were.
	u, hash, err := database.GetUserCredentials("alice")
	if err != nil || u.ID != 7 || u.Role != models.RoleAdmin || hash != "hash-a" {
		t.Errorf("alice after migration = %+v, %q, %v", u, hash, err)
	}
	if _, _, err := database.GetSession(h, time.Unix(200, 0)); err != nil {
		t.Errorf("the session did not survive: %v", err)
	}
	if st, err := database.GetMFAStatus(7, time.Unix(200, 0)); err != nil || st != (MFAStatus{}) {
		t.Errorf("alice's MFA status after migration = %+v, %v, want the zero status", st, err)
	}
}

func TestMFATablesFollowTheUserAndRefuseMalformedHashes(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	// A hash that is not 32 bytes is refused by the table itself.
	if _, err := e.db.write.Exec("INSERT INTO mfa_backup_codes (user_id, code_hash) VALUES (?, ?)", e.user.ID, []byte("short")); err == nil {
		t.Errorf("a 5-byte backup code hash was stored")
	}
	if _, err := e.db.write.Exec("INSERT INTO mfa_challenges (token_hash, user_id, created_at, expires_at) VALUES (?, ?, 1, 2)", []byte("short"), e.user.ID); err == nil {
		t.Errorf("a 5-byte challenge hash was stored")
	}
	// Deleting the account deletes its MFA rows (ON DELETE CASCADE).
	mustAdmin(t, e.db, "root")
	if err := e.db.DeleteUser(e.user.ID); err != nil {
		t.Fatal(err)
	}
	for _, table := range []string{"user_mfa", "mfa_backup_codes", "mfa_challenges"} {
		var n int
		if err := e.db.read.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&n); err != nil || n != 0 {
			t.Errorf("%s still has %d rows after the user was deleted (err %v)", table, n, err)
		}
	}
}

// ---- enrollment (AC-E1 to AC-E7 at the store) ----

func TestStartingEnrollmentStoresAPendingSecretAndTurnsNothingOn(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	st := e.status()
	if st.Enabled || !st.Pending || st.BackupCodesRemaining != 0 {
		t.Errorf("status after start = %+v, want pending and not enabled", st)
	}
	if want := e.now.Add(MFAEnrollmentTTL); !st.PendingExpiresAt.Equal(want) {
		t.Errorf("PendingExpiresAt = %v, want %v", st.PendingExpiresAt, want)
	}
	// What is stored is what the caller sealed, and nothing else.
	var enc []byte
	var keyID string
	if err := e.db.read.QueryRow("SELECT secret_enc, key_id FROM user_mfa WHERE user_id = ?", e.user.ID).Scan(&enc, &keyID); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(enc, fakeSeal(e.user.ID, testKeyID, e.secret)) || keyID != testKeyID {
		t.Errorf("stored %q / %q", enc, keyID)
	}
	// Not enabled means a code check is refused as "not enabled", never accepted.
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("VerifyMFA with only a pending secret: %v, want ErrMFANotEnabled", err)
	}
	if usage, err := e.db.MFAKeyUsage(); err != nil || len(usage) != 0 {
		t.Errorf("MFAKeyUsage with only a pending secret = %v, %v, want none", usage, err)
	}
}

func TestStartForAnUnknownAccountFails(t *testing.T) {
	e := newMFAEnv(t)
	if err := e.db.StartMFAEnrollment(9999, []byte("x"), testKeyID, e.now); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("err = %v, want sql.ErrNoRows", err)
	}
}

func TestConfirmingWithACorrectCodeTurnsMFAOnAndStoresOnlyHashedBackupCodes(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	st := e.status()
	if !st.Enabled || st.Pending || st.BackupCodesRemaining != 10 || !st.EnabledAt.Equal(e.now) {
		t.Errorf("status = %+v, want enabled at %v with 10 backup codes", st, e.now)
	}
	usage, err := e.db.MFAKeyUsage()
	if err != nil || usage[testKeyID] != 1 || len(usage) != 1 {
		t.Errorf("MFAKeyUsage = %v, %v, want one enrollment under %s", usage, err, testKeyID)
	}
	// AC-B3: the table holds hashes, never a code.
	rows, err := e.db.read.Query("SELECT code_hash FROM mfa_backup_codes")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	n := 0
	for rows.Next() {
		var h []byte
		if err := rows.Scan(&h); err != nil || len(h) != 32 {
			t.Fatalf("code_hash = %x (%v)", h, err)
		}
		for i := 0; i < 10; i++ {
			if bytes.Contains(h, []byte(backupCode(i))) {
				t.Errorf("a plain backup code is in the table")
			}
		}
		n++
	}
	if n != 10 {
		t.Errorf("%d backup code rows, want 10", n)
	}
}

func TestConfirmingWithAWrongCodeKeepsMFAOffCountsTheFailureAndKeepsThePendingSecret(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	err := e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, nil)
	if !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("err = %v, want ErrMFAInvalidCode", err)
	}
	st := e.status()
	if st.Enabled || !st.Pending || st.BackupCodesRemaining != 0 {
		t.Errorf("status = %+v, want still pending", st)
	}
	if f, _, _, _ := e.row(); f != 1 {
		t.Errorf("failures = %d, want 1: a wrong confirm counts toward the shared limit", f)
	}
	// The same pending secret still confirms.
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Errorf("confirm with the right code after a wrong one: %v", err)
	}
}

func TestAPendingEnrollmentExpiresAfterFifteenMinutes(t *testing.T) {
	// AC-E4 with the boundary: at exactly the expiry second it is already expired.
	for _, c := range []struct {
		name    string
		elapsed time.Duration
		err     error
	}{
		{"one second before", MFAEnrollmentTTL - time.Second, nil},
		{"exactly at expiry", MFAEnrollmentTTL, ErrMFAEnrollmentExpired},
		{"after", MFAEnrollmentTTL + time.Hour, ErrMFAEnrollmentExpired},
	} {
		t.Run(c.name, func(t *testing.T) {
			e := newMFAEnv(t)
			e.start()
			later := e.now.Add(c.elapsed)
			code := MFACode{TOTP: totp.CodeAt(e.secret, later)}
			err := e.db.ConfirmMFAEnrollment(e.user.ID, code, backupHashes(10), later, e.open, nil)
			if !errors.Is(err, c.err) && !(c.err == nil && err == nil) {
				t.Fatalf("err = %v, want %v", err, c.err)
			}
			if c.err != nil {
				if st, _ := e.db.GetMFAStatus(e.user.ID, later); st.Enabled || st.Pending {
					t.Errorf("status = %+v, want neither enabled nor pending once expired", st)
				}
				if f, _, _, _ := e.row(); f != 0 {
					t.Errorf("an expired confirm counted %d failures; it was not a guess", f)
				}
				// Starting again replaces the expired secret and works.
				e.now = later
				e.start()
			}
		})
	}
}

func TestEnrollmentStatesAreClearErrors(t *testing.T) {
	e := newMFAEnv(t)
	// confirm with nothing pending
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFANoPending) {
		t.Errorf("confirm with nothing pending: %v, want ErrMFANoPending", err)
	}
	// disable, regenerate and verify when off
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("disable when off: %v, want ErrMFANotEnabled", err)
	}
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, e.code(), backupHashes(10), e.now, e.open); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("regenerate when off: %v, want ErrMFANotEnabled", err)
	}
	e.enroll()
	// AC-E5: start when enrolled changes nothing.
	before := e.status()
	secretBefore := mustSecretEnc(t, e)
	if err := e.db.StartMFAEnrollment(e.user.ID, []byte("another"), testKeyID, e.now); !errors.Is(err, ErrMFAAlreadyEnabled) {
		t.Errorf("start when enrolled: %v, want ErrMFAAlreadyEnabled", err)
	}
	if after := e.status(); after != before || !bytes.Equal(secretBefore, mustSecretEnc(t, e)) {
		t.Errorf("a refused start changed the enrollment")
	}
	// confirm when already enrolled
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFAAlreadyEnabled) {
		t.Errorf("confirm when enrolled: %v, want ErrMFAAlreadyEnabled", err)
	}
}

func mustSecretEnc(t *testing.T, e *mfaEnv) []byte {
	t.Helper()
	var enc []byte
	if err := e.db.read.QueryRow("SELECT secret_enc FROM user_mfa WHERE user_id = ?", e.user.ID).Scan(&enc); err != nil {
		t.Fatal(err)
	}
	return enc
}

// AC-E6: of two starts, only the secret of the latest is accepted.
func TestOnlyTheLatestStartedSecretIsAccepted(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	old := e.secret
	e.secret = []byte("abcdefghijklmnopqrst")
	e.start()
	oldCode := MFACode{TOTP: totp.CodeAt(old, e.now)}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, oldCode, backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("a code of the first secret: %v, want ErrMFAInvalidCode", err)
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Errorf("a code of the latest secret: %v", err)
	}
}

// A second start resets the replay guard and the failure count with the secret.
func TestRestartingEnrollmentStartsFromACleanState(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	for i := 0; i < 3; i++ {
		_ = e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, nil)
	}
	e.start()
	if f, level, lock, last := e.row(); f != 0 || level != 0 || lock != 0 || last != 0 {
		t.Errorf("row after a restart = failures %d level %d lock %d last_step %d, want zeros", f, level, lock, last)
	}
}

// Two devices confirm at once: exactly one wins, the loser learns it is enabled.
func TestConcurrentConfirmsHaveOneWinner(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	code := e.code()
	const n = 8
	errs := make([]error, n)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			errs[i] = e.db.ConfirmMFAEnrollment(e.user.ID, code, backupHashes(10), e.now, e.open, nil)
		}()
	}
	close(start)
	wg.Wait()
	wins := 0
	for _, err := range errs {
		switch {
		case err == nil:
			wins++
		case errors.Is(err, ErrMFAAlreadyEnabled):
		default:
			t.Errorf("a losing confirm returned %v, want ErrMFAAlreadyEnabled", err)
		}
	}
	if wins != 1 {
		t.Errorf("%d confirms succeeded, want exactly 1", wins)
	}
	if st := e.status(); st.BackupCodesRemaining != 10 {
		t.Errorf("backup codes remaining = %d, want 10 (no duplicate sets)", st.BackupCodesRemaining)
	}
}

// ---- the shared verifier: TOTP ----

func TestVerifyAcceptsTheCurrentAndNeighbouringStepsOnly(t *testing.T) {
	for _, c := range []struct {
		name   string
		offset int64
		ok     bool
	}{{"two steps behind", -2, false}, {"one behind", -1, true}, {"current", 0, true}, {"one ahead", 1, true}, {"two ahead", 2, false}} {
		t.Run(c.name, func(t *testing.T) {
			e := newMFAEnv(t)
			e.enroll()
			e.advance(10) // far from the confirming step, so replay is not what is being tested
			code := MFACode{TOTP: totp.Code(e.secret, totp.Step(e.now)+c.offset)}
			method, err := e.db.VerifyMFA(e.user.ID, code, e.now, e.open)
			if c.ok && (err != nil || method != MFAMethodTOTP) {
				t.Errorf("err = %v method %v, want success by TOTP", err, method)
			}
			if !c.ok && !errors.Is(err, ErrMFAInvalidCode) {
				t.Errorf("err = %v, want ErrMFAInvalidCode", err)
			}
		})
	}
}

// AC-S8: a code that was accepted is refused the second time, whichever way it comes in.
func TestAnAcceptedCodeIsRefusedAgainOnEveryPath(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	code := e.code()
	if _, err := e.db.VerifyMFA(e.user.ID, code, e.now, e.open); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, code, e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("VerifyMFA replay: %v", err)
	}
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), code, e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("challenge replay: %v", err)
	}
	if err := e.db.DisableMFA(e.user.ID, code, e.now, e.open, nil, false); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("disable replay: %v", err)
	}
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, code, backupHashes(10), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("regenerate replay: %v", err)
	}
	if !e.status().Enabled {
		t.Errorf("a replayed disable turned MFA off")
	}
	// The next step's code is fresh.
	e.advance(1)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("the next step's code: %v", err)
	}
}

// The confirming code counts as used: it cannot be replayed to sign in.
func TestTheConfirmingCodeCannotBeUsedToSignIn(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	code := e.code()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, code, backupHashes(10), e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, code, e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("replaying the confirming code: %v, want ErrMFAInvalidCode", err)
	}
}

// Edge case: the server clock jumps backwards. last_step only moves forward, so
// a used code is still refused, and a valid code fails safe until the clock catches up.
func TestLastStepNeverMovesBackwards(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.advance(10)
	code := e.code()
	if _, err := e.db.VerifyMFA(e.user.ID, code, e.now, e.open); err != nil {
		t.Fatal(err)
	}
	_, _, _, last := e.row()
	back := e.now.Add(-5 * time.Minute)
	if _, err := e.db.VerifyMFA(e.user.ID, MFACode{TOTP: totp.CodeAt(e.secret, back)}, back, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("a code from before the last accepted step was accepted after a backwards jump: %v", err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, code, back, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("a used code was accepted again after a backwards jump: %v", err)
	}
	if _, _, _, now := e.row(); now != last {
		t.Errorf("last_step moved from %d to %d", last, now)
	}
}

// Two requests submit the same code at once: one wins.
func TestConcurrentUseOfOneTOTPCodeHasOneWinner(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	code := e.code()
	const n = 12
	errs := make([]error, n)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			_, errs[i] = e.db.VerifyMFA(e.user.ID, code, e.now, e.open)
		}()
	}
	close(start)
	wg.Wait()
	wins := 0
	for _, err := range errs {
		switch {
		case err == nil:
			wins++
		case errors.Is(err, ErrMFAInvalidCode), errors.Is(err, ErrMFALocked):
		default:
			t.Errorf("a losing request returned %v", err)
		}
	}
	if wins != 1 {
		t.Errorf("%d requests succeeded with one code, want exactly 1", wins)
	}
}

// A garbage candidate (a code of another script, say) is a wrong code that counts.
func TestACandidateThatIsNotACodeCountsAsAFailure(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	for i := 0; i < 3; i++ {
		if _, err := e.db.VerifyMFA(e.user.ID, MFACode{}, e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatalf("empty candidate: %v", err)
		}
	}
	if f, _, _, _ := e.row(); f != 3 {
		t.Errorf("failures = %d, want 3", f)
	}
	// A candidate that carries both kinds is not a real request either.
	if _, err := e.db.VerifyMFA(e.user.ID, MFACode{TOTP: e.code().TOTP, BackupHash: tokenHash(backupCode(0))}, e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("a candidate with both kinds: %v, want ErrMFAInvalidCode", err)
	}
	if st := e.status(); st.BackupCodesRemaining != 10 {
		t.Errorf("a malformed candidate used a backup code")
	}
}

// ---- the shared verifier: backup codes ----

func TestABackupCodeWorksOnceAndNeverAgain(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	method, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(3), e.now, e.open)
	if err != nil || method != MFAMethodBackup {
		t.Fatalf("first use: method %v err %v", method, err)
	}
	if st := e.status(); st.BackupCodesRemaining != 9 {
		t.Errorf("remaining = %d, want 9", st.BackupCodesRemaining)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(3), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("second use: %v, want ErrMFAInvalidCode", err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(4), e.now, e.open); err != nil {
		t.Errorf("another backup code: %v", err)
	}
	// A backup code does not move the TOTP replay guard.
	if _, _, _, last := e.row(); last != totp.Step(t0) {
		t.Errorf("last_step = %d after backup codes, want the confirm step %d", last, totp.Step(t0))
	}
}

func TestABackupCodeOfAnotherAccountIsRefused(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	// bob enrolls with his own codes
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	if err := e.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, e.secret), testKeyID, e.now); err != nil {
		t.Fatal(err)
	}
	bobCodes := [][]byte{tokenHash("bobs-code")}
	if err := e.db.ConfirmMFAEnrollment(bob.ID, e.code(), bobCodes, e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, MFACode{BackupHash: tokenHash("bobs-code")}, e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("alice used bob's backup code: %v", err)
	}
	if st, _ := e.db.GetMFAStatus(bob.ID, e.now); st.BackupCodesRemaining != 1 {
		t.Errorf("bob's code was used up by alice's attempt")
	}
}

// AC-B4: two simultaneous requests with the same backup code, one succeeds.
func TestConcurrentUseOfOneBackupCodeHasOneWinner(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	const n = 12
	errs := make([]error, n)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			_, errs[i] = e.db.VerifyMFA(e.user.ID, backupCodeOf(5), e.now, e.open)
		}()
	}
	close(start)
	wg.Wait()
	wins := 0
	for _, err := range errs {
		switch {
		case err == nil:
			wins++
		case errors.Is(err, ErrMFAInvalidCode), errors.Is(err, ErrMFALocked):
		default:
			t.Errorf("a losing request returned %v", err)
		}
	}
	if wins != 1 {
		t.Errorf("%d requests used one backup code, want exactly 1", wins)
	}
	if st := e.status(); st.BackupCodesRemaining != 9 {
		t.Errorf("remaining = %d, want 9", st.BackupCodesRemaining)
	}
}

// ---- lockout (AC-L1 to AC-L3, AC-L5) ----

func TestTenWrongCodesLockTheAccountEvenAgainstTheCorrectCode(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures) // the 10th wrong code is still answered as a wrong code
	// The 11th submission is locked out, correct or not.
	_, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	until := lockedUntil(t, err)
	if want := e.now.Add(MFABaseLock); !until.Equal(want) {
		t.Errorf("locked until %v, want %v (15 minutes)", until, want)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(0), e.now, e.open); !errors.Is(err, ErrMFALocked) {
		t.Errorf("a correct backup code while locked: %v, want ErrMFALocked", err)
	}
	if st := e.status(); !st.LockedUntil.Equal(until) {
		t.Errorf("status LockedUntil = %v, want %v", st.LockedUntil, until)
	}
	// The guesses made while locked do not extend the lock or count.
	if f, _, _, _ := e.row(); f != 0 {
		t.Errorf("failures = %d while locked, want 0 (counted again after the lock)", f)
	}
}

func TestNineWrongCodesDoNotLock(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures - 1)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("the correct code after 9 wrong ones: %v", err)
	}
}

// "Consecutive": a success resets the count, so wrong codes spread between
// successful sign-ins never add up to a lock.
func TestASuccessResetsTheFailureCount(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	for round := 0; round < 3; round++ {
		e.fail(MFAMaxFailures - 1)
		if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
			t.Fatalf("round %d: %v", round, err)
		}
		e.advance(1)
	}
	if f, level, lock, _ := e.row(); f != 0 || level != 0 || lock != 0 {
		t.Errorf("row = failures %d level %d lock %d, want zeros", f, level, lock)
	}
}

func TestTheLockEndsOnItsOwnAndDoublesWhileTheFailuresContinue(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	want := []time.Duration{15 * time.Minute, 30 * time.Minute, time.Hour, 2 * time.Hour, 4 * time.Hour, 8 * time.Hour,
		16 * time.Hour, 24 * time.Hour, 24 * time.Hour, 24 * time.Hour}
	if MFABaseLock != 15*time.Minute || MFAMaxLock != 24*time.Hour {
		t.Fatalf("lock bounds are %v and %v, want 15m and 24h", MFABaseLock, MFAMaxLock)
	}
	for i, d := range want {
		e.fail(MFAMaxFailures)
		_, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
		until := lockedUntil(t, err)
		if !until.Equal(e.now.Add(d)) {
			t.Fatalf("lock %d lasts %v, want %v", i+1, until.Sub(e.now), d)
		}
		// One second before the end it still holds; at the end it is over.
		if _, err := e.db.VerifyMFA(e.user.ID, e.code(), until.Add(-time.Second), e.open); !errors.Is(err, ErrMFALocked) {
			t.Fatalf("lock %d one second before its end: %v", i+1, err)
		}
		e.now = until
	}
}

// AC-L2: once a lock has ended and the person gets a code right, the count and
// the lock length start over.
func TestSuccessAfterALockResetsTheLockLength(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures)
	_, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	e.now = lockedUntil(t, err)
	e.fail(MFAMaxFailures) // second lock: 30 minutes
	_, err = e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	e.now = lockedUntil(t, err)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Fatalf("the correct code once the lock ended: %v", err)
	}
	if f, level, lock, _ := e.row(); f != 0 || level != 0 || lock != 0 {
		t.Errorf("row = failures %d level %d lock %d, want zeros", f, level, lock)
	}
	e.advance(1)
	e.fail(MFAMaxFailures)
	_, err = e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	if until := lockedUntil(t, err); !until.Equal(e.now.Add(MFABaseLock)) {
		t.Errorf("the lock after a success lasts %v, want 15 minutes again", until.Sub(e.now))
	}
}

// AC-L3: the lock is in the database, so a restart does not clear it.
func TestTheLockSurvivesARestart(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures)
	if err := e.db.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := New(e.path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if _, err := reopened.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFALocked) {
		t.Errorf("after a restart: %v, want ErrMFALocked", err)
	}
	// and the failure count itself is persisted too
	e2 := newMFAEnv(t)
	e2.enroll()
	e2.fail(4)
	e2.db.Close()
	re2, err := New(e2.path)
	if err != nil {
		t.Fatal(err)
	}
	defer re2.Close()
	e2.db = re2
	e2.fail(MFAMaxFailures - 4)
	if _, err := re2.VerifyMFA(e2.user.ID, e2.code(), e2.now, e2.open); !errors.Is(err, ErrMFALocked) {
		t.Errorf("4 + 6 failures across a restart did not lock: %v", err)
	}
}

// AC-L5: a stolen session guessing through confirm, disable or regenerate, or a
// guesser with a challenge, all pay into one counter.
func TestEveryWayToCheckACodeSharesOneFailureCounter(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("chal"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 3; i++ {
		if _, err := e.db.VerifyMFA(e.user.ID, e.wrong(), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatal(err)
		}
	}
	for i := 0; i < 3; i++ {
		if err := e.db.DisableMFA(e.user.ID, e.wrong(), e.now, e.open, nil, false); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatal(err)
		}
	}
	for i := 0; i < 2; i++ {
		if err := e.db.RegenerateMFABackupCodes(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatal(err)
		}
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("chal"), e.wrong(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatal(err)
	}
	if f, _, _, _ := e.row(); f != 9 {
		t.Fatalf("failures = %d after 3+3+2+1 wrong codes by four routes, want 9", f)
	}
	// The tenth, by a fifth route: a wrong confirm cannot happen on an enrolled
	// account, so use the challenge again; then everything is locked.
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("chal"), e.wrong(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatal(err)
	}
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); !errors.Is(err, ErrMFALocked) {
		t.Errorf("disable with the right code: %v, want ErrMFALocked", err)
	}
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, e.code(), backupHashes(10), e.now, e.open); !errors.Is(err, ErrMFALocked) {
		t.Errorf("regenerate with the right code: %v, want ErrMFALocked", err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFALocked) {
		t.Errorf("verify with the right code: %v, want ErrMFALocked", err)
	}
	if !e.status().Enabled {
		t.Errorf("a locked-out disable turned MFA off")
	}
}

func TestConfirmGuessesShareTheCounterAndTheLockToo(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	for i := 0; i < MFAMaxFailures; i++ {
		if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatalf("wrong confirm %d: %v", i+1, err)
		}
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFALocked) {
		t.Errorf("confirm with the right code while locked: %v, want ErrMFALocked", err)
	}
	if e.status().Enabled {
		t.Errorf("MFA turned on while locked")
	}
}

// ---- fail closed (AC-O2 at the store, R4) ----

func TestWhenTheSecretCannotBeOpenedNothingIsAcceptedAndNothingIsCounted(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("chal"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	e.open.fail = errors.New("the key is gone")
	_, err1 := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	_, err2 := e.db.VerifyMFA(e.user.ID, backupCodeOf(0), e.now, e.open) // even a valid backup code
	_, _, err3 := e.db.VerifyMFAChallenge(tokenHash("chal"), e.code(), e.now, e.open, e.anySession())
	err4 := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false)
	err5 := e.db.RegenerateMFABackupCodes(e.user.ID, e.code(), backupHashes(10), e.now, e.open)
	for i, err := range []error{err1, err2, err3, err4, err5} {
		if !errors.Is(err, ErrMFAUnavailable) {
			t.Errorf("path %d: %v, want ErrMFAUnavailable", i+1, err)
		}
		if err != nil && strings.Contains(err.Error(), "12345678901234567890") {
			t.Errorf("path %d: the error leaks the secret", i+1)
		}
	}
	if f, _, _, _ := e.row(); f != 0 {
		t.Errorf("failures = %d, want 0: a key problem is not the user's wrong code", f)
	}
	if st := e.status(); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status = %+v, want unchanged", st)
	}
	var attempts int
	if err := e.db.read.QueryRow("SELECT attempts FROM mfa_challenges").Scan(&attempts); err != nil || attempts != 0 {
		t.Errorf("challenge attempts = %d (%v), want 0", attempts, err)
	}
	// And once the key is back everything works again.
	e.open.fail = nil
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("after the key came back: %v", err)
	}
}

func TestASecretSealedForAnotherAccountOrKeyIsUnavailable(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	// Move the row to look like it belongs to a key the opener does not know.
	if _, err := e.db.write.Exec("UPDATE user_mfa SET key_id = 'other' WHERE user_id = ?", e.user.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFAUnavailable) {
		t.Errorf("err = %v, want ErrMFAUnavailable", err)
	}
}

// ---- backup code regeneration and disable ----

func TestRegeneratingReplacesEveryOldCodeInOneStep(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(0), e.now, e.open); err != nil { // one already used
		t.Fatal(err)
	}
	fresh := [][]byte{}
	for i := 0; i < 10; i++ {
		fresh = append(fresh, tokenHash(fmt.Sprintf("fresh-%d", i)))
	}
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, e.code(), fresh, e.now, e.open); err != nil {
		t.Fatal(err)
	}
	if st := e.status(); st.BackupCodesRemaining != 10 || !st.Enabled {
		t.Errorf("status = %+v, want 10 codes remaining", st)
	}
	for i := 1; i < 10; i++ {
		if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(i), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
			t.Errorf("old code %d still works: %v", i, err)
		}
	}
	if _, err := e.db.VerifyMFA(e.user.ID, MFACode{BackupHash: fresh[0]}, e.now, e.open); err != nil {
		t.Errorf("a new code: %v", err)
	}
	// The old codes were deleted, not just marked: the table holds exactly the new ones.
	var n int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_backup_codes WHERE user_id = ?", e.user.ID).Scan(&n); err != nil || n != 10 {
		t.Errorf("%d rows in mfa_backup_codes (%v), want 10", n, err)
	}
}

// Regeneration is all or nothing: a failure part-way leaves the old codes usable.
func TestAFailedRegenerationKeepsTheOldCodes(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	dup := backupHashes(3)
	dup[2] = dup[0] // the unique index refuses the second insert
	err := e.db.RegenerateMFABackupCodes(e.user.ID, e.code(), dup, e.now, e.open)
	if err == nil {
		t.Fatalf("a duplicate hash was accepted")
	}
	if st := e.status(); st.BackupCodesRemaining != 10 {
		t.Errorf("remaining = %d after a failed regeneration, want the original 10", st.BackupCodesRemaining)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(9), e.now, e.open); err != nil {
		t.Errorf("an old code after a failed regeneration: %v", err)
	}
	// The same rollback undid the use of the TOTP code, so it is not burned.
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("the TOTP code of a failed regeneration was burned: %v", err)
	}
}

func TestRegenerationNeedsAValidCode(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("err = %v, want ErrMFAInvalidCode", err)
	}
	if f, _, _, _ := e.row(); f != 1 {
		t.Errorf("failures = %d, want 1", f)
	}
}

// A backup code is a valid step-up for regenerating and disabling (the person
// who lost the authenticator signs in with one, then replaces or removes MFA).
func TestABackupCodeAuthorisesRegenerateAndDisable(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if err := e.db.RegenerateMFABackupCodes(e.user.ID, backupCodeOf(0), backupHashes(10), e.now, e.open); err != nil {
		t.Fatalf("regenerate with a backup code: %v", err)
	}
	if err := e.db.DisableMFA(e.user.ID, backupCodeOf(1), e.now, e.open, nil, false); err != nil {
		t.Fatalf("disable with a backup code: %v", err)
	}
}

func TestDisablingRemovesTheSecretTheCodesAndTheChallenges(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(3)
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); err != nil {
		t.Fatal(err)
	}
	if st := e.status(); st != (MFAStatus{}) {
		t.Errorf("status after disable = %+v, want the zero status", st)
	}
	for _, table := range []string{"user_mfa", "mfa_backup_codes", "mfa_challenges"} {
		var n int
		if err := e.db.read.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&n); err != nil || n != 0 {
			t.Errorf("%s has %d rows after disable (%v)", table, n, err)
		}
	}
	// AC-D4: re-enrolling afterwards uses a fresh secret and fresh state.
	e.secret = []byte("ABCDEFGHIJKLMNOPQRST")
	e.enroll()
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("a code of the new secret: %v", err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, MFACode{TOTP: totp.CodeAt([]byte("12345678901234567890"), e.now)}, e.now, e.open); err == nil {
		t.Errorf("a code of the old secret works after re-enrolling")
	}
}

// AC-D2: a wrong code on disable changes nothing and counts.
func TestDisableWithAWrongCodeChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if err := e.db.DisableMFA(e.user.ID, e.wrong(), e.now, e.open, nil, false); !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("err = %v", err)
	}
	if st := e.status(); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status = %+v, want unchanged", st)
	}
	if f, _, _, _ := e.row(); f != 1 {
		t.Errorf("failures = %d, want 1", f)
	}
}

// ---- challenges (AC-S3 to AC-S6, AC-S10) ----

func TestAChallengeLetsOneCorrectCodeThrough(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	expires, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now)
	if err != nil {
		t.Fatal(err)
	}
	if want := e.now.Add(MFAChallengeTTL); !expires.Equal(want) || MFAChallengeTTL != 5*time.Minute {
		t.Errorf("expires %v, want %v (5 minutes)", expires, want)
	}
	uid, method, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession())
	if err != nil || uid != e.user.ID || method != MFAMethodTOTP {
		t.Fatalf("uid %d method %v err %v", uid, method, err)
	}
	// The challenge is consumed: the next code does not reopen it.
	e.advance(1)
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAChallengeInvalid) {
		t.Errorf("a consumed challenge: %v, want ErrMFAChallengeInvalid", err)
	}
}

func TestAChallengeAcceptsABackupCodeAndConsumesBoth(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	uid, method, err := e.db.VerifyMFAChallenge(tokenHash("c1"), backupCodeOf(2), e.now, e.open, e.anySession())
	if err != nil || uid != e.user.ID || method != MFAMethodBackup {
		t.Fatalf("uid %d method %v err %v", uid, method, err)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(2), e.now, e.open); !errors.Is(err, ErrMFAInvalidCode) {
		t.Errorf("the backup code was usable twice: %v", err)
	}
}

func TestAWrongCodeCountsAgainstTheChallengeAndFiveKillIt(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	if MFAChallengeAttempts != 5 {
		t.Fatalf("MFAChallengeAttempts = %d, want 5", MFAChallengeAttempts)
	}
	for i := 1; i <= MFAChallengeAttempts; i++ {
		_, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.wrong(), e.now, e.open, e.anySession())
		if !errors.Is(err, ErrMFAInvalidCode) { // the 5th wrong one is still an ordinary wrong code
			t.Fatalf("wrong attempt %d: %v, want ErrMFAInvalidCode", i, err)
		}
	}
	// The 6th: dead, even with the correct code, and no session identity comes back.
	uid, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession())
	if !errors.Is(err, ErrMFAChallengeInvalid) || uid != 0 {
		t.Errorf("after 5 wrong attempts: uid %d err %v, want 0 and ErrMFAChallengeInvalid", uid, err)
	}
	// A new challenge (the person typed the password again) works.
	if _, err := e.db.CreateMFAChallenge(tokenHash("c2"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c2"), e.code(), e.now, e.open, e.anySession()); err != nil {
		t.Errorf("a fresh challenge: %v", err)
	}
}

func TestOnlyTheFourthWrongAttemptLeavesTheChallengeAlive(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < MFAChallengeAttempts-1; i++ {
		_, _, _ = e.db.VerifyMFAChallenge(tokenHash("c1"), e.wrong(), e.now, e.open, e.anySession())
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession()); err != nil {
		t.Errorf("the correct code on the 5th attempt: %v", err)
	}
}

// AC-S6 and the boundary: expired, consumed, malformed and unknown challenges
// all answer the same, and a challenge is expired when now >= expires_at.
func TestExpiredConsumedUnknownAndMalformedChallengesAnswerAlike(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	expires, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now)
	if err != nil {
		t.Fatal(err)
	}
	code := e.code()
	for name, tc := range map[string]struct {
		hash []byte
		at   time.Time
	}{
		"at the expiry second":     {tokenHash("c1"), expires},
		"after the expiry":         {tokenHash("c1"), expires.Add(time.Hour)},
		"unknown":                  {tokenHash("nope"), e.now},
		"empty":                    {nil, e.now},
		"wrong length":             {[]byte("short"), e.now},
		"a code instead of a hash": {[]byte(code.TOTP), e.now},
	} {
		uid, _, err := e.db.VerifyMFAChallenge(tc.hash, code, tc.at, e.open, e.anySession())
		if !errors.Is(err, ErrMFAChallengeInvalid) || uid != 0 {
			t.Errorf("%s: uid %d err %v, want 0 and ErrMFAChallengeInvalid", name, uid, err)
		}
	}
	// One second before the expiry the same challenge still works, and none of
	// the refusals above counted against the account.
	if f, _, _, _ := e.row(); f != 0 {
		t.Errorf("failures = %d, want 0: a dead challenge is not a code guess", f)
	}
	justBefore := expires.Add(-time.Second)
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), MFACode{TOTP: totp.CodeAt(e.secret, justBefore)}, justBefore, e.open, e.anySession()); err != nil {
		t.Errorf("one second before the expiry: %v", err)
	}
}

// AC-S10: whatever changed after the password step, no one gets in.
func TestAChallengeDiesWithADisabledDeletedOrResetAccount(t *testing.T) {
	setup := func(t *testing.T) *mfaEnv {
		e := newMFAEnv(t)
		mustAdmin(t, e.db, "root") // so alice can be disabled and deleted
		e.enroll()
		if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
			t.Fatal(err)
		}
		return e
	}
	check := func(t *testing.T, e *mfaEnv) {
		t.Helper()
		if uid, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAChallengeInvalid) || uid != 0 {
			t.Errorf("uid %d err %v, want 0 and ErrMFAChallengeInvalid", uid, err)
		}
	}
	t.Run("disabled", func(t *testing.T) {
		e := setup(t)
		if err := e.db.SetUserDisabled(e.user.ID, true, e.now); err != nil {
			t.Fatal(err)
		}
		check(t, e)
	})
	t.Run("deleted", func(t *testing.T) {
		e := setup(t)
		if err := e.db.DeleteUser(e.user.ID); err != nil {
			t.Fatal(err)
		}
		check(t, e)
	})
	t.Run("MFA reset", func(t *testing.T) {
		e := setup(t)
		if _, err := e.db.ResetMFA(e.user.ID); err != nil {
			t.Fatal(err)
		}
		check(t, e)
	})
	t.Run("MFA disabled", func(t *testing.T) {
		e := setup(t)
		if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); err != nil {
			t.Fatal(err)
		}
		e.advance(1)
		check(t, e)
	})
}

func TestACreatedChallengeNeedsAnEnrolledAccount(t *testing.T) {
	e := newMFAEnv(t)
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("no MFA: %v, want ErrMFANotEnabled", err)
	}
	e.start()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("only pending: %v, want ErrMFANotEnabled", err)
	}
}

func TestChallengesAreCappedPerUserAndExpiredOnesArePurged(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if MFAMaxChallenges != 5 {
		t.Fatalf("MFAMaxChallenges = %d, want 5", MFAMaxChallenges)
	}
	for i := 0; i < 8; i++ {
		at := e.now.Add(time.Duration(i) * time.Second)
		if _, err := e.db.CreateMFAChallenge(tokenHash(fmt.Sprintf("c%d", i)), e.user.ID, "hash-of-alice", at); err != nil {
			t.Fatal(err)
		}
	}
	live := func() (n int) {
		_ = e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_challenges WHERE user_id = ?", e.user.ID).Scan(&n)
		return
	}
	if n := live(); n != MFAMaxChallenges {
		t.Fatalf("%d challenges stored, want the newest %d", n, MFAMaxChallenges)
	}
	// The oldest were dropped, the newest kept.
	later := e.now.Add(8 * time.Second)
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c0"), e.code(), later, e.open, e.anySession()); !errors.Is(err, ErrMFAChallengeInvalid) {
		t.Errorf("the oldest challenge survived: %v", err)
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("c7"), e.code(), later, e.open, e.anySession()); err != nil {
		t.Errorf("the newest challenge: %v", err)
	}
	// Another account's challenges are not touched by this one's cap.
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	if err := e.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, e.secret), testKeyID, later); err != nil {
		t.Fatal(err)
	}
	e.advance(2)
	if err := e.db.ConfirmMFAEnrollment(bob.ID, e.code(), [][]byte{tokenHash("bob-code")}, e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.CreateMFAChallenge(tokenHash("bob1"), bob.ID, "hash-of-bob", e.now); err != nil {
		t.Fatal(err)
	}
	// Creating one purges every expired challenge.
	far := e.now.Add(time.Hour)
	if _, err := e.db.CreateMFAChallenge(tokenHash("late"), e.user.ID, "hash-of-alice", far); err != nil {
		t.Fatal(err)
	}
	var total int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_challenges").Scan(&total); err != nil || total != 1 {
		t.Errorf("%d challenges after the purge (%v), want only the new one", total, err)
	}
	var stale int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_challenges WHERE expires_at <= ?", far.Unix()).Scan(&stale); err != nil || stale != 0 {
		t.Errorf("%d expired challenges left (%v)", stale, err)
	}
}

// A locked account answers "locked" at the challenge too, and that does not use
// up the challenge's own attempts.
func TestALockedAccountIsLockedAtTheChallengeToo(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	e.fail(MFAMaxFailures)
	uid, _, err := e.db.VerifyMFAChallenge(tokenHash("c1"), e.code(), e.now, e.open, e.anySession())
	until := lockedUntil(t, err)
	// Once the challenge is found the account's id comes back with the error, so a
	// caller can log whose code it was.
	if uid != e.user.ID || !until.After(e.now) {
		t.Errorf("uid %d until %v, want uid %d", uid, until, e.user.ID)
	}
	var attempts int
	if err := e.db.read.QueryRow("SELECT attempts FROM mfa_challenges").Scan(&attempts); err != nil || attempts != 0 {
		t.Errorf("challenge attempts = %d (%v), want 0", attempts, err)
	}
}

// ---- reset (admin) ----

func TestResetMFARemovesEverythingEndsTheTargetsSessionsAndSparesOthers(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures) // locked: a reset clears the lock too
	if _, err := e.db.CreateMFAChallenge(tokenHash("c1"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	aliceSess := mustSession(t, e.db, "alice-tok", e.user.ID, e.now.Add(time.Hour))
	bobSess := mustSession(t, e.db, "bob-tok", bob.ID, e.now.Add(time.Hour))

	had, err := e.db.ResetMFA(e.user.ID)
	if err != nil || !had {
		t.Fatalf("ResetMFA = %v, %v, want true", had, err)
	}
	if st := e.status(); st != (MFAStatus{}) {
		t.Errorf("status after reset = %+v, want the zero status", st)
	}
	for _, table := range []string{"user_mfa", "mfa_backup_codes", "mfa_challenges"} {
		var n int
		if err := e.db.read.QueryRow("SELECT COUNT(*) FROM "+table+" WHERE user_id = ?", e.user.ID).Scan(&n); err != nil || n != 0 {
			t.Errorf("%s has %d rows for alice after reset (%v)", table, n, err)
		}
	}
	if _, _, err := e.db.GetSession(aliceSess, e.now); err == nil {
		t.Errorf("alice's session survived the reset")
	}
	if _, _, err := e.db.GetSession(bobSess, e.now); err != nil {
		t.Errorf("bob's session was ended by alice's reset: %v", err)
	}
	// The account itself, its password and its role are untouched.
	u, hash, err := e.db.GetUserCredentials("alice")
	if err != nil || u.ID != e.user.ID || hash != "hash-of-alice" || u.Disabled {
		t.Errorf("alice after reset = %+v %q %v", u, hash, err)
	}
	// She can enroll afresh without waiting out the old lock.
	e.advance(1)
	e.enroll()
}

func TestResetMFAOfAnAccountWithoutMFAChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	sess := mustSession(t, e.db, "tok", e.user.ID, e.now.Add(time.Hour))
	had, err := e.db.ResetMFA(e.user.ID)
	if err != nil || had {
		t.Errorf("ResetMFA = %v, %v, want false and no error", had, err)
	}
	if _, _, err := e.db.GetSession(sess, e.now); err != nil {
		t.Errorf("the session of an account with no MFA was ended: %v", err)
	}
	if _, err := e.db.ResetMFA(9999); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("ResetMFA of an unknown account: %v, want sql.ErrNoRows", err)
	}
}

func TestResetMFAClearsAPendingEnrollmentToo(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	if had, err := e.db.ResetMFA(e.user.ID); err != nil || !had {
		t.Errorf("ResetMFA = %v, %v, want true", had, err)
	}
	if st := e.status(); st.Pending {
		t.Errorf("still pending after a reset")
	}
}

func TestResetAllMFAClearsEveryEnrollmentAndEndsOnlyTheirSessions(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	carol := mustUser(t, e.db, "carol", models.RoleUser)
	dave := mustUser(t, e.db, "dave", models.RoleUser)                                                               // never enrolled
	if err := e.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, e.secret), testKeyID, e.now); err != nil { // pending only
		t.Fatal(err)
	}
	sessions := map[string][]byte{}
	for name, id := range map[string]int64{"alice": e.user.ID, "bob": bob.ID, "carol": carol.ID, "dave": dave.ID} {
		sessions[name] = mustSession(t, e.db, name+"-tok", id, e.now.Add(time.Hour))
	}
	n, err := e.db.ResetAllMFA()
	if err != nil || n != 2 {
		t.Fatalf("ResetAllMFA = %d, %v, want 2 (alice enrolled, bob pending)", n, err)
	}
	for _, table := range []string{"user_mfa", "mfa_backup_codes", "mfa_challenges"} {
		var rows int
		if err := e.db.read.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&rows); err != nil || rows != 0 {
			t.Errorf("%s has %d rows after reset --all (%v)", table, rows, err)
		}
	}
	for name, hash := range sessions {
		_, _, err := e.db.GetSession(hash, e.now)
		ended := err != nil
		if want := name == "alice" || name == "bob"; ended != want {
			t.Errorf("%s: session ended = %v, want %v", name, ended, want)
		}
	}
	if n, err := e.db.ResetAllMFA(); err != nil || n != 0 {
		t.Errorf("a second ResetAllMFA = %d, %v, want 0", n, err)
	}
}

// ---- key usage (the startup check reads it) ----

func TestKeyUsageCountsConfirmedEnrollmentsPerKey(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	if err := e.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, "k2", e.secret), "k2", e.now); err != nil {
		t.Fatal(err)
	}
	if usage, _ := e.db.MFAKeyUsage(); usage["k2"] != 0 {
		t.Errorf("a pending enrollment was counted: %v", usage)
	}
	if err := e.db.ConfirmMFAEnrollment(bob.ID, e.code(), [][]byte{tokenHash("bob-code")}, e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	usage, err := e.db.MFAKeyUsage()
	if err != nil || len(usage) != 2 || usage[testKeyID] != 1 || usage["k2"] != 1 {
		t.Errorf("MFAKeyUsage = %v, %v", usage, err)
	}
}

// ---- nothing else changes ----

// AC-D6 at the store: a password change or an account being disabled and
// enabled again does not touch the MFA rows.
func TestPasswordAndAccountChangesLeaveMFAAlone(t *testing.T) {
	e := newMFAEnv(t)
	mustAdmin(t, e.db, "root")
	e.enroll()
	if err := e.db.SetPassword(e.user.ID, "new-hash", nil); err != nil {
		t.Fatal(err)
	}
	if err := e.db.SetUserDisabled(e.user.ID, true, e.now); err != nil {
		t.Fatal(err)
	}
	if err := e.db.SetUserDisabled(e.user.ID, false, e.now); err != nil {
		t.Fatal(err)
	}
	if st := e.status(); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status = %+v, want MFA untouched", st)
	}
}

// Accounts that never enrolled behave as before: no row, nothing to verify.
func TestAccountsWithoutMFAHaveNoRowsAndAZeroStatus(t *testing.T) {
	e := newMFAEnv(t)
	if st := e.status(); st != (MFAStatus{}) {
		t.Errorf("status = %+v, want the zero status", st)
	}
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFANotEnabled) {
		t.Errorf("VerifyMFA without MFA: %v, want ErrMFANotEnabled", err)
	}
	if e.open.calls != 0 {
		t.Errorf("the opener was called %d times for an account without MFA", e.open.calls)
	}
}
