package api

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Administrators and two-step verification: the operator's switch (an
// environment variable, constant for the life of the process), the restriction
// that an admin without two-step verification runs into on every route but
// enrolment, /me and /logout, and the administrator's reset of someone else's
// two-step verification.
//
// The restriction is decided per request, from the same read that finds the
// session, so it covers a session that was open when the switch was turned on, a
// session of an admin who was just created, the first admin made through setup,
// and a session of an account that has been promoted. Criteria are named AC-...
// after the spec.

func withAdminMFARequired() envOption { return func(c *envConfig) { c.RequireAdminMFA = true } }

// setPolicy builds a new router over the same database with the switch on or
// off, as a restart of the server with the variable changed does. Every session
// stays open.
func (e *testEnv) setPolicy(on bool) {
	e.t.Helper()
	e.opts.RequireAdminMFA = on
	e.handler = NewRouter(e.opts)
}

// sessionFor opens another session of an existing account and returns its token.
func (e *testEnv) sessionFor(u models.User) string {
	e.t.Helper()
	token, hash, err := auth.NewToken()
	if err != nil {
		e.t.Fatal(err)
	}
	err = e.store.CreateSession(db.NewSession{TokenHash: hash, UserID: u.ID, DeviceName: "test",
		CreatedAt: e.clock.Now(), ExpiresAt: e.clock.Now().Add(30 * 24 * time.Hour)})
	if err != nil {
		e.t.Fatal(err)
	}
	return token
}

// rawExec runs a statement on a second connection, for a change the API has no
// route for (a promotion) or one that must happen behind the server's back.
func (e *testEnv) rawExec(query string, args ...any) {
	e.t.Helper()
	raw, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		e.t.Fatal(err)
	}
	defer raw.Close()
	if _, err := raw.Exec(query, args...); err != nil {
		e.t.Fatalf("%s: %v", query, err)
	}
}

// adminAccount is the environment's admin as an account that can enrol.
func (e *testEnv) adminAccount() *mfaAccount {
	return &mfaAccount{t: e.t, e: e, user: e.admin, password: adminPassword, token: e.adminToken}
}

// newAdminAccount makes another admin who can enrol.
func (e *testEnv) newAdminAccount(name string) *mfaAccount {
	e.t.Helper()
	u, token := e.newAccount(name, mfaPW, models.RoleAdmin)
	return &mfaAccount{t: e.t, e: e, user: u, password: mfaPW, token: token}
}

func assertRestricted(t *testing.T, rec *httptest.ResponseRecorder) {
	t.Helper()
	assertError(t, rec, http.StatusForbidden, "mfa_enrollment_required")
}

// awaitPasswordCheck waits until the request in done is held after its password
// check, and fails instead of hanging when it ends first or never gets there.
func awaitPasswordCheck(t *testing.T, gate *verifyGate, done <-chan *httptest.ResponseRecorder) {
	t.Helper()
	select {
	case <-gate.reached:
	case rec := <-done:
		t.Fatalf("the request ended before its password check: %d %s", rec.Code, rec.Body.String())
	case <-time.After(10 * time.Second):
		t.Fatal("the request never reached its password check")
	}
}

func (e *testEnv) resetMFA(token string, id int64, password string) *httptest.ResponseRecorder {
	e.t.Helper()
	return e.postJSON(fmt.Sprintf("%s/users/%d/mfa/reset", apiV1, id), jsonBody("password", password), bearer(token)...)
}

// userObject returns the user object of a reply: the reply itself, or its "user".
func userObject(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &m); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	if u, ok := m["user"].(map[string]any); ok {
		return u
	}
	return m
}

// enrollmentFlag reads mfa_enrollment_required of a user object: whether the key
// is there, and its value.
func enrollmentFlag(u map[string]any) (present, value bool) {
	v, present := u["mfa_enrollment_required"]
	b, _ := v.(bool)
	return present, b
}

// enrollmentRoutes are the routes a restricted admin may still use, by the
// pattern they are registered with.
var enrollmentRoutes = map[string]bool{
	"GET /me": true, "GET " + apiV1 + "/me": true,
	"POST /logout": true, "POST " + apiV1 + "/logout": true,
	"GET " + apiV1 + "/me/mfa":                 true,
	"POST " + apiV1 + "/me/mfa/enroll":         true,
	"POST " + apiV1 + "/me/mfa/enroll/confirm": true,
}

// ---- the restriction (AC-R1 to AC-R7) ----

// AC-R1: given the switch is on and an admin has no two-step verification, every
// route but enrolment, /me and /logout answers 403 mfa_enrollment_required.
func TestARestrictedAdminCanOnlyEnrolAskWhoTheyAreAndSignOut(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	routes := e.handler.routes
	for pattern := range enrollmentRoutes {
		found := false
		for _, r := range routes {
			found = found || r == pattern
		}
		if !found {
			t.Errorf("%q is exempt from the restriction but is not a registered route", pattern)
		}
	}
	checked, exempt := 0, 0
	for _, route := range routes {
		if publicRoutes[route] {
			continue
		}
		method, path, _ := strings.Cut(route, " ")
		// A session of its own for every route, so that a sign-out cannot end the rest.
		token := e.sessionFor(e.admin)
		rec := e.do(method, routeIDs.Replace(path), strings.NewReader("{}"), "Content-Type", "application/json", "Authorization", "Bearer "+token)
		var env envelope
		_ = json.Unmarshal(rec.Body.Bytes(), &env)
		restricted := rec.Code == http.StatusForbidden && env.Error.Code == "mfa_enrollment_required"
		switch {
		case enrollmentRoutes[route]:
			exempt++
			if restricted {
				t.Errorf("%s is restricted for an admin who must enrol, but enrolment, /me and /logout must stay open", route)
			}
		case !restricted:
			t.Errorf("%s answered %d %q for an admin without two-step verification, want 403 mfa_enrollment_required", route, rec.Code, env.Error.Code)
		}
		checked++
	}
	if checked < 40 || exempt != len(enrollmentRoutes) {
		t.Errorf("checked %d routes and %d exempt ones; the walk proves too little", checked, exempt)
	}
}

