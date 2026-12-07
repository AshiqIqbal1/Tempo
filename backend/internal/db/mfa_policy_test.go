package db

import (
	"database/sql"
	"errors"
	"strconv"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// The administrator policy and the administrator's reset, at the store. The
// lesson of the sign-in overlap applies here too: a check that decides what a
// request may do must be made in the same transaction as the change it allows,
// not before it. Turning two-step verification off is refused for an admin
// inside the transaction that would turn it off, and the administrator who
// resets someone else is checked, as a live admin session, inside the
// transaction that does the reset.

// raw runs a statement as a second connection would, for a state the store has
// no method for (a role that changes, a row removed behind the store's back).
func (e *mfaEnv) raw(query string, args ...any) {
	e.t.Helper()
	if _, err := e.db.write.Exec(query, args...); err != nil {
		e.t.Fatalf("%s: %v", query, err)
	}
}

// adminEnrolled makes the environment's account an admin who has two-step
// verification on.
func (e *mfaEnv) adminEnrolled() {
	e.t.Helper()
	e.raw("UPDATE users SET role = 'admin' WHERE id = ?", e.user.ID)
	e.user.Role = models.RoleAdmin
	e.enroll()
}

func (e *mfaEnv) lastStep() int64 {
	e.t.Helper()
	_, _, _, step := e.row()
	return step
}

// ---- disabling under the policy ----

func TestDisableRefusesAnAdminWhenTheCallerAsksForThePolicyAndChangesNothing(t *testing.T) {
	e := newMFAEnv(t)
	e.adminEnrolled()
	before := e.lastStep()

	for name, code := range map[string]MFACode{"a right code": e.code(), "a wrong code": e.wrong(), "a backup code": backupCodeOf(0)} {
		err := e.db.DisableMFA(e.user.ID, code, e.now, e.open, nil, true)
		if !errors.Is(err, ErrMFARequiredByPolicy) {
			t.Errorf("%s: err = %v, want ErrMFARequiredByPolicy", name, err)
		}
	}
	if !e.status().Enabled || e.status().BackupCodesRemaining != 10 {
		t.Errorf("a refused disable changed the account: %+v", e.status())
	}
	if f, level, locked, step := e.row(); f != 0 || level != 0 || locked != 0 || step != before {
		t.Errorf("a refused disable counted or spent something: failures=%d level=%d locked=%d step=%d (was %d)", f, level, locked, step, before)
	}
	// The right code was not spent, so it still does what it is for.
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, false); err != nil {
		t.Errorf("the same code with no policy asked for: %v", err)
	}
	if e.status().Enabled {
		t.Errorf("still on after a disable that was allowed")
	}
}

func TestDisableWithThePolicyAskedForStillWorksForARegularUser(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, true); err != nil {
		t.Fatalf("a regular user under the policy: %v", err)
	}
	if e.status().Enabled {
		t.Errorf("still on")
	}
}

// The role is read in the disable transaction, not taken from whoever asked
// earlier: an account that became an admin since the request was checked is
// refused.
func TestTheRoleIsReadInsideTheDisableTransaction(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll() // a regular user
	e.raw("UPDATE users SET role = 'admin' WHERE id = ?", e.user.ID)
	if err := e.db.DisableMFA(e.user.ID, e.code(), e.now, e.open, nil, true); !errors.Is(err, ErrMFARequiredByPolicy) {
		t.Fatalf("a user promoted before the transaction: err = %v, want ErrMFARequiredByPolicy", err)
	}
	if !e.status().Enabled {
		t.Errorf("it was turned off")
	}
}

func TestDisableForAnAccountThatIsGoneIsNoRowsEvenUnderThePolicy(t *testing.T) {
	e := newMFAEnv(t)
	if err := e.db.DisableMFA(9999, e.code(), e.now, e.open, nil, true); err == nil {
		t.Fatalf("no error for an account that does not exist")
	}
}

// ---- the administrator's reset ----

// resetWorld has an acting admin with a session, an enrolled target with two
// sessions, and a bystander with one.
type resetWorld struct {
	*mfaEnv
	admin          models.User
	actorSession   []byte
	target         models.User
	targetSessions [][]byte
	bystander      models.User
}

func newResetWorld(t *testing.T) *resetWorld {
	t.Helper()
	e := newMFAEnv(t)
	w := &resetWorld{mfaEnv: e}
	w.admin = mustAdmin(t, e.db, "root")
	w.actorSession = e.session(w.admin, "actor")
	// alice (the environment's account) is the target.
	w.target = e.user
	e.enroll()
	w.targetSessions = [][]byte{e.session(w.target, "phone"), e.session(w.target, "tablet")}
	w.bystander = mustUser(t, e.db, "bob", models.RoleUser)
	e.session(w.bystander, "bobs")
	return w
}

