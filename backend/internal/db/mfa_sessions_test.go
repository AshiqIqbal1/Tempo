package db

import (
	"database/sql"
	"errors"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// Sessions and two-step verification. Turning it on or off ends the account's
// other sessions in the same transaction as the change, so there is no moment in
// which it is on and an old session lives, and a failure to end them undoes the
// change. A sign-in with the password alone writes its session only while the
// account has it off, so a sign-in that overlapped the confirmation cannot leave
// a session behind.

// session stores a session of u that lasts a day and returns its token hash.
func (e *mfaEnv) session(u models.User, name string) []byte {
	e.t.Helper()
	h := tokenHash(name)
	err := e.db.CreateSession(NewSession{TokenHash: h, UserID: u.ID, DeviceName: name, CreatedAt: e.now, ExpiresAt: e.now.Add(24 * time.Hour)})
	if err != nil {
		e.t.Fatalf("CreateSession(%s): %v", name, err)
	}
	return h
}

func (e *mfaEnv) alive(h []byte) bool {
	e.t.Helper()
	_, _, err := e.db.GetSession(h, e.now)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		e.t.Fatalf("GetSession: %v", err)
	}
	return err == nil
}

func (e *mfaEnv) backupCount() int {
	e.t.Helper()
	var n int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM mfa_backup_codes WHERE user_id = ?", e.user.ID).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

// sessionsCannotGo makes deleting a session fail, as a full disk would, and
// returns the function that puts it right.
func (e *mfaEnv) sessionsCannotGo() (repair func()) {
	e.t.Helper()
	if _, err := e.db.write.Exec(`CREATE TRIGGER test_sessions_cannot_go BEFORE DELETE ON sessions
		BEGIN SELECT RAISE(ABORT, 'simulated disk failure'); END`); err != nil {
		e.t.Fatal(err)
	}
	return func() {
		if _, err := e.db.write.Exec("DROP TRIGGER IF EXISTS test_sessions_cannot_go"); err != nil {
			e.t.Fatal(err)
		}
	}
}

// ---- confirming ----

func TestConfirmEndsTheOtherSessionsOfTheAccountAndNoOneElses(t *testing.T) {
	e := newMFAEnv(t)
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	bobs := e.session(bob, "bobs")
	e.start()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, phone); err != nil {
		t.Fatal(err)
	}
	if !e.alive(phone) {
		t.Errorf("the session that confirmed was ended")
	}
	if e.alive(tablet) {
		t.Errorf("another session of the account outlived the confirmation")
	}
	if !e.alive(bobs) {
		t.Errorf("a session of another account was ended")
	}
}

func TestConfirmWithNoSessionToKeepEndsEveryOne(t *testing.T) {
	e := newMFAEnv(t)
	phone := e.session(e.user, "phone")
	e.start()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	if e.alive(phone) {
		t.Errorf("a session survived a confirmation that kept none")
	}
}

// If the sessions cannot be ended nothing is turned on: no backup code exists, the
// code was not used up, the pending secret is still pending, and the same code
// confirms once the database works.
func TestAConfirmationThatCannotEndTheSessionsChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	e.start()
	repair := e.sessionsCannotGo()

	code := e.code()
	err := e.db.ConfirmMFAEnrollment(e.user.ID, code, backupHashes(10), e.now, e.open, phone)
	if err == nil || errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("confirm with sessions that cannot be ended: %v, want a failure that is not a wrong code", err)
	}
	if st := e.status(); st.Enabled {
		t.Errorf("two-step verification is on after a confirmation that failed")
	}
	if n := e.backupCount(); n != 0 {
		t.Errorf("%d backup codes stored by a confirmation that failed", n)
	}
	if f, _, _, last := e.row(); f != 0 || last != 0 {
		t.Errorf("failures %d, last step %d after the failed confirmation, want nothing counted or spent", f, last)
	}
	if !e.alive(phone) || !e.alive(tablet) {
		t.Errorf("a session was ended by a confirmation that failed")
	}

	repair()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, code, backupHashes(10), e.now, e.open, phone); err != nil {
		t.Fatalf("the same code once sessions can be ended: %v", err)
	}
	if e.alive(tablet) {
		t.Errorf("the tablet outlived the confirmation that worked")
	}
}