// AC-R1: the sign-in reply and /me carry mfa_enrollment_required, in both route trees.
func TestAnAdminWithoutTwoStepSignsInRestrictedAndIsToldSo(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	for _, base := range []string{"", apiV1} {
		rec := e.postJSON(base+"/login", loginBody(adminName, adminPassword), anonymous...)
		s := decodeSession(t, rec, http.StatusOK)
		if present, v := enrollmentFlag(userObject(t, rec)); !present || !v {
			t.Errorf("%s/login: user has no mfa_enrollment_required: %s", base, rec.Body.String())
		}
		if !s.User.MFAEnrollmentRequired || s.User.MFAEnabled {
			t.Errorf("%s/login: user = %+v", base, s.User)
		}
		assertRestricted(t, e.get(apiV1+"/tracks", bearer(s.Token)...))
		me := e.get(base+"/me", bearer(s.Token)...)
		if me.Code != http.StatusOK {
			t.Fatalf("%s/me: %d %s", base, me.Code, me.Body.String())
		}
		if present, v := enrollmentFlag(userObject(t, me)); !present || !v {
			t.Errorf("%s/me does not say the admin must enrol: %s", base, me.Body.String())
		}
	}
}

// AC-R2 and AC-R7: the switch is read when a request arrives, so turning it on
// restricts a session that was already open, and turning it off lifts it again
// with nothing changed in the data.
func TestTurningThePolicyOnOrOffAppliesToSessionsAlreadyOpen(t *testing.T) {
	e := newEnv(t)
	token := e.adminToken
	if rec := e.get(apiV1+"/tracks", bearer(token)...); rec.Code != http.StatusOK {
		t.Fatalf("before the policy: %d %s", rec.Code, rec.Body.String())
	}
	sessions := e.sessionCount(e.admin.ID)

	e.setPolicy(true)
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(token)...))
	assertRestricted(t, e.get("/tracks", bearer(token)...))
	me := e.get(apiV1+"/me", bearer(token)...)
	if present, v := enrollmentFlag(userObject(t, me)); me.Code != http.StatusOK || !present || !v {
		t.Errorf("/me with the policy on: %d %s", me.Code, me.Body.String())
	}

	e.setPolicy(false)
	if rec := e.get(apiV1+"/tracks", bearer(token)...); rec.Code != http.StatusOK {
		t.Errorf("after the policy was turned off: %d %s", rec.Code, rec.Body.String())
	}
	me = e.get(apiV1+"/me", bearer(token)...)
	if present, _ := enrollmentFlag(userObject(t, me)); present {
		t.Errorf("/me still carries the flag with the policy off: %s", me.Body.String())
	}
	if n := e.sessionCount(e.admin.ID); n != sessions {
		t.Errorf("%d sessions after switching the policy on and off, had %d: it must not touch the data", n, sessions)
	}
	if n := countRows(t, e, "SELECT COUNT(*) FROM user_mfa"); n != 0 {
		t.Errorf("%d two-step rows appeared by switching the policy", n)
	}
}

// AC-R3: finishing the enrolment lifts the restriction at once, with the same session.
func TestEnrollingLiftsTheRestrictionAtOnce(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	a := e.adminAccount()
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(a.token)...))
	// Enrolment, /me and /logout work on the way.
	a.start()
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(a.token)...))
	a.enroll()
	if rec := e.get(apiV1+"/tracks", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Fatalf("after enrolling: %d %s", rec.Code, rec.Body.String())
	}
	me := e.get(apiV1+"/me", bearer(a.token)...)
	u := userObject(t, me)
	if present, _ := enrollmentFlag(u); present || u["mfa_enabled"] != true {
		t.Errorf("/me after enrolling: %s", me.Body.String())
	}
}

// AC-R4: the first admin, made through the setup code, is restricted until they
// enrol, and the setup flow still works from end to end.
func TestTheFirstAdminFromSetupIsRestrictedUntilItEnrols(t *testing.T) {
	e := newBareEnv(t, withSetupCode(testSetupCode), withAdminMFARequired())
	rec := e.postJSON("/setup", setupBody(testSetupCode, "owner", "correct horse battery"), anonymous...)
	s := decodeSession(t, rec, http.StatusCreated)
	if present, v := enrollmentFlag(userObject(t, rec)); !present || !v {
		t.Errorf("the setup reply does not say the admin must enrol: %s", rec.Body.String())
	}
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(s.Token)...))
	owner := &mfaAccount{t: t, e: e, user: s.User, password: "correct horse battery", token: s.Token}
	owner.enroll()
	if rec := e.get(apiV1+"/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Fatalf("after enrolling: %d %s", rec.Code, rec.Body.String())
	}
	// Signing in afterwards takes the code, and the restriction is gone for good.
	owner.signIn(owner.fresh())
}

// AC-R5: an admin created by another admin is restricted until they enrol; a
// regular user created the same way is not.
func TestAnAdminCreatedWhileThePolicyIsOnIsRestrictedUntilItEnrols(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	root.enroll()

	rec := e.postJSON(apiV1+"/users", jsonBody("username", "bea", "password", "bea-password-1", "role", "admin", "admin_password", adminPassword), bearer(root.token)...)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create admin: %d %s", rec.Code, rec.Body.String())
	}
	if present, v := enrollmentFlag(userObject(t, rec)); !present || !v {
		t.Errorf("the new admin is not reported as restricted: %s", rec.Body.String())
	}
	rec = e.postJSON(apiV1+"/users", jsonBody("username", "carl", "password", "carl-password-1", "role", "user"), bearer(root.token)...)
	if present, _ := enrollmentFlag(userObject(t, rec)); rec.Code != http.StatusCreated || present {
		t.Errorf("a regular user carries the flag: %d %s", rec.Code, rec.Body.String())
	}

	s := decodeSession(t, e.postJSON(apiV1+"/login", loginBody("bea", "bea-password-1"), anonymous...), http.StatusOK)
	if !s.User.MFAEnrollmentRequired {
		t.Errorf("bea's sign-in does not carry the flag: %+v", s.User)
	}
	assertRestricted(t, e.get(apiV1+"/users", bearer(s.Token)...))
	bea := &mfaAccount{t: t, e: e, user: s.User, password: "bea-password-1", token: s.Token}
	bea.enroll()
	if rec := e.get(apiV1+"/users", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("bea after enrolling: %d %s", rec.Code, rec.Body.String())
	}
}

