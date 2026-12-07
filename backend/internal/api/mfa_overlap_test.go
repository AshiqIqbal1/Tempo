package api

import (
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// What happens when a sign-in and a change to two-step verification overlap, and
// when the change cannot finish. The password check is slow, so a sign-in reads
// the account, waits for it, and only then writes its session: two-step
// verification can be turned on in between.

// reached fails the test instead of hanging when a goroutine never gets there.
func reached(t *testing.T, ch <-chan struct{}, what string) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(15 * time.Second):
		t.Fatalf("timed out waiting for %s", what)
	}
}

// B1: someone who has the password signs in while the owner turns two-step
// verification on. The password check read an account with it off, and the
// session is written after the confirmation has ended the other sessions. That
// session must not exist: the confirmation is what shuts the password holder out.
func TestASignInThatOverlapsTheConfirmationGetsNoSession(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()

	gate := e.hasher.hold(t)
	late := make(chan *httptest.ResponseRecorder, 1)
	go func() { late <- e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...) }()
	reached(t, gate.reached, "the sign-in's password check")

	// The password was right and two-step verification was off when it was read.
	// Now the owner turns it on, which signs out everyone else.
	if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())); rec.Code != http.StatusOK {
		t.Fatalf("confirm: %d %s", rec.Code, rec.Body.String())
	}
	gate.let()

	rec := <-late
	c := dec[challengeReply](t, rec)
	if rec.Code != http.StatusUnauthorized || c.Error.Code != "mfa_required" || c.MFAToken == "" {
		t.Fatalf("the sign-in that overlapped the confirmation got %d %s, want 401 mfa_required with a challenge", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), `"token"`) {
		t.Errorf("the reply carries a session token: %s", rec.Body.String())
	}
	if n := e.sessionCount(a.user.ID); n != 1 {
		t.Errorf("%d sessions after the confirmation, want only the one that confirmed", n)
	}
	// What the password holder is left with is the code step, as for any sign-in.
	assertError(t, a.step2(c.MFAToken, "code", a.wrong()), http.StatusUnauthorized, "invalid_code")
	if rec := a.step2(c.MFAToken, "code", a.fresh()); rec.Code != http.StatusOK {
		t.Errorf("the owner's right code at that challenge: %d %s", rec.Code, rec.Body.String())
	}
}

// The other direction needs no special care, and must keep working: a sign-in
// whose password check overlaps a confirmation that fails is an ordinary sign-in.
func TestASignInThatOverlapsAFailedConfirmationStillGetsASession(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()

	gate := e.hasher.hold(t)
	late := make(chan *httptest.ResponseRecorder, 1)
	go func() { late <- e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...) }()
	reached(t, gate.reached, "the sign-in's password check")
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	gate.let()

	s := decodeSession(t, <-late, http.StatusOK)
	if s.User.MFAEnabled {
		t.Errorf("the session says two-step verification is on, but it never was")
	}
}

// The turning-off direction: the password check read an account with two-step
// verification on, and it is off by the time the challenge would be made. The
// password was then the whole sign-in, so it gets a session, as any account
// without it does.
func TestASignInThatOverlapsTurningItOffGetsASession(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()

	gate := e.hasher.hold(t)
	late := make(chan *httptest.ResponseRecorder, 1)
	go func() { late <- e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...) }()
	reached(t, gate.reached, "the sign-in's password check")
	if rec := a.post("/me/mfa/disable", jsonBody("password", mfaPW, "code", a.code())); rec.Code != http.StatusNoContent {
		t.Fatalf("disable: %d %s", rec.Code, rec.Body.String())
	}
	gate.let()

	s := decodeSession(t, <-late, http.StatusOK)
	if s.User.MFAEnabled {
		t.Errorf("the session reply says mfa_enabled = true for an account that has it off")
	}
	if rec := e.get(mfaAPI+"/me", bearer(s.Token)...); rec.Code != http.StatusOK || dec[map[string]any](t, rec)["mfa_enabled"] != false {
		t.Errorf("GET /me with the new session: %d %s, want 200 with mfa_enabled false", rec.Code, rec.Body.String())
	}
}

// flipStore says what a database would in the one instant in which an account's
// two-step verification is off when the challenge is made and on again when the
// session would be written.
type flipStore struct{ Store }

func (flipStore) CreateMFAChallenge([]byte, int64, string, time.Time) (time.Time, error) {
	return time.Time{}, db.ErrMFANotEnabled
}

func (flipStore) CreatePasswordSession(db.NewSession, string) (bool, error) { return false, nil }

