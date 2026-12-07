package db

import (
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

// The code step of a sign-in stores the session in the transaction that uses the
// challenge up. A sign-in that has passed its code check cannot then be followed
// by an administrator's reset, a password change or any other end of the
// account's sessions that does not also end it: the session either exists when
// that runs, and goes with the others, or the challenge is already gone and the
// code step answers that it expired.

var sessionSeq atomic.Int64

// anySession is a session no other session of the test has the hash of, for a
// call that must pass one but whose test is about something else. Its user is
// left out, as the code step takes it from the challenge.
func (e *mfaEnv) anySession() NewSession {
	return e.newSession("any-" + time.Duration(sessionSeq.Add(1)).String())
}

// newSession is the session a code step would store for a sign-in on the device
// called name. The user is not set: it is the challenge's.
func (e *mfaEnv) newSession(name string) NewSession {
	return NewSession{TokenHash: tokenHash("new-session-" + name), DeviceName: name,
		CreatedAt: e.now, ExpiresAt: e.now.Add(30 * 24 * time.Hour)}
}

func (e *mfaEnv) challengeFor(name string) []byte {
	e.t.Helper()
	h := tokenHash(name)
	if _, err := e.db.CreateMFAChallenge(h, e.user.ID, "hash-of-alice", e.now); err != nil {
		e.t.Fatal(err)
	}
	return h
}

func (e *mfaEnv) sessionRows(userID int64) int {
	e.t.Helper()
	var n int
	if err := e.db.write.QueryRow("SELECT COUNT(*) FROM sessions WHERE user_id = ?", userID).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

func TestACodeStepStoresTheSessionOfTheChallengesAccountWithTheChallengeUsedUp(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	bystander := mustUser(t, e.db, "bob", "user")
	chal := e.challengeFor("c1")
	s := e.newSession("Pixel 8")
	s.UserID = bystander.ID // whatever the caller puts here, the challenge decides
	uid, _, err := e.db.VerifyMFAChallenge(chal, e.code(), e.now, e.open, s)
	if err != nil || uid != e.user.ID {
		t.Fatalf("VerifyMFAChallenge = %d, %v", uid, err)
	}
	u, info, err := e.db.GetSession(s.TokenHash, e.now)
	if err != nil {
		t.Fatalf("the session was not stored: %v", err)
	}
	if u.ID != e.user.ID {
		t.Errorf("the session belongs to %d, want the challenge's account %d", u.ID, e.user.ID)
	}
	if !info.ExpiresAt.Equal(s.ExpiresAt) {
		t.Errorf("expires %v, want %v", info.ExpiresAt, s.ExpiresAt)
	}
	if e.sessionRows(bystander.ID) != 0 {
		t.Errorf("a session was stored for the account named in the NewSession")
	}
	// The challenge is used up with it.
	e.advance(1)
	if _, _, err := e.db.VerifyMFAChallenge(chal, e.code(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAChallengeInvalid) {
		t.Errorf("a used challenge: %v, want ErrMFAChallengeInvalid", err)
	}
}

func TestACodeStepThatFailsStoresNoSession(t *testing.T) {
	cases := []struct {
		name  string
		setup func(e *mfaEnv) (chal []byte, code MFACode, at time.Time)
	}{
		{"a wrong code", func(e *mfaEnv) ([]byte, MFACode, time.Time) { return e.challengeFor("c"), e.wrong(), e.now }},
		{"an unknown challenge", func(e *mfaEnv) ([]byte, MFACode, time.Time) { return tokenHash("none"), e.code(), e.now }},
		{"an expired challenge", func(e *mfaEnv) ([]byte, MFACode, time.Time) {
			return e.challengeFor("c"), e.code(), e.now.Add(MFAChallengeTTL)
		}},
		{"a disabled account", func(e *mfaEnv) ([]byte, MFACode, time.Time) {
			c := e.challengeFor("c")
			e.raw("UPDATE users SET disabled_at = ? WHERE id = ?", e.now.Unix(), e.user.ID)
			return c, e.code(), e.now
		}},
		{"an account reset since the challenge", func(e *mfaEnv) ([]byte, MFACode, time.Time) {
			c := e.challengeFor("c")
			if _, err := e.db.ResetMFA(e.user.ID); err != nil {
				e.t.Fatal(err)
			}
			return c, MFACode{TOTP: "000000"}, e.now
		}},
		{"a locked account", func(e *mfaEnv) ([]byte, MFACode, time.Time) {
			c := e.challengeFor("c")
			e.fail(MFAMaxFailures)
			return c, e.code(), e.now
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			e := newMFAEnv(t)
			e.enroll()
			chal, code, at := tc.setup(e)
			s := e.anySession()
			if _, _, err := e.db.VerifyMFAChallenge(chal, code, at, e.open, s); err == nil {
				t.Fatalf("the code step succeeded")
			}
			if e.alive(s.TokenHash) || e.sessionRows(e.user.ID) != 0 {
				t.Errorf("a failed code step stored a session")
			}
		})
	}
}

// If the session cannot be stored the code step did not happen: the challenge is
// not used up and the code is not spent, so the person tries again.
func TestASessionThatCannotBeStoredLeavesTheChallengeAndTheCodeUnused(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	chal := e.challengeFor("c1")
	clash := e.session(e.user, "taken") // a session with this hash exists already
	bad := NewSession{TokenHash: clash, DeviceName: "x", CreatedAt: e.now, ExpiresAt: e.now.Add(time.Hour)}
	code := e.code()
	if _, _, err := e.db.VerifyMFAChallenge(chal, code, e.now, e.open, bad); err == nil || errors.Is(err, ErrMFAChallengeInvalid) {
		t.Fatalf("err = %v, want the failure to store the session", err)
	}
	s := e.anySession()
	uid, _, err := e.db.VerifyMFAChallenge(chal, code, e.now, e.open, s)
	if err != nil || uid != e.user.ID || !e.alive(s.TokenHash) {
		t.Errorf("the same challenge and code afterwards: %d, %v, alive %v", uid, err, e.alive(s.TokenHash))
	}
}

// The session of a code step that has passed is an ordinary session of the
// account: whatever ends the account's sessions next, a reset included, ends it.
func TestAResetThatFollowsACodeStepEndsItsSession(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	s := e.anySession()
	if _, _, err := e.db.VerifyMFAChallenge(e.challengeFor("c1"), e.code(), e.now, e.open, s); err != nil {
		t.Fatal(err)
	}
	if had, err := e.db.ResetMFA(e.user.ID); err != nil || !had {
		t.Fatalf("ResetMFA = %v, %v", had, err)
	}
	if e.alive(s.TokenHash) {
		t.Errorf("the session of the code step survived the reset")
	}
}