// The user list tells an admin who still has to enrol.
func TestTheUserListShowsWhichAdminsStillHaveToEnrol(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	e.newAdminAccount("bea")
	e.newMFAAccount("carol")
	root.enroll()
	rec := e.get(apiV1+"/users", bearer(root.token)...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /users: %d %s", rec.Code, rec.Body.String())
	}
	var users []map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &users); err != nil {
		t.Fatal(err)
	}
	got := map[string]bool{}
	for _, u := range users {
		present, v := enrollmentFlag(u)
		got[u["username"].(string)] = present && v
		if u["role"] != "admin" && present {
			t.Errorf("%v: a regular user carries the flag", u["username"])
		}
	}
	if got[adminName] || !got["bea"] || got["carol"] {
		t.Errorf("flags by user = %v, want only bea", got)
	}
}

// AC-R6: a regular user is never affected, signed in or not enrolled.
func TestRegularUsersAreNeverAffectedByThePolicy(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	statuses := func() map[string]int {
		out := map[string]int{}
		for _, route := range e.handler.routes {
			if publicRoutes[route] {
				continue
			}
			method, path, _ := strings.Cut(route, " ")
			token := e.sessionFor(carol.user)
			rec := e.do(method, routeIDs.Replace(path), strings.NewReader("{}"), "Content-Type", "application/json", "Authorization", "Bearer "+token)
			out[route] = rec.Code
		}
		return out
	}
	off := statuses()
	e.setPolicy(true)
	on := statuses()
	if len(on) < 40 {
		t.Fatalf("only %d routes compared", len(on))
	}
	for route, code := range off {
		if on[route] != code {
			t.Errorf("%s: %d with the policy off, %d with it on", route, code, on[route])
		}
	}

	rec := e.postJSON(apiV1+"/login", loginBody("carol", mfaPW), anonymous...)
	s := decodeSession(t, rec, http.StatusOK)
	if present, _ := enrollmentFlag(userObject(t, rec)); present || s.User.MFAEnrollmentRequired {
		t.Errorf("a regular user's sign-in carries the flag: %s", rec.Body.String())
	}
	// And enrolled, with the policy on, nothing is different either.
	carol.enroll()
	carol.signIn(carol.fresh())
}

// An enrolled admin signs in with a code as before and is not restricted.
func TestAnEnrolledAdminSignsInWithACodeAndIsNotRestricted(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	root.enroll()
	s := root.signIn(root.fresh())
	if s.User.MFAEnrollmentRequired || !s.User.MFAEnabled {
		t.Errorf("user after the code step = %+v", s.User)
	}
	if rec := e.get(apiV1+"/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("an enrolled admin: %d %s", rec.Code, rec.Body.String())
	}
}

// An account promoted to admin while the policy is on is restricted at its next
// request: the role is read with the session, not remembered from sign-in. (No
// route changes a role today, so the change is made in the database.)
func TestAnAccountPromotedWhileThePolicyIsOnIsRestrictedAtTheNextRequest(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	bob := e.newMFAAccount("bob")
	if rec := e.get(apiV1+"/tracks", bearer(bob.token)...); rec.Code != http.StatusOK {
		t.Fatalf("before the promotion: %d", rec.Code)
	}
	e.rawExec("UPDATE users SET role = 'admin' WHERE id = ?", bob.user.ID)
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(bob.token)...))
	me := userObject(t, e.get(apiV1+"/me", bearer(bob.token)...))
	if present, v := enrollmentFlag(me); !present || !v || me["role"] != "admin" {
		t.Errorf("/me after the promotion: %v", me)
	}
	bob.enroll()
	if rec := e.get(apiV1+"/tracks", bearer(bob.token)...); rec.Code != http.StatusOK {
		t.Errorf("after enrolling: %d", rec.Code)
	}
}

// The sole admin is never stuck: a restricted session can still enrol, and the
// operator's way out (turning the policy off) works on the same sessions.
func TestTheSoleAdminCanAlwaysEnrolAndTheOperatorCanAlwaysTurnThePolicyOff(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	a := e.adminAccount()
	assertRestricted(t, e.get(apiV1+"/users", bearer(a.token)...))
	a.start() // enrolment is open
	e.setPolicy(false)
	if rec := e.get(apiV1+"/users", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Errorf("with the policy off the admin is blocked: %d %s", rec.Code, rec.Body.String())
	}
}

// With no key provider a restricted admin cannot enrol (503), and stays
// restricted: a key problem never turns the restriction off.
func TestWithoutAKeyProviderARestrictedAdminStaysRestricted(t *testing.T) {
	e := newEnv(t, withAdminMFARequired(), withoutMFAKeys())
	a := e.adminAccount()
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", a.password)), http.StatusServiceUnavailable, "mfa_unavailable")
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(a.token)...))
}

