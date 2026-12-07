package db

import (
	"database/sql"
	"errors"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// What the HTTP layer needs from the store, and what the review of the core
// asked for: a confirmation that takes only an authenticator code, a server
// clock that steps back without locking anyone, a lockout the caller can log,
// an unlock that touches nothing else, and mfa_enabled on every user.

// N2: the confirming step must prove the authenticator. A backup code never
// does, even if a stale row of one is in the table.
func TestConfirmingNeverAcceptsABackupCode(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	// A stale backup code row on a pending account: no path of the server makes
	// one, but the check must not rely on that.
	if err := e.db.inTx(func(tx *sql.Tx) error { return insertBackupCodes(tx, e.user.ID, backupHashes(1)) }); err != nil {
		t.Fatal(err)
	}
	err := e.db.ConfirmMFAEnrollment(e.user.ID, backupCodeOf(0), backupHashes(10), e.now, e.open, nil)
	if !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("confirm with a backup code: %v, want ErrMFAInvalidCode", err)
	}
	if st := e.status(); st.Enabled {
		t.Errorf("two-step verification was turned on without the authenticator being proved")
	}
	if f, _, _, _ := e.row(); f != 1 {
		t.Errorf("failures = %d, want the attempt counted once", f)
	}
	// The pending secret is still usable with a real code.
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Errorf("confirm with the code of the pending secret: %v", err)
	}
}

// N3: a server clock stepped back behind the newest accepted step makes every
// right code look wrong. That must refuse the code, not count it, or the real
// user is locked out by the server's clock.
func TestAServerClockStepBackRefusesCodesWithoutLockingAnyone(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.advance(120) // an hour on
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Fatalf("a code an hour on: %v", err)
	}
	e.advance(-120) // the server clock steps back an hour
	for i := 0; i < MFAMaxFailures+1; i++ {
		_, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
		if !errors.Is(err, ErrMFAInvalidCode) || !errors.Is(err, ErrMFAClockBehind) {
			t.Fatalf("code %d after the step back: %v, want an invalid code that names the clock", i+1, err)
		}
		if errors.Is(err, ErrMFALocked) {
			t.Fatalf("code %d locked the account", i+1)
		}
	}
	if f, level, lock, _ := e.row(); f != 0 || level != 0 || lock != 0 {
		t.Errorf("failures %d, lock level %d, locked until %d after the step back, want none counted", f, level, lock)
	}
	// A backup code does not depend on the clock.
	if _, err := e.db.VerifyMFA(e.user.ID, backupCodeOf(0), e.now, e.open); err != nil {
		t.Errorf("a backup code while the clock is behind: %v", err)
	}
	// Once the clock is past the newest accepted step the right code works again.
	e.advance(121)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("the right code after the clock caught up: %v", err)
	}
}

// The tolerance of one step still works, so a phone 30 seconds ahead is not
// taken for a clock step back.
func TestAPhoneAThirtySecondsAheadIsNotAClockStepBack(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	ahead := MFACode{TOTP: totp.Code(e.secret, totp.Step(e.now)+1)}
	if _, err := e.db.VerifyMFA(e.user.ID, ahead, e.now, e.open); err != nil {
		t.Fatalf("the next step's code: %v", err)
	}
	// Still the same server step: the next code is a replay or wrong, an ordinary failure.
	_, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open)
	if !errors.Is(err, ErrMFAInvalidCode) || errors.Is(err, ErrMFAClockBehind) {
		t.Errorf("the current step's code after the next step's was used: %v, want a plain invalid code", err)
	}
}