// Nothing is issued then, and the person signs in again: never a session, and
// never a challenge nobody stored.
func TestASignInThatFlipsTwiceInOneInstantIssuesNothing(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return flipStore{d} }))
	a := e.newMFAAccount(aliceName)
	a.enroll()
	rec := e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...)
	assertError(t, rec, http.StatusUnauthorized, "mfa_challenge_expired")
	if strings.Contains(rec.Body.String(), `"token"`) || strings.Contains(rec.Body.String(), "mfa_token") {
		t.Errorf("the reply carries a session or a challenge: %s", rec.Body.String())
	}
}

// A failing store is an error, not a quiet refusal that falls through to a
// challenge.
func TestAStoreFailureWritingThePasswordSessionIsAnError(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return brokenPasswordSession{d} }))
	e.newMFAAccount(aliceName)
	assertError(t, e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...), http.StatusInternalServerError, "internal_error")
}

type brokenPasswordSession struct{ Store }

func (brokenPasswordSession) CreatePasswordSession(db.NewSession, string) (bool, error) {
	return false, errors.New("disk full")
}

// The same thing without a gate: sign-ins running as fast as they can while the
// confirmation happens. Whichever way each one falls, the account ends up with
// the one session that confirmed, and every sign-in gets a session (before the
// confirmation, which then ended it) or the challenge (after).
func TestSignInsRunningDuringTheConfirmationLeaveNoSessionBehind(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()

	var (
		wg      sync.WaitGroup
		stop    = make(chan struct{})
		done    atomic.Int32
		strange atomic.Value // the first reply that was neither a session nor the challenge
	)
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				select {
				case <-stop:
					return
				default:
				}
				rec := e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...)
				ok := rec.Code == http.StatusOK || (rec.Code == http.StatusUnauthorized && strings.Contains(rec.Body.String(), "mfa_required"))
				if !ok {
					strange.CompareAndSwap(nil, fmt.Sprintf("%d %s", rec.Code, rec.Body.String()))
				}
				done.Add(1)
			}
		}()
	}
	until := func(n int32) {
		deadline := time.Now().Add(20 * time.Second)
		for done.Load() < n {
			if time.Now().After(deadline) {
				close(stop)
				wg.Wait()
				t.Fatalf("only %d sign-ins finished", done.Load())
			}
			time.Sleep(time.Millisecond)
		}
	}
	until(30)
	if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())); rec.Code != http.StatusOK {
		close(stop)
		wg.Wait()
		t.Fatalf("confirm: %d %s", rec.Code, rec.Body.String())
	}
	until(done.Load() + 30)
	close(stop)
	wg.Wait()

	if v := strange.Load(); v != nil {
		t.Errorf("a sign-in got neither a session nor the challenge: %v", v)
	}
	if n := e.sessionCount(a.user.ID); n != 1 {
		t.Errorf("%d sessions of the account after the confirmation, want only the one that confirmed", n)
	}
}

// failSessionDeletes makes every delete of a session row fail, as a full disk or
// a busy database would, using a second connection to the same file. The
// returned function puts it right.
func failSessionDeletes(t *testing.T, e *testEnv) (repair func()) {
	t.Helper()
	raw, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = raw.Close() })
	if _, err := raw.Exec(`CREATE TRIGGER test_sessions_cannot_go BEFORE DELETE ON sessions
		BEGIN SELECT RAISE(ABORT, 'simulated disk failure'); END`); err != nil {
		t.Fatal(err)
	}
	repair = func() {
		if _, err := raw.Exec("DROP TRIGGER IF EXISTS test_sessions_cannot_go"); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(repair)
	return repair
}

// sessionCount is how many sessions an account has right now.
func (e *testEnv) sessionCount(userID int64) int {
	e.t.Helper()
	raw, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		e.t.Fatal(err)
	}
	defer raw.Close()
	var n int
	if err := raw.QueryRow("SELECT COUNT(*) FROM sessions WHERE user_id = ?", userID).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