// Only a confirmation that happens ends sessions: a wrong code, a replayed one
// and a locked account leave everything as it was.
func TestAConfirmationThatDoesNotHappenEndsNoSessions(t *testing.T) {
	e := newMFAEnv(t)
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	e.start()
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, phone); !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("wrong code: %v", err)
	}
	for i := 1; i < MFAMaxFailures; i++ {
		_ = e.db.ConfirmMFAEnrollment(e.user.ID, e.wrong(), backupHashes(10), e.now, e.open, phone)
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, phone); !errors.Is(err, ErrMFALocked) {
		t.Fatalf("right code while locked: %v, want ErrMFALocked", err)
	}
	if !e.alive(phone) || !e.alive(tablet) {
		t.Errorf("a session was ended by a confirmation that did not happen")
	}
}

// ---- disabling ----

func TestDisableEndsTheOtherSessionsOfTheAccountAndNoOneElses(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	bobs := e.session(bob, "bobs")
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, phone, false); err != nil {
		t.Fatal(err)
	}
	if !e.alive(phone) || e.alive(tablet) || !e.alive(bobs) {
		t.Errorf("after disabling: phone alive %v, tablet alive %v, another account's alive %v; want true false true",
			e.alive(phone), e.alive(tablet), e.alive(bobs))
	}
}

func TestADisableThatCannotEndTheSessionsChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	repair := e.sessionsCannotGo()

	code := e.code()
	err := e.db.DisableMFA(e.user.ID, code, e.now, e.open, phone, false)
	if err == nil || errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("disable with sessions that cannot be ended: %v, want a failure that is not a wrong code", err)
	}
	if st := e.status(); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status after the failed disable = %+v, want still on with 10 backup codes", st)
	}
	if _, _, _, last := e.row(); last != totp.Step(e.now)-1 {
		t.Errorf("last step = %d: the code of the failed disable was used up", last)
	}
	if !e.alive(phone) || !e.alive(tablet) {
		t.Errorf("a session was ended by a disable that failed")
	}

	repair()
	if err := e.db.DisableMFA(e.user.ID, code, e.now, e.open, phone, false); err != nil {
		t.Fatalf("the same code once sessions can be ended: %v", err)
	}
	if e.alive(tablet) {
		t.Errorf("the tablet outlived the disable that worked")
	}
}

func TestADisableThatDoesNotHappenEndsNoSessions(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	phone, tablet := e.session(e.user, "phone"), e.session(e.user, "tablet")
	if err := e.db.DisableMFA(e.user.ID, e.wrong(), e.now, e.open, phone, false); !errors.Is(err, ErrMFAInvalidCode) {
		t.Fatalf("wrong code: %v", err)
	}
	if !e.alive(phone) || !e.alive(tablet) {
		t.Errorf("a wrong code at disable ended a session")
	}
}

// ---- the password-only session ----

func TestAPasswordOnlySessionIsWrittenOnlyWhileTwoStepIsOff(t *testing.T) {
	e := newMFAEnv(t)
	bob := mustUser(t, e.db, "bob", models.RoleUser)
	newSession := func(u models.User, name string) NewSession {
		return NewSession{TokenHash: tokenHash(name), UserID: u.ID, DeviceName: name, CreatedAt: e.now, ExpiresAt: e.now.Add(24 * time.Hour)}
	}
	insert := func(u models.User, name string) bool {
		t.Helper()
		ok, err := e.db.CreatePasswordSession(newSession(u, name), "hash-of-"+u.Username)
		if err != nil {
			t.Fatalf("CreatePasswordSession(%s): %v", name, err)
		}
		return ok
	}

	if !insert(e.user, "while-off") || !e.alive(tokenHash("while-off")) {
		t.Fatalf("no session for an account with two-step verification off")
	}
	e.start() // started and not confirmed does not count
	if !insert(e.user, "while-pending") || !e.alive(tokenHash("while-pending")) {
		t.Fatalf("no session for an account whose setup is only pending")
	}
	if err := e.db.ConfirmMFAEnrollment(e.user.ID, e.code(), backupHashes(10), e.now, e.open, nil); err != nil {
		t.Fatal(err)
	}
	if insert(e.user, "while-on") || e.alive(tokenHash("while-on")) {
		t.Errorf("a password-only session was written for an account with two-step verification on")
	}
	if !insert(bob, "bobs") {
		t.Errorf("an account without it was refused because another account has it")
	}
	e.advance(1)
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); err != nil {
		t.Fatal(err)
	}
	if !insert(e.user, "after-off") || !e.alive(tokenHash("after-off")) {
		t.Errorf("no session once two-step verification was turned off again")
	}
}