func (w *resetWorld) actor(needsMFA bool) AdminActor {
	return AdminActor{UserID: w.admin.ID, Session: w.actorSession, NeedsMFA: needsMFA}
}

func (w *resetWorld) targetUntouched() {
	w.t.Helper()
	if !w.status().Enabled {
		w.t.Errorf("the target's two-step verification was turned off")
	}
	for i, h := range w.targetSessions {
		if !w.alive(h) {
			w.t.Errorf("session %d of the target was ended", i)
		}
	}
}

func TestAnAdminResetTurnsTheTargetOffAndEndsOnlyTheTargetsSessions(t *testing.T) {
	w := newResetWorld(t)
	had, err := w.db.ResetMFAAs(w.actor(false), w.target.ID, w.now)
	if err != nil || !had {
		t.Fatalf("ResetMFAAs = %v, %v", had, err)
	}
	if w.status().Enabled || w.backupCount() != 0 {
		t.Errorf("the target still has two-step verification: %+v, %d backup codes", w.status(), w.backupCount())
	}
	for i, h := range w.targetSessions {
		if w.alive(h) {
			t.Errorf("session %d of the target survived the reset", i)
		}
	}
	if !w.alive(w.actorSession) {
		t.Errorf("the acting admin's session was ended")
	}
	if _, _, err := w.db.GetSession(tokenHash("bobs"), w.now); err != nil {
		t.Errorf("a bystander's session was ended: %v", err)
	}
}

func TestAResetClearsTheTargetsLockAndChallengesToo(t *testing.T) {
	w := newResetWorld(t)
	if _, err := w.db.CreateMFAChallenge(tokenHash("challenge"), w.target.ID, "hash-of-alice", w.now); err != nil {
		t.Fatal(err)
	}
	w.fail(MFAMaxFailures)
	if w.status().LockedUntil.IsZero() {
		t.Fatalf("the setup is not locked before the reset")
	}
	if _, err := w.db.ResetMFAAs(w.actor(false), w.target.ID, w.now); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := w.db.read.QueryRow("SELECT COUNT(*) FROM mfa_challenges WHERE user_id = ?", w.target.ID).Scan(&n); err != nil || n != 0 {
		t.Errorf("%d challenges left, err %v", n, err)
	}
	if st := w.status(); !st.LockedUntil.IsZero() || st.Enabled {
		t.Errorf("status after the reset: %+v", st)
	}
}

func TestAResetOfAnAccountWithNothingSetUpChangesNothing(t *testing.T) {
	w := newResetWorld(t)
	bob := w.bystander
	bobSession := tokenHash("bobs")
	had, err := w.db.ResetMFAAs(w.actor(false), bob.ID, w.now)
	if err != nil || had {
		t.Fatalf("ResetMFAAs = %v, %v, want false and no error", had, err)
	}
	if _, _, err := w.db.GetSession(bobSession, w.now); err != nil {
		t.Errorf("a reset that had nothing to do ended the account's sessions: %v", err)
	}
}

// A setup that was started and not confirmed is not two-step verification: there
// is nothing an administrator could be asked to take away, and the account's
// sessions are not worth ending for it. The reset says there was nothing, and
// changes nothing, the pending setup and the sessions included.
func TestAResetOfAPendingSetupHasNothingToResetAndChangesNothing(t *testing.T) {
	w := newResetWorld(t)
	bob := w.bystander
	if err := w.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, w.secret), testKeyID, w.now); err != nil {
		t.Fatal(err)
	}
	had, err := w.db.ResetMFAAs(w.actor(false), bob.ID, w.now)
	if err != nil || had {
		t.Fatalf("ResetMFAAs = %v, %v, want false and no error", had, err)
	}
	st, err := w.db.GetMFAStatus(bob.ID, w.now)
	if err != nil || !st.Pending || st.Enabled {
		t.Errorf("the pending setup was touched: %+v, %v", st, err)
	}
	if !w.alive(tokenHash("bobs")) {
		t.Errorf("a reset that had nothing to do ended the account's sessions")
	}
}

// The command line is the operator's way in and clears whatever there is, a
// pending setup included.
func TestTheOperatorsResetStillClearsAPendingSetup(t *testing.T) {
	w := newResetWorld(t)
	bob := w.bystander
	if err := w.db.StartMFAEnrollment(bob.ID, fakeSeal(bob.ID, testKeyID, w.secret), testKeyID, w.now); err != nil {
		t.Fatal(err)
	}
	had, err := w.db.ResetMFA(bob.ID)
	if err != nil || !had {
		t.Fatalf("ResetMFA = %v, %v, want true", had, err)
	}
	if st, err := w.db.GetMFAStatus(bob.ID, w.now); err != nil || st.Pending || st.Enabled {
		t.Errorf("status = %+v, %v", st, err)
	}
}