// SF-A: turning two-step verification on signs out the other sessions as part
// of the same change. If they cannot be signed out, nothing was turned on, no
// backup code was shown, and the person can try again with the same code.
func TestAConfirmationThatCannotEndTheOtherSessionsTurnsNothingOn(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	tablet := e.login(aliceName, mfaPW)
	a.start()
	repair := failSessionDeletes(t, e)

	code := a.code()
	rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", code))
	assertError(t, rec, http.StatusInternalServerError, "internal_error")
	if strings.Contains(rec.Body.String(), "backup_codes") {
		t.Errorf("backup codes were shown for a change that did not happen: %s", rec.Body.String())
	}
	if st := a.status(); st.Enabled || st.BackupCodesRemaining != 0 {
		t.Errorf("status after the failed confirmation = %+v, want off with no backup codes", st)
	}
	if rec := e.get(mfaAPI+"/me", bearer(tablet.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the other session after the failed confirmation: %d, want untouched", rec.Code)
	}
	if rec := e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...); rec.Code != http.StatusOK {
		t.Errorf("a password sign-in after the failed confirmation: %d, want 200 because it is still off", rec.Code)
	}

	repair()
	rec = a.post("/me/mfa/enroll/confirm", jsonBody("code", code))
	if rec.Code != http.StatusOK {
		t.Fatalf("the same code once the database works: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.get(mfaAPI+"/me", bearer(tablet.Token)...), http.StatusUnauthorized, "session_expired")
}

// SF-A for turning it off: the other sessions end with it, or it stays on.
func TestADisableThatCannotEndTheOtherSessionsTurnsNothingOff(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	phone := a.signIn(a.code())
	repair := failSessionDeletes(t, e)

	code := a.fresh()
	rec := a.post("/me/mfa/disable", jsonBody("password", mfaPW, "code", code))
	assertError(t, rec, http.StatusInternalServerError, "internal_error")
	if st := a.status(); !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Errorf("status after the failed disable = %+v, want still on with its 10 backup codes", st)
	}
	if rec := e.get(mfaAPI+"/me", bearer(phone.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the other session after the failed disable: %d, want untouched", rec.Code)
	}
	a.challenge() // a password sign-in still needs the code

	repair()
	if rec := a.post("/me/mfa/disable", jsonBody("password", mfaPW, "code", code)); rec.Code != http.StatusNoContent {
		t.Fatalf("the same code once the database works: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.get(mfaAPI+"/me", bearer(phone.Token)...), http.StatusUnauthorized, "session_expired")
}

// N-1 and the clock warning: an administrator reads these lines to tell a clock
// that stepped back from guessing, so each must say whose code it was, on every
// route a code can arrive by.
func TestTheClockBehindWarningNamesTheAccountOnEveryRoute(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	e.clock.Advance(time.Hour)
	a.signIn(a.code()) // a code an hour on is accepted, then the server's clock steps back
	e.clock.Advance(-time.Hour)

	assertError(t, a.step2(a.challenge(), "code", a.code()), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", mfaPW, "code", a.code())), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", mfaPW, "code", a.code())), http.StatusUnauthorized, "invalid_code")

	var lines []map[string]any
	for _, entry := range e.logs.entries(t) {
		if strings.Contains(fmt.Sprint(entry["msg"]), "clock is behind") {
			lines = append(lines, entry)
		}
	}
	if len(lines) != 3 {
		t.Fatalf("%d clock warnings, want one for the sign-in, one for disable and one for the backup codes:\n%s", len(lines), e.logs.String())
	}
	for i, l := range lines {
		if got := fmt.Sprint(l["user_id"]); got != strconv.FormatInt(a.user.ID, 10) {
			t.Errorf("clock warning %d has user_id %q, want %d: %v", i+1, got, a.user.ID, l)
		}
		if l["level"] != "WARN" {
			t.Errorf("clock warning %d logged at %v, want WARN", i+1, l["level"])
		}
	}
	// And none of it counted against the account.
	if rec := a.step2(a.challenge(), "backup_code", a.backups[0]); rec.Code != http.StatusOK {
		t.Errorf("a backup code while the clock is behind: %d %s", rec.Code, rec.Body.String())
	}
}

// Someone who has the password and a challenge for the code step is shut out by
// a new password, whichever path sets it.
func TestANewPasswordEndsASignInWaitingForItsCode(t *testing.T) {
	cases := []struct {
		name   string
		change func(e *testEnv, a *mfaAccount) *httptest.ResponseRecorder
		want   int
	}{
		{"the owner's change", func(e *testEnv, a *mfaAccount) *httptest.ResponseRecorder {
			return a.post("/me/password", jsonBody("current_password", mfaPW, "new_password", "a-new-password-9"))
		}, http.StatusNoContent},
		{"an administrator's reset", func(e *testEnv, a *mfaAccount) *httptest.ResponseRecorder {
			return e.sendJSON(http.MethodPatch, fmt.Sprintf("%s/users/%d", mfaAPI, a.user.ID), `{"password":"a-new-password-9","admin_password":"`+adminPassword+`"}`, bearer(e.adminToken)...)
		}, http.StatusOK},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			a := e.newMFAAccount(aliceName)
			a.enroll()
			stolen := a.challenge()
			if rec := tc.change(e, a); rec.Code != tc.want {
				t.Fatalf("password change: %d %s", rec.Code, rec.Body.String())
			}
			assertError(t, a.step2(stolen, "code", a.fresh()), http.StatusUnauthorized, "mfa_challenge_expired")
		})
	}
}