// The state that decides the restriction is read in the statement that finds the
// session, and the confirmation changes it in one transaction, so a request is
// either before the confirmation (restricted) or after it (not). Many requests
// running through the confirmation see 403 and then 200 and never 200 and then
// 403, and never anything else. Run with -race.
func TestTheRestrictionLiftsAtTheConfirmationWithNoInBetween(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	a := e.adminAccount()
	a.start()
	code := a.code()

	const workers = 6
	stop := make(chan struct{})
	var wg sync.WaitGroup
	seen := make([][]int, workers)
	for i := range seen {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				select {
				case <-stop:
					return
				default:
				}
				rec := e.get(apiV1+"/tracks", bearer(a.token)...)
				seen[i] = append(seen[i], rec.Code)
				if rec.Code == http.StatusForbidden && !strings.Contains(rec.Body.String(), "mfa_enrollment_required") {
					seen[i] = append(seen[i], -1)
				}
			}
		}()
	}
	time.Sleep(40 * time.Millisecond)
	rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", code))
	if rec.Code != http.StatusOK {
		close(stop)
		wg.Wait()
		t.Fatalf("confirm: %d %s", rec.Code, rec.Body.String())
	}
	// After the confirmation returns, every request is allowed.
	for range 20 {
		if r := e.get(apiV1+"/tracks", bearer(a.token)...); r.Code != http.StatusOK {
			t.Errorf("a request after the confirmation: %d %s", r.Code, r.Body.String())
		}
	}
	close(stop)
	wg.Wait()
	sawRestricted := false
	for i, codes := range seen {
		lifted := false
		for _, c := range codes {
			switch {
			case c == http.StatusForbidden && lifted:
				t.Errorf("worker %d was restricted again after being let through", i)
			case c == http.StatusForbidden:
				sawRestricted = true
			case c == http.StatusOK:
				lifted = true
			default:
				t.Errorf("worker %d saw status %d during the confirmation", i, c)
			}
		}
	}
	if !sawRestricted {
		t.Errorf("no request ran before the confirmation: the test overlapped nothing")
	}
}

// ---- turning it off under the policy (AC-D3) ----

func TestAnAdminCannotTurnOffTwoStepWhileItIsRequired(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	a := e.adminAccount()
	a.enroll()
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.code())), http.StatusForbidden, "mfa_required_by_policy")
	if !a.status().Enabled {
		t.Fatalf("it was turned off")
	}
	// The refusal comes before the password and the code: nothing is counted, so
	// no number of attempts locks the account, and nothing is spent.
	for range 15 {
		assertError(t, a.post("/me/mfa/disable", jsonBody("password", "wrong", "code", a.wrong())), http.StatusForbidden, "mfa_required_by_policy")
	}
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.backups[0])), http.StatusForbidden, "mfa_required_by_policy")
	rec := a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", a.code()))
	if rec.Code != http.StatusOK {
		t.Errorf("the code was spent or the account locked by the refused attempts: %d %s", rec.Code, rec.Body.String())
	}
	if rec := e.get(apiV1+"/tracks", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Errorf("the admin lost access: %d", rec.Code)
	}
}

func TestARegularUserCanStillTurnOffTwoStepUnderThePolicy(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	carol := e.newMFAAccount("carol")
	carol.enroll()
	if rec := carol.post("/me/mfa/disable", jsonBody("password", carol.password, "code", carol.code())); rec.Code != http.StatusNoContent {
		t.Fatalf("disable: %d %s", rec.Code, rec.Body.String())
	}
	if carol.status().Enabled {
		t.Errorf("still on")
	}
}

func TestAnAdminCanTurnOffTwoStepWhenThePolicyIsOff(t *testing.T) {
	e := newEnv(t)
	a := e.adminAccount()
	a.enroll()
	if rec := a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.code())); rec.Code != http.StatusNoContent {
		t.Fatalf("disable: %d %s", rec.Code, rec.Body.String())
	}
}

// The refusal is made again inside the transaction that would turn it off, on
// the role the account has at that moment: an account promoted after the request
// was checked is refused, and nothing is counted or spent.
type promotingStore struct {
	Store
	promote func()
}

func (s promotingStore) DisableMFA(userID int64, code db.MFACode, now time.Time, open db.MFAOpener, keepSession []byte, refuseAdmin bool) error {
	s.promote()
	return s.Store.DisableMFA(userID, code, now, open, keepSession, refuseAdmin)
}

func TestAnAccountPromotedDuringADisableIsStillRefused(t *testing.T) {
	var promote func()
	e := newEnv(t, withAdminMFARequired(), withStore(func(d *db.DB) Store {
		return promotingStore{Store: d, promote: func() { promote() }}
	}))
	carol := e.newMFAAccount("carol")
	carol.enroll()
	promote = func() { e.rawExec("UPDATE users SET role = 'admin' WHERE id = ?", carol.user.ID) }
	code := carol.code()
	assertError(t, carol.post("/me/mfa/disable", jsonBody("password", carol.password, "code", code)), http.StatusForbidden, "mfa_required_by_policy")
	promote = func() {}
	e.rawExec("UPDATE users SET role = 'user' WHERE id = ?", carol.user.ID)
	if !carol.status().Enabled {
		t.Fatalf("it was turned off")
	}
	// The code was not spent by the refusal.
	if rec := carol.post("/me/mfa/disable", jsonBody("password", carol.password, "code", code)); rec.Code != http.StatusNoContent {
		t.Errorf("the same code afterwards: %d %s", rec.Code, rec.Body.String())
	}
}

// ---- the status says whether it is required ----

func TestTheStatusSaysWhetherTheAccountMustHaveTwoStep(t *testing.T) {
	type reply struct {
		Enabled            bool  `json:"enabled"`
		Required           *bool `json:"required"`
		EnrollmentRequired *bool `json:"enrollment_required"`
	}
	read := func(e *testEnv, a *mfaAccount) reply {
		t.Helper()
		rec := e.get(apiV1+"/me/mfa", bearer(a.token)...)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET /me/mfa: %d %s", rec.Code, rec.Body.String())
		}
		return dec[reply](t, rec)
	}
	want := func(name string, r reply, enabled, required, enrol bool) {
		t.Helper()
		if r.Required == nil || r.EnrollmentRequired == nil {
			t.Errorf("%s: the status lacks required or enrollment_required: %+v", name, r)
			return
		}
		if r.Enabled != enabled || *r.Required != required || *r.EnrollmentRequired != enrol {
			t.Errorf("%s: enabled=%v required=%v enrollment_required=%v, want %v %v %v", name, r.Enabled, *r.Required, *r.EnrollmentRequired, enabled, required, enrol)
		}
	}
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	carol := e.newMFAAccount("carol")
	want("an admin who has not set it up, policy on", read(e, root), false, true, true)
	want("a regular user, policy on", read(e, carol), false, false, false)
	root.enroll()
	want("an enrolled admin, policy on", read(e, root), true, true, false)
	e.setPolicy(false)
	want("an enrolled admin, policy off", read(e, root), true, false, false)
}