// An administrator's reset of their own account is refused by the store as well
// as by the handler, before anything is changed, so that a caller that forgot
// the handler's check could not use the reset to get around the code that
// turning it off asks for.
func TestTheStoreRefusesAnAdminsResetOfTheirOwnAccount(t *testing.T) {
	w := newResetWorld(t)
	w.raw("INSERT INTO user_mfa (user_id, secret_enc, key_id, created_at, confirmed_at) VALUES (?, x'00', 'k1', ?, ?)",
		w.admin.ID, w.now.Unix(), w.now.Unix())
	other := w.session(w.admin, "second-device")
	for _, needsMFA := range []bool{false, true} {
		had, err := w.db.ResetMFAAs(w.actor(needsMFA), w.admin.ID, w.now)
		if !errors.Is(err, ErrActorIsTarget) || had {
			t.Fatalf("needsMFA=%v: ResetMFAAs = %v, %v, want ErrActorIsTarget", needsMFA, had, err)
		}
	}
	st, err := w.db.GetMFAStatus(w.admin.ID, w.now)
	if err != nil || !st.Enabled {
		t.Errorf("the admin's two-step verification was removed: %+v, %v", st, err)
	}
	if !w.alive(w.actorSession) || !w.alive(other) {
		t.Errorf("the admin's sessions were ended by a refused reset")
	}
}

func TestAResetOfAnUnknownAccountIsNoRows(t *testing.T) {
	w := newResetWorld(t)
	if _, err := w.db.ResetMFAAs(w.actor(false), 9999, w.now); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("err = %v, want sql.ErrNoRows", err)
	}
}

func TestAResetKeepsThePasswordTheRoleAndTheDisabledState(t *testing.T) {
	w := newResetWorld(t)
	w.raw("UPDATE users SET role = 'admin' WHERE id = ?", w.target.ID)
	w.raw("UPDATE users SET disabled_at = ? WHERE id = ?", w.now.Unix(), w.target.ID)
	_, hashBefore, err := w.db.GetUserCredentials(w.target.Username)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.db.ResetMFAAs(w.actor(false), w.target.ID, w.now); err != nil {
		t.Fatal(err)
	}
	u, hashAfter, err := w.db.GetUserCredentials(w.target.Username)
	if err != nil {
		t.Fatal(err)
	}
	if hashAfter != hashBefore || u.Role != models.RoleAdmin || !u.Disabled || u.MFAEnabled {
		t.Errorf("after the reset: hash changed %v, role %q, disabled %v, mfa %v", hashAfter != hashBefore, u.Role, u.Disabled, u.MFAEnabled)
	}
}

// The acting session is checked inside the reset's transaction. Each of these
// is a way for the actor to stop being allowed after the request was
// authorised, and none of them may do anything to the target.
func TestAResetNeedsALiveAdminSessionAtTheMomentOfTheReset(t *testing.T) {
	tests := []struct {
		name  string
		setup func(w *resetWorld, a *AdminActor)
		want  error
	}{
		{"session ended", func(w *resetWorld, _ *AdminActor) {
			if err := w.db.DeleteSession(w.actorSession); err != nil {
				t.Fatal(err)
			}
		}, ErrActorGone},
		{"session expired", func(w *resetWorld, _ *AdminActor) {
			w.raw("UPDATE sessions SET expires_at = ? WHERE token_hash = ?", w.now.Unix(), w.actorSession)
		}, ErrActorGone},
		{"actor disabled", func(w *resetWorld, _ *AdminActor) {
			w.raw("UPDATE users SET disabled_at = ? WHERE id = ?", w.now.Unix(), w.admin.ID)
		}, ErrActorGone},
		{"actor deleted", func(w *resetWorld, _ *AdminActor) {
			w.raw("DELETE FROM users WHERE id = ?", w.admin.ID)
		}, ErrActorGone},
		{"session of someone else", func(w *resetWorld, a *AdminActor) { a.UserID = w.bystander.ID }, ErrActorGone},
		{"no session given", func(_ *resetWorld, a *AdminActor) { a.Session = nil }, ErrActorGone},
		{"actor no longer an admin", func(w *resetWorld, _ *AdminActor) {
			w.raw("UPDATE users SET role = 'user' WHERE id = ?", w.admin.ID)
		}, ErrActorNotAdmin},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			w := newResetWorld(t)
			actor := w.actor(false)
			tt.setup(w, &actor)
			if _, err := w.db.ResetMFAAs(actor, w.target.ID, w.now); !errors.Is(err, tt.want) {
				t.Fatalf("err = %v, want %v", err, tt.want)
			}
			w.targetUntouched()
		})
	}
}