// SF-2 asks that a lockout can be logged with the user id, so an admin can tell
// guessing from a forgetful user. The wrong code that starts a lock says so.
func TestTheWrongCodeThatStartsALockSaysSo(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	for i := 1; i < MFAMaxFailures; i++ {
		_, err := e.db.VerifyMFA(e.user.ID, e.wrong(), e.now, e.open)
		var lo *MFALockoutError
		if !errors.Is(err, ErrMFAInvalidCode) || errors.As(err, &lo) {
			t.Fatalf("wrong code %d: %v, want a plain invalid code", i, err)
		}
	}
	_, err := e.db.VerifyMFA(e.user.ID, e.wrong(), e.now, e.open)
	var lo *MFALockoutError
	if !errors.Is(err, ErrMFAInvalidCode) || !errors.As(err, &lo) {
		t.Fatalf("wrong code %d: %v, want an invalid code that starts a lock", MFAMaxFailures, err)
	}
	if errors.Is(err, ErrMFALocked) {
		t.Errorf("the code that starts the lock is answered as a wrong code, not as locked")
	}
	if lo.UserID != e.user.ID || !lo.Until.Equal(e.now.Add(MFABaseLock)) {
		t.Errorf("lockout = %+v, want user %d locked until %v", lo, e.user.ID, e.now.Add(MFABaseLock))
	}
}

func TestTheLockoutIsReportedAtTheChallengeAndTheConfirmToo(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	e.fail(MFAMaxFailures - 1)
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	_, _, err := e.db.VerifyMFAChallenge(tokenHash("c"), e.wrong(), e.now, e.open, e.anySession())
	var lo *MFALockoutError
	if !errors.Is(err, ErrMFAInvalidCode) || !errors.As(err, &lo) || lo.UserID != e.user.ID {
		t.Errorf("the code at the challenge that starts a lock: %v (%+v)", err, lo)
	}

	e2 := newMFAEnv(t)
	e2.start()
	for i := 0; i < MFAMaxFailures-1; i++ {
		if err := e2.db.ConfirmMFAEnrollment(e2.user.ID, e2.wrong(), backupHashes(10), e2.now, e2.open, nil); !errors.Is(err, ErrMFAInvalidCode) {
			t.Fatalf("confirm guess %d: %v", i+1, err)
		}
	}
	err = e2.db.ConfirmMFAEnrollment(e2.user.ID, e2.wrong(), backupHashes(10), e2.now, e2.open, nil)
	if !errors.As(err, &lo) || lo.UserID != e2.user.ID {
		t.Errorf("the confirm guess that starts a lock: %v", err)
	}
}

// SF-2: an unlock that clears the count and the lock and nothing else.
func TestClearingTheLockChangesNothingButTheLock(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if _, err := e.db.CreateMFAChallenge(tokenHash("c"), e.user.ID, "hash-of-alice", e.now); err != nil {
		t.Fatal(err)
	}
	sess := mustSession(t, e.db, "alice-tok", e.user.ID, e.now.Add(time.Hour))
	e.fail(MFAMaxFailures)
	e.advance(0)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); !errors.Is(err, ErrMFALocked) {
		t.Fatalf("not locked before the unlock: %v", err)
	}
	_, _, _, stepBefore := e.row()
	secretBefore := mustSecretEnc(t, e)

	had, err := e.db.ClearMFALock(e.user.ID)
	if err != nil || !had {
		t.Fatalf("ClearMFALock = %v, %v, want true", had, err)
	}
	f, level, lock, step := e.row()
	if f != 0 || level != 0 || lock != 0 {
		t.Errorf("failures %d, level %d, locked until %d after the unlock, want all zero", f, level, lock)
	}
	if step != stepBefore {
		t.Errorf("last_step moved from %d to %d: the unlock must not reopen a used code", stepBefore, step)
	}
	if string(mustSecretEnc(t, e)) != string(secretBefore) {
		t.Errorf("the unlock changed the sealed secret")
	}
	if st := e.status(); !st.Enabled || st.BackupCodesRemaining != 10 || !st.LockedUntil.IsZero() {
		t.Errorf("status after the unlock = %+v, want enabled, 10 codes, not locked", st)
	}
	if _, _, err := e.db.GetSession(sess, e.now); err != nil {
		t.Errorf("the unlock ended a session: %v", err)
	}
	var challenges int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_challenges WHERE user_id = ?", e.user.ID).Scan(&challenges); err != nil || challenges != 1 {
		t.Errorf("%d challenges after the unlock (%v), want the one that was there", challenges, err)
	}
	// And the account works again, with the lock length started over.
	e.advance(1)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Errorf("a right code after the unlock: %v", err)
	}
}