// SF-1: the app opens its two-step screen with this route, so a restricted admin
// must be able to read it: it is their own status, with no secret in it, and it
// says what is required of them.
func TestARestrictedAdminCanReadTheirTwoStepStatusAndSetItUpFromThere(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	a := e.adminAccount()
	rec := e.get(apiV1+"/me/mfa", bearer(a.token)...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /me/mfa as a restricted admin: %d %s", rec.Code, rec.Body.String())
	}
	if body := rec.Body.String(); !strings.Contains(body, `"required":true`) || !strings.Contains(body, `"enrollment_required":true`) || !strings.Contains(body, `"enabled":false`) {
		t.Errorf("status = %s, want enabled false, required true and enrollment_required true", body)
	}
	a.enroll()
	if st := e.get(apiV1+"/me/mfa", bearer(a.token)...); !strings.Contains(st.Body.String(), `"enrollment_required":false`) {
		t.Errorf("status after enrolling = %s", st.Body.String())
	}
}

// The user JSON never carries the flag for anyone the policy does not restrict.
func TestTheFlagIsAbsentUnlessTheAdminIsRestricted(t *testing.T) {
	e := newEnv(t)
	for _, base := range []string{"", apiV1} {
		rec := e.get(base+"/me", bearer(e.adminToken)...)
		if present, _ := enrollmentFlag(userObject(t, rec)); present {
			t.Errorf("%s/me carries the flag with the policy off: %s", base, rec.Body.String())
		}
	}
}

// ---- the administrator's reset (AC-D5, AC-D6) ----

func TestAnAdminCanResetSomeonesTwoStepWithTheirOwnPassword(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	second := e.sessionFor(carol.user)
	challenge := carol.challenge()

	rec := e.resetMFA(e.adminToken, carol.user.ID, adminPassword)
	if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 {
		t.Fatalf("reset: %d %q", rec.Code, rec.Body.String())
	}
	for _, token := range []string{carol.token, second} {
		assertError(t, e.get(apiV1+"/me", bearer(token)...), http.StatusUnauthorized, "session_expired")
	}
	// A sign-in that had passed the password step is dead too, even with a right code.
	assertError(t, carol.step2(challenge, "code", carol.code()), http.StatusUnauthorized, "mfa_challenge_expired")
	// The password alone is the whole sign-in now.
	s := decodeSession(t, e.postJSON(apiV1+"/login", loginBody("carol", mfaPW), anonymous...), http.StatusOK)
	if s.User.MFAEnabled {
		t.Errorf("mfa_enabled after the reset")
	}
	// And it can be set up again from scratch.
	carol.token = s.Token
	carol.enroll()

	var found bool
	for _, entry := range e.logs.entries(t) {
		if msg, _ := entry["msg"].(string); strings.Contains(msg, "reset by an administrator") {
			found = true
			if entry["user_id"] != float64(carol.user.ID) || entry["admin_id"] != float64(e.admin.ID) {
				t.Errorf("the reset is logged with %v, want user_id %d and admin_id %d", entry, carol.user.ID, e.admin.ID)
			}
		}
	}
	if !found {
		t.Errorf("the reset is not in the log:\n%s", e.logs.String())
	}
	if strings.Contains(e.logs.String(), adminPassword) || strings.Contains(e.logs.String(), mfaPW) {
		t.Errorf("a password is in the log")
	}
}