// A refused insert writes nothing at all, and an unrelated failure is an error,
// not a quiet "refused".
func TestAPasswordOnlySessionRefusedLeavesNoRow(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	ok, err := e.db.CreatePasswordSession(NewSession{TokenHash: tokenHash("x"), UserID: e.user.ID, CreatedAt: e.now, ExpiresAt: e.now.Add(time.Hour)}, "hash-of-alice")
	if ok || err != nil {
		t.Fatalf("CreatePasswordSession = %v, %v, want false and no error", ok, err)
	}
	var n int
	if err := e.db.read.QueryRow("SELECT COUNT(*) FROM sessions WHERE user_id = ?", e.user.ID).Scan(&n); err != nil || n != 0 {
		t.Errorf("%d session rows (err %v), want none", n, err)
	}
	if _, err := e.db.CreatePasswordSession(NewSession{TokenHash: tokenHash("x"), UserID: 9999, CreatedAt: e.now, ExpiresAt: e.now.Add(time.Hour)}, "hash-of-alice"); err == nil {
		t.Errorf("a session for an account that does not exist was written")
	}
}

// ---- the user a failed challenge belongs to ----

// An administrator reads the log lines about a wrong code or a clock that is
// behind, so the store says whose challenge it was once it has found one, and
// says nothing about an account for a challenge it cannot find.
func TestAChallengeFailureNamesTheAccountOnceTheChallengeIsFound(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	challenge := func(name string) []byte {
		h := tokenHash(name)
		if _, err := e.db.CreateMFAChallenge(h, e.user.ID, "hash-of-alice", e.now); err != nil {
			t.Fatal(err)
		}
		return h
	}

	id, _, err := e.db.VerifyMFAChallenge(challenge("c1"), e.wrong(), e.now, e.open, e.anySession())
	if !errors.Is(err, ErrMFAInvalidCode) || id != e.user.ID {
		t.Errorf("a wrong code: user %d, %v, want user %d and a wrong code", id, err, e.user.ID)
	}

	e.advance(120)
	if _, err := e.db.VerifyMFA(e.user.ID, e.code(), e.now, e.open); err != nil {
		t.Fatal(err)
	}
	e.advance(-120) // the server clock steps back
	id, _, err = e.db.VerifyMFAChallenge(challenge("c2"), e.code(), e.now, e.open, e.anySession())
	if !errors.Is(err, ErrMFAClockBehind) || id != e.user.ID {
		t.Errorf("a clock that is behind: user %d, %v, want user %d and the clock error", id, err, e.user.ID)
	}

	e.advance(121)
	e.fail(MFAMaxFailures)
	id, _, err = e.db.VerifyMFAChallenge(challenge("c3"), e.code(), e.now, e.open, e.anySession())
	if !errors.Is(err, ErrMFALocked) || id != e.user.ID {
		t.Errorf("a locked account: user %d, %v, want user %d and a lock", id, err, e.user.ID)
	}

	id, _, err = e.db.VerifyMFAChallenge(tokenHash("no-such-challenge"), e.code(), e.now, e.open, e.anySession())
	if !errors.Is(err, ErrMFAChallengeInvalid) || id != 0 {
		t.Errorf("an unknown challenge: user %d, %v, want user 0 and an invalid challenge", id, err)
	}
	id, _, err = e.db.VerifyMFAChallenge(challenge("c4"), e.code(), e.now.Add(MFAChallengeTTL), e.open, e.anySession())
	if !errors.Is(err, ErrMFAChallengeInvalid) || id != 0 {
		t.Errorf("an expired challenge: user %d, %v, want user 0 and an invalid challenge", id, err)
	}
}