func TestClearingTheLockOfAnAccountWithoutMFAChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	had, err := e.db.ClearMFALock(e.user.ID)
	if err != nil || had {
		t.Errorf("ClearMFALock for an account without MFA = %v, %v, want false and no error", had, err)
	}
	if _, err := e.db.ClearMFALock(9999); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("ClearMFALock for an unknown account: %v, want sql.ErrNoRows", err)
	}
}

func TestClearingTheLockOfAPendingEnrollmentKeepsThePendingSecret(t *testing.T) {
	e := newMFAEnv(t)
	e.start()
	for i := 0; i < MFAMaxFailures; i++ {
		_ = e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, nil)
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); !errors.Is(err, ErrMFALocked) {
		t.Fatalf("confirm while locked: %v", err)
	}
	if had, err := e.db.ClearMFALock(e.user.ID); err != nil || !had {
		t.Fatalf("ClearMFALock = %v, %v", had, err)
	}
	if st := e.status(); !st.Pending || st.Enabled {
		t.Errorf("status = %+v, want the enrollment still pending", st)
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Errorf("confirm after the unlock: %v", err)
	}
}

// SF-1 prints how many accounts a reset will touch before doing it; that count
// is every row ResetAllMFA deletes, pending enrollments included.
func TestMFAAccountCountMatchesWhatResetAllWillDelete(t *testing.T) {
	e := newMFAEnv(t)
	if n, err := e.db.MFAAccountCount(); err != nil || n != 0 {
		t.Fatalf("count with nobody set up = %d, %v", n, err)
	}
	e.enroll()
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	if err := e.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, e.secret), testKeyID, e.now); err != nil {
		t.Fatal(err)
	}
	n, err := e.db.MFAAccountCount()
	if err != nil || n != 2 {
		t.Fatalf("count = %d, %v, want 2 (one enrolled, one pending)", n, err)
	}
	if got, err := e.db.ResetAllMFA(); err != nil || got != n {
		t.Errorf("ResetAllMFA = %d, %v, want the %d the count promised", got, err, n)
	}
}

// AC-E7 and the spec's note: mfa_enabled reaches every place a user is read.
func TestUsersCarryWhetherTwoStepVerificationIsOn(t *testing.T) {
	e := newMFAEnv(t)
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	tok := mustSession(t, e.db, "alice-tok", e.user.ID, e.now.Add(time.Hour))

	check := func(label string, want bool) {
		t.Helper()
		u, err := e.db.GetUser(e.user.ID)
		if err != nil || u.MFAEnabled != want {
			t.Errorf("%s: GetUser mfa_enabled = %v (%v), want %v", label, u.MFAEnabled, err, want)
		}
		u, _, err = e.db.GetUserCredentials("alice")
		if err != nil || u.MFAEnabled != want {
			t.Errorf("%s: GetUserCredentials mfa_enabled = %v (%v), want %v", label, u.MFAEnabled, err, want)
		}
		u, _, err = e.db.GetSession(tok, e.now)
		if err != nil || u.MFAEnabled != want {
			t.Errorf("%s: GetSession mfa_enabled = %v (%v), want %v", label, u.MFAEnabled, err, want)
		}
		list, err := e.db.ListUsers()
		if err != nil || len(list) != 2 || list[0].MFAEnabled != want || list[1].MFAEnabled {
			t.Errorf("%s: ListUsers = %+v (%v), want alice %v and bob false", label, list, err, want)
		}
		if b, _ := e.db.GetUser(bob.ID); b.MFAEnabled {
			t.Errorf("%s: bob shows MFA on", label)
		}
	}
	check("never set up", false)
	e.start()
	check("pending", false) // nothing is enforced until the confirmation
	e.advance(0)
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, tok); err != nil {
		t.Fatal(err)
	}
	check("on", true)
	e.advance(1)
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, tok, false); err != nil {
		t.Fatal(err)
	}
	check("off again", false)
}