func TestAResetNeedsTheActingAdminsPasswordAndCountsGuessesLikeSignIn(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()

	assertError(t, e.postJSON(fmt.Sprintf("%s/users/%d/mfa/reset", apiV1, carol.user.ID), `{}`), http.StatusBadRequest, "bad_request")
	assertError(t, e.resetMFA(e.adminToken, carol.user.ID, strings.Repeat("x", maxPasswordBytes+1)), http.StatusBadRequest, "bad_request")
	for range 10 {
		assertError(t, e.resetMFA(e.adminToken, carol.user.ID, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	}
	if !carol.status().Enabled {
		t.Fatalf("a wrong password reset it")
	}
	// The same counter as sign-in and every other password check: after ten
	// wrong ones even the right password is refused, and so is a sign-in.
	assertError(t, e.resetMFA(e.adminToken, carol.user.ID, adminPassword), http.StatusTooManyRequests, "rate_limited")
	assertError(t, e.postJSON(apiV1+"/login", loginBody(adminName, adminPassword), anonymous...), http.StatusTooManyRequests, "rate_limited")
	if !carol.status().Enabled {
		t.Fatalf("a refused reset reset it")
	}
	e.clock.Advance(2 * time.Minute)
	if rec := e.resetMFA(e.adminToken, carol.user.ID, adminPassword); rec.Code != http.StatusNoContent {
		t.Errorf("after the limit lapsed: %d %s", rec.Code, rec.Body.String())
	}
}

func TestOnlyAnAdminCanResetAndARegularUserIsRefusedBeforeAnyPasswordCheck(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	bob := e.newMFAAccount("bob")
	bob.enroll()
	for range 15 {
		assertError(t, e.resetMFA(carol.token, bob.user.ID, "wrong-password"), http.StatusForbidden, "forbidden")
	}
	assertError(t, e.resetMFA(carol.token, bob.user.ID, carol.password), http.StatusForbidden, "forbidden")
	assertError(t, e.postJSON(fmt.Sprintf("%s/users/%d/mfa/reset", apiV1, bob.user.ID), jsonBody("password", "x"), anonymous...), http.StatusUnauthorized, "unauthorized")
	if !bob.status().Enabled {
		t.Errorf("bob's two-step verification was reset by a regular user")
	}
}

// An admin cannot use the reset on their own account: turning it off needs the
// password and a code, and a reset needs only the password, so allowing it would
// be a way around the code (and, under the policy, around AC-D3).
func TestAnAdminCannotResetTheirOwnTwoStep(t *testing.T) {
	for _, tc := range []struct {
		name   string
		policy bool
		code   string
	}{
		{"policy off", false, "forbidden"},
		{"policy on", true, "mfa_required_by_policy"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var opts []envOption
			if tc.policy {
				opts = append(opts, withAdminMFARequired())
			}
			e := newEnv(t, opts...)
			a := e.adminAccount()
			a.enroll()
			assertError(t, e.resetMFA(a.token, a.user.ID, a.password), http.StatusForbidden, tc.code)
			// The refusal is before the password check: a wrong password gets the same answer and counts for nothing.
			for range 12 {
				assertError(t, e.resetMFA(a.token, a.user.ID, "wrong-password"), http.StatusForbidden, tc.code)
			}
			if !a.status().Enabled {
				t.Errorf("an admin's own two-step verification was reset")
			}
		})
	}
}

func TestAResetOfAnAccountWithNoTwoStepIsAConflictAndChangesNothing(t *testing.T) {
	e := newEnv(t)
	bob := e.newMFAAccount("bob")
	assertError(t, e.resetMFA(e.adminToken, bob.user.ID, adminPassword), http.StatusConflict, "mfa_not_enabled")
	if rec := e.get(apiV1+"/me", bearer(bob.token)...); rec.Code != http.StatusOK {
		t.Errorf("a reset that had nothing to do ended bob's session: %d", rec.Code)
	}
}

func TestAResetOfAnUnknownAccountIsNotFoundAfterThePasswordIsRight(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.resetMFA(e.adminToken, 9999, adminPassword), http.StatusNotFound, "not_found")
	assertError(t, e.resetMFA(e.adminToken, 9999, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, e.postJSON(apiV1+"/users/abc/mfa/reset", jsonBody("password", adminPassword), bearer(e.adminToken)...), http.StatusBadRequest, "bad_request")
}

func TestAResetLeavesThePasswordTheRoleAndTheDisabledStateAlone(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	patch := e.sendJSON(http.MethodPatch, fmt.Sprintf("%s/users/%d", apiV1, carol.user.ID), `{"disabled":true}`)
	if patch.Code != http.StatusOK {
		t.Fatalf("disable: %d %s", patch.Code, patch.Body.String())
	}
	if rec := e.resetMFA(e.adminToken, carol.user.ID, adminPassword); rec.Code != http.StatusNoContent {
		t.Fatalf("reset of a disabled account: %d %s", rec.Code, rec.Body.String())
	}
	var list []map[string]any
	if err := json.Unmarshal(e.get(apiV1+"/users").Body.Bytes(), &list); err != nil {
		t.Fatal(err)
	}
	for _, item := range list {
		if item["username"] == "carol" && (item["disabled"] != true || item["role"] != "user" || item["mfa_enabled"] != false) {
			t.Errorf("carol after the reset: %v", item)
		}
	}
	e.sendJSON(http.MethodPatch, fmt.Sprintf("%s/users/%d", apiV1, carol.user.ID), `{"disabled":false}`)
	// The password did not change and, with nothing set up, it is the whole sign-in.
	decodeSession(t, e.postJSON(apiV1+"/login", loginBody("carol", mfaPW), anonymous...), http.StatusOK)
}

// AC-D6: a password reset is not a way around two-step verification.
func TestAPasswordResetByAnAdminLeavesTwoStepOn(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	rec := e.sendJSON(http.MethodPatch, fmt.Sprintf("%s/users/%d", apiV1, carol.user.ID), `{"password":"a-new-password-9","admin_password":"`+adminPassword+`"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("PATCH: %d %s", rec.Code, rec.Body.String())
	}
	rec = e.postJSON(apiV1+"/login", loginBody("carol", "a-new-password-9"), anonymous...)
	assertError(t, rec, http.StatusUnauthorized, "mfa_required")
}

// Under the policy, an admin who is reset must enrol again before doing anything.
func TestAnAdminResetUnderThePolicyHasToEnrolAgain(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	root.enroll()
	bea := e.newAdminAccount("bea")
	bea.enroll()

	if rec := e.resetMFA(root.token, bea.user.ID, root.password); rec.Code != http.StatusNoContent {
		t.Fatalf("reset: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.get(apiV1+"/me", bearer(bea.token)...), http.StatusUnauthorized, "session_expired")
	s := decodeSession(t, e.postJSON(apiV1+"/login", loginBody("bea", mfaPW), anonymous...), http.StatusOK)
	if !s.User.MFAEnrollmentRequired {
		t.Errorf("bea is not restricted after the reset: %+v", s.User)
	}
	assertRestricted(t, e.get(apiV1+"/tracks", bearer(s.Token)...))
	bea.token = s.Token
	bea.enroll()
	if rec := e.get(apiV1+"/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("after enrolling again: %d", rec.Code)
	}
}

// The acting admin must be an admin who may use the API now: one who has not
// enrolled yet is restricted from the reset like from everything else.
func TestARestrictedAdminCannotResetAnyone(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	carol := e.newMFAAccount("carol")
	carol.enroll()
	assertRestricted(t, e.resetMFA(e.adminToken, carol.user.ID, adminPassword))
	if !carol.status().Enabled {
		t.Errorf("carol's two-step verification was reset by a restricted admin")
	}
}

// The authority of the acting session is checked again in the transaction that
// does the reset. While the password check is running (it takes long enough for
// this to matter) the session ends, the admin is demoted, or the admin's own
// two-step verification disappears under the policy: the request that was
// authorised before that does nothing to the target.
func TestAResetIsRefusedWhenTheActingSessionEndsDuringThePasswordCheck(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	gate := e.hasher.hold(t)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- e.resetMFA(e.adminToken, carol.user.ID, adminPassword) }()
	awaitPasswordCheck(t, gate, done)
	if err := e.store.DeleteSession(auth.HashToken(e.adminToken)); err != nil {
		t.Fatal(err)
	}
	gate.let()
	assertError(t, <-done, http.StatusUnauthorized, "session_expired")
	if !carol.status().Enabled || e.sessionCount(carol.user.ID) != 1 {
		t.Errorf("the target was changed: enabled %v, %d sessions", carol.status().Enabled, e.sessionCount(carol.user.ID))
	}
	wantRefusal(t, e, "session_ended", e.admin.ID, carol.user.ID)
}

func TestAResetIsRefusedWhenTheActingAdminIsDemotedDuringThePasswordCheck(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	gate := e.hasher.hold(t)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- e.resetMFA(e.adminToken, carol.user.ID, adminPassword) }()
	awaitPasswordCheck(t, gate, done)
	e.rawExec("UPDATE users SET role = 'user' WHERE id = ?", e.admin.ID)
	gate.let()
	assertError(t, <-done, http.StatusForbidden, "forbidden")
	if !carol.status().Enabled {
		t.Errorf("the target was reset")
	}
	wantRefusal(t, e, "not_admin", e.admin.ID, carol.user.ID)
}

func TestAResetIsRefusedWhenTheActingAdminLosesTwoStepDuringThePasswordCheckUnderThePolicy(t *testing.T) {
	e := newEnv(t, withAdminMFARequired())
	root := e.adminAccount()
	root.enroll()
	carol := e.newMFAAccount("carol")
	carol.enroll()
	gate := e.hasher.hold(t)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- e.resetMFA(root.token, carol.user.ID, root.password) }()
	awaitPasswordCheck(t, gate, done)
	// Removed behind the server's back, with the admin's session left alone: the
	// admin is now one the policy restricts, but the request is already past the check.
	e.rawExec("DELETE FROM user_mfa WHERE user_id = ?", root.user.ID)
	gate.let()
	assertRestricted(t, <-done)
	if !carol.status().Enabled {
		t.Errorf("the target was reset by an admin the policy had restricted")
	}
	wantRefusal(t, e, "must_enrol", root.user.ID, carol.user.ID)
}

// ---- routes ----

func TestTheResetRouteIsAdminOnlyAndUnderV1Only(t *testing.T) {
	e := newEnv(t)
	v1, bare := false, false
	for _, route := range e.handler.adminRoutes {
		switch route {
		case "POST " + apiV1 + "/users/{id}/mfa/reset":
			v1 = true
		case "POST /users/{id}/mfa/reset":
			bare = true
		}
	}
	if !v1 {
		t.Errorf("POST %s/users/{id}/mfa/reset is not registered as an admin route", apiV1)
	}
	if bare {
		t.Errorf("the reset route also exists without the /api/v1 prefix")
	}
	rec := e.do(http.MethodPost, "/users/1/mfa/reset", strings.NewReader("{}"), "Content-Type", "application/json")
	if rec.Code != http.StatusNotFound && rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("the unprefixed reset route answers %d", rec.Code)
	}
}

// ---- refusals that suggest abuse are logged ----

// refusedResets returns the log records of refused resets.
func (e *testEnv) refusedResets(t *testing.T) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, m := range e.logs.entries(t) {
		if m["msg"] == resetRefusedMsg {
			out = append(out, m)
		}
	}
	return out
}

// wantRefusal expects one WARN record of a refused reset with this reason, by
// this admin about this account, and no secret anywhere in the log.
func wantRefusal(t *testing.T, e *testEnv, reason string, adminID, userID int64) {
	t.Helper()
	n := 0
	for _, m := range e.refusedResets(t) {
		if m["reason"] != reason {
			continue
		}
		n++
		if m["level"] != "WARN" || m["admin_id"] != float64(adminID) || m["user_id"] != float64(userID) {
			t.Errorf("record for %q = %v, want WARN with admin_id %d and user_id %d", reason, m, adminID, userID)
		}
		if id, _ := m["request_id"].(string); id == "" {
			t.Errorf("record for %q has no request_id: %v", reason, m)
		}
	}
	if n != 1 {
		t.Errorf("%d records of a refused reset with reason %q, want 1; log:\n%s", n, reason, e.logs.String())
	}
	if strings.Contains(e.logs.String(), adminPassword) {
		t.Errorf("the log contains a password")
	}
}

func TestAWrongPasswordForAResetIsLoggedAsARefusalAndSoIsTheLimit(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.enroll()
	for range 10 {
		assertError(t, e.resetMFA(e.adminToken, carol.user.ID, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	}
	assertError(t, e.resetMFA(e.adminToken, carol.user.ID, adminPassword), http.StatusTooManyRequests, "rate_limited")
	byReason := map[string]int{}
	for _, m := range e.refusedResets(t) {
		byReason[fmt.Sprint(m["reason"])]++
		if m["level"] != "WARN" || m["admin_id"] != float64(e.admin.ID) || m["user_id"] != float64(carol.user.ID) {
			t.Errorf("record = %v", m)
		}
	}
	if byReason["wrong_password"] != 10 || byReason["rate_limited"] != 1 {
		t.Errorf("refusals by reason = %v, want 10 wrong_password and 1 rate_limited", byReason)
	}
	for _, secret := range []string{"wrong-password", adminPassword} {
		if strings.Contains(e.logs.String(), secret) {
			t.Errorf("the log contains the password %q", secret)
		}
	}
}

func TestAnAdminsAttemptToResetTheirOwnAccountIsLogged(t *testing.T) {
	for _, policy := range []bool{false, true} {
		t.Run(fmt.Sprintf("policy %v", policy), func(t *testing.T) {
			e := newEnv(t)
			root := e.adminAccount()
			if policy {
				e.setPolicy(true)
				root.enroll()
			}
			rec := e.resetMFA(root.token, root.user.ID, root.password)
			if rec.Code != http.StatusForbidden {
				t.Fatalf("self reset: %d %s", rec.Code, rec.Body.String())
			}
			wantRefusal(t, e, "own_account", root.user.ID, root.user.ID)
		})
	}
}

// ---- the store refuses a self reset too ----

type selfResetStore struct{ Store }

func (selfResetStore) ResetMFAAs(db.AdminActor, int64, time.Time) (bool, error) {
	return false, db.ErrActorIsTarget
}

// If a self reset ever reached the store, its refusal is answered like the
// handler's own and logged.
func TestTheStoresRefusalOfASelfResetIsAnsweredAsForbiddenAndLogged(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return selfResetStore{d} }))
	carol := e.newMFAAccount("carol")
	carol.enroll()
	assertError(t, e.resetMFA(e.adminToken, carol.user.ID, adminPassword), http.StatusForbidden, "forbidden")
	wantRefusal(t, e, "own_account", e.admin.ID, carol.user.ID)
}

// ---- a reset of a setup that was never finished ----

func (e *testEnv) rawCount(query string, args ...any) int {
	e.t.Helper()
	raw, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		e.t.Fatal(err)
	}
	defer raw.Close()
	var n int
	if err := raw.QueryRow(query, args...).Scan(&n); err != nil {
		e.t.Fatalf("%s: %v", query, err)
	}
	return n
}

// A pending setup is not two-step verification, so there is nothing to reset: it
// is the same answer as for an account with nothing set up, and the person in the
// middle of the setup is not signed out of everything.
func TestAResetOfAnAccountMidSetupIsAConflictAndSignsNobodyOut(t *testing.T) {
	e := newEnv(t)
	carol := e.newMFAAccount("carol")
	carol.start()
	assertError(t, e.resetMFA(e.adminToken, carol.user.ID, adminPassword), http.StatusConflict, "mfa_not_enabled")
	if n := e.sessionCount(carol.user.ID); n != 1 {
		t.Errorf("the account has %d sessions after a reset that had nothing to do, want 1", n)
	}
	if n := e.rawCount("SELECT COUNT(*) FROM user_mfa WHERE user_id = ?", carol.user.ID); n != 1 {
		t.Errorf("the pending setup was removed")
	}
}

// ---- a code step that has passed its check does not outlive a reset ----

// holdingStore holds the first GetUser of one account, which is what the code
// step does after it has checked the code and before it writes its reply, until
// the test lets it go. Whatever the test does in between happens at the moment
// that matters: after the code check, before the sign-in is finished.
type holdingStore struct {
	Store
	id      atomic.Int64
	armed   atomic.Bool
	reached chan struct{}
	release chan struct{}
}

func (s *holdingStore) hold(id int64) {
	s.id.Store(id)
	s.armed.Store(true)
}

func (s *holdingStore) GetUser(id int64) (models.User, error) {
	if id == s.id.Load() && s.armed.CompareAndSwap(true, false) {
		close(s.reached)
		select {
		case <-s.release:
		case <-time.After(10 * time.Second):
		}
	}
	return s.Store.GetUser(id)
}

func TestACodeStepThatPassedItsCodeCheckDoesNotOutliveTheEndOfTheAccountsSessions(t *testing.T) {
	cases := []struct {
		name string
		end  func(t *testing.T, e *testEnv, carol *mfaAccount)
	}{
		{"an administrator's reset of two-step verification", func(t *testing.T, e *testEnv, carol *mfaAccount) {
			if rec := e.resetMFA(e.adminToken, carol.user.ID, adminPassword); rec.Code != http.StatusNoContent {
				t.Fatalf("reset: %d %s", rec.Code, rec.Body.String())
			}
		}},
		{"a new password set by an administrator", func(t *testing.T, e *testEnv, carol *mfaAccount) {
			rec := e.sendJSON(http.MethodPatch, fmt.Sprintf("%s/users/%d", apiV1, carol.user.ID), `{"password":"a-new-password-9","admin_password":"`+adminPassword+`"}`, bearer(e.adminToken)...)
			if rec.Code != http.StatusOK {
				t.Fatalf("password change: %d %s", rec.Code, rec.Body.String())
			}
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var held *holdingStore
			e := newEnv(t, withStore(func(d *db.DB) Store {
				held = &holdingStore{Store: d, reached: make(chan struct{}), release: make(chan struct{})}
				return held
			}))
			carol := e.newMFAAccount("carol")
			carol.enroll()
			challenge := carol.challenge()
			code := carol.code()
			held.hold(carol.user.ID)
			done := make(chan *httptest.ResponseRecorder, 1)
			go func() { done <- carol.step2(challenge, "code", code) }()
			select {
			case <-held.reached:
			case rec := <-done:
				t.Fatalf("the code step ended before it was held: %d %s", rec.Code, rec.Body.String())
			case <-time.After(10 * time.Second):
				t.Fatal("the code step never got past its code check")
			}
			tc.end(t, e, carol)
			close(held.release)
			var rec *httptest.ResponseRecorder
			select {
			case rec = <-done:
			case <-time.After(10 * time.Second):
				t.Fatal("the code step did not finish")
			}
			// The person is told what happened or handed a token that is already
			// dead; either way no session of the account is left.
			if rec.Code == http.StatusOK {
				tok := decodeSession(t, rec, http.StatusOK).Token
				assertError(t, e.get(apiV1+"/me", bearer(tok)...), http.StatusUnauthorized, "session_expired")
			}
			if n := e.sessionCount(carol.user.ID); n != 0 {
				t.Errorf("%d sessions of the account are left after %s, want 0", n, tc.name)
			}
		})
	}
}

// If the account cannot be read after the code step stored its session, the person
// is not signed in and the session, whose token nobody has, is removed.
type userLookupFails struct {
	Store
	id  atomic.Int64
	err error
}

func (s *userLookupFails) GetUser(id int64) (models.User, error) {
	if id == s.id.Load() {
		return models.User{}, s.err
	}
	return s.Store.GetUser(id)
}

func TestACodeStepWhoseAccountCannotBeReadLeavesNoSessionBehind(t *testing.T) {
	cases := []struct {
		name   string
		err    error
		status int
		code   string
	}{
		{"a store failure", fmt.Errorf("disk is gone"), http.StatusInternalServerError, "internal_error"},
		{"an account that is gone", sql.ErrNoRows, http.StatusUnauthorized, "mfa_challenge_expired"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var broken *userLookupFails
			e := newEnv(t, withStore(func(d *db.DB) Store {
				broken = &userLookupFails{Store: d, err: tc.err}
				return broken
			}))
			carol := e.newMFAAccount("carol")
			carol.enroll()
			before := e.sessionCount(carol.user.ID)
			challenge, code := carol.challenge(), carol.code()
			broken.id.Store(carol.user.ID)
			assertError(t, carol.step2(challenge, "code", code), tc.status, tc.code)
			if n := e.sessionCount(carol.user.ID); n != before {
				t.Errorf("%d sessions after the failed sign-in, want the %d there were", n, before)
			}
		})
	}
}