// Under the policy the acting admin must have two-step verification on at the
// moment of the reset: an admin who was reset a moment ago is restricted, and a
// request that was authorised before that does not get to reset anyone.
func TestAResetUnderThePolicyNeedsTheActingAdminToHaveTwoStepOn(t *testing.T) {
	w := newResetWorld(t)
	if _, err := w.db.ResetMFAAs(w.actor(true), w.target.ID, w.now); !errors.Is(err, ErrActorMustEnroll) {
		t.Fatalf("an admin without two-step verification: err = %v, want ErrActorMustEnroll", err)
	}
	w.targetUntouched()

	// A setup that is only pending does not count.
	if err := w.db.StartMFAEnrollment(w.admin.ID, fakeSeal(w.admin.ID, testKeyID, w.secret), testKeyID, w.now); err != nil {
		t.Fatal(err)
	}
	if _, err := w.db.ResetMFAAs(w.actor(true), w.target.ID, w.now); !errors.Is(err, ErrActorMustEnroll) {
		t.Fatalf("a pending setup: err = %v, want ErrActorMustEnroll", err)
	}
	w.targetUntouched()

	// Without the policy the same admin may reset.
	if had, err := w.db.ResetMFAAs(w.actor(false), w.target.ID, w.now); err != nil || !had {
		t.Fatalf("no policy: %v, %v", had, err)
	}
}

func TestAResetUnderThePolicyWorksForAnAdminWhoHasItOn(t *testing.T) {
	w := newResetWorld(t)
	// The acting admin has a finished setup (the secret is not needed to be one).
	w.raw("INSERT INTO user_mfa (user_id, secret_enc, key_id, created_at, confirmed_at) VALUES (?, x'00', 'k1', ?, ?)",
		w.admin.ID, w.now.Unix(), w.now.Unix())
	if had, err := w.db.ResetMFAAs(w.actor(true), w.target.ID, w.now); err != nil || !had {
		t.Fatalf("ResetMFAAs = %v, %v", had, err)
	}
	if !w.alive(w.actorSession) {
		t.Errorf("the acting admin's session was ended")
	}
}

// The actor check and the reset are one transaction: many resets racing the end
// of the acting session each either complete or are refused, and one that began
// after the session ended never succeeds. Nothing is half done: a target whose
// reset was refused is still set up, and one whose reset went through is not.
func TestResetsRacingTheEndOfTheActingSessionNeverSucceedAfterIt(t *testing.T) {
	w := newResetWorld(t)
	const targets = 12
	ids := make([]int64, targets)
	for i := range ids {
		u := mustUser(t, w.db, "target"+strconv.Itoa(i), models.RoleUser)
		ids[i] = u.ID
		w.raw("INSERT INTO user_mfa (user_id, secret_enc, key_id, created_at, confirmed_at) VALUES (?, x'00', 'k1', ?, ?)", u.ID, w.now.Unix(), w.now.Unix())
	}
	type outcome struct {
		id    int64
		err   error
		after bool // the call began after the session had been deleted
	}
	results := make(chan outcome, targets)
	ended := make(chan struct{})
	start := make(chan struct{})
	for _, id := range ids {
		go func() {
			<-start
			after := false
			select {
			case <-ended:
				after = true
			default:
			}
			_, err := w.db.ResetMFAAs(w.actor(false), id, w.now)
			results <- outcome{id, err, after}
		}()
	}
	close(start)
	if err := w.db.DeleteSession(w.actorSession); err != nil {
		t.Fatal(err)
	}
	close(ended)
	for range ids {
		r := <-results
		if r.after && r.err == nil {
			t.Errorf("a reset that began after the session ended succeeded for account %d", r.id)
		}
		if r.err != nil && !errors.Is(r.err, ErrActorGone) {
			t.Errorf("account %d: unexpected error %v", r.id, r.err)
		}
		var rows int
		if err := w.db.read.QueryRow("SELECT COUNT(*) FROM user_mfa WHERE user_id = ?", r.id).Scan(&rows); err != nil {
			t.Fatal(err)
		}
		if (r.err == nil) != (rows == 0) {
			t.Errorf("account %d: reset error %v but %d setup rows left", r.id, r.err, rows)
		}
	}
}
