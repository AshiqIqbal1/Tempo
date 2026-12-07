package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// The step-up on account changes: an administrator's own password is asked again
// before an admin account is made or a password is set through PATCH, because
// either would give a stolen admin session a password it knows, and with it the
// reset of anyone's two-step verification. The check is the one the reset uses.

// createUserAs posts a new account with the acting admin's password, or without
// one when adminPassword is empty.
func (e *testEnv) createUserAs(username, role, actingPassword string) *httptest.ResponseRecorder {
	e.t.Helper()
	kv := []any{"username", username, "password", username + "-password-1"}
	if role != "" {
		kv = append(kv, "role", role)
	}
	if actingPassword != "" {
		kv = append(kv, "admin_password", actingPassword)
	}
	return e.postJSON("/users", jsonBody(kv...), bearer(e.adminToken)...)
}

func (e *testEnv) patchUserAs(id int64, fields map[string]any, actingPassword string) *httptest.ResponseRecorder {
	e.t.Helper()
	body := map[string]any{}
	for k, v := range fields {
		body[k] = v
	}
	if actingPassword != "" {
		body["admin_password"] = actingPassword
	}
	var kv []any
	for k, v := range body {
		kv = append(kv, k, v)
	}
	return e.sendJSON(http.MethodPatch, fmt.Sprintf("/users/%d", id), jsonBody(kv...), bearer(e.adminToken)...)
}

func (e *testEnv) userCount() int {
	e.t.Helper()
	return countRows(e.t, e, "SELECT COUNT(*) FROM users")
}

func TestCreatingAnAdminNeedsTheActingAdminsPassword(t *testing.T) {
	e := newEnv(t)
	before := e.userCount()

	assertError(t, e.createUserAs("dave", models.RoleAdmin, ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.createUserAs("dave", models.RoleAdmin, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, e.createUserAs("dave", models.RoleAdmin, strings.Repeat("x", maxPasswordBytes+1)), http.StatusBadRequest, "bad_request")
	if n := e.userCount(); n != before {
		t.Fatalf("%d users exist after refused requests, want %d", n, before)
	}

	u := decodeUser(t, e.createUserAs("dave", models.RoleAdmin, adminPassword), http.StatusCreated)
	if u.Role != models.RoleAdmin || u.Username != "dave" {
		t.Errorf("created = %+v, want admin dave", u)
	}
	if s := e.login("dave", "dave-password-1"); s.User.ID != u.ID {
		t.Errorf("the new admin cannot sign in")
	}
}

// The new account's own password is not the one that is asked for: a stolen
// session cannot vouch for itself with the password it is choosing.
func TestTheNewAdminsOwnPasswordIsNotTheStepUp(t *testing.T) {
	e := newEnv(t)
	rec := e.postJSON("/users", jsonBody("username", "mallory", "password", "mallory-password-1", "role", "admin", "admin_password", "mallory-password-1"), bearer(e.adminToken)...)
	assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	rec = e.postJSON("/users", jsonBody("username", "mallory", "password", "mallory-password-1", "role", "admin"), bearer(e.adminToken)...)
	assertError(t, rec, http.StatusBadRequest, "bad_request")
	if n := e.userCount(); n != 1 {
		t.Errorf("%d users exist, want 1", n)
	}
}

func TestCreatingAnOrdinaryUserNeedsNoPassword(t *testing.T) {
	e := newEnv(t)
	for _, role := range []string{"", models.RoleUser} {
		name := "carol" + role
		u := decodeUser(t, e.createUserAs(name, role, ""), http.StatusCreated)
		if u.Role != models.RoleUser {
			t.Errorf("role = %q, want user", u.Role)
		}
	}
	// A password that is sent anyway is not checked, so a wrong one is no error.
	decodeUser(t, e.createUserAs("erin", models.RoleUser, "wrong-password"), http.StatusCreated)
	// A bad role is refused as before, with or without the password.
	assertError(t, e.createUserAs("frank", "root", ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.createUserAs("frank", "root", adminPassword), http.StatusBadRequest, "bad_request")
}

func TestSettingAPasswordThroughPatchNeedsTheActingAdminsPassword(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	set := map[string]any{"password": "reset-password-123"}

	assertError(t, e.patchUserAs(alice.ID, set, ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.patchUserAs(alice.ID, set, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	// Refused changes changed nothing: the old password works and the session lives.
	e.login(aliceName, alicePassword)
	if rec := e.get("/me", bearer(token)...); rec.Code != http.StatusOK {
		t.Fatalf("a refused change ended the session: %d", rec.Code)
	}

	decodeUser(t, e.patchUserAs(alice.ID, set, adminPassword), http.StatusOK)
	assertError(t, e.get("/me", bearer(token)...), http.StatusUnauthorized, "session_expired")
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")
	e.login(aliceName, "reset-password-123")
}

// A new password for the acting admin's own account is the same gap: the session
// would set a password it knows, and use it for the reset. PATCH refuses it
// outright, whatever admin_password says; the owner uses POST /me/password.
func TestAnAdminCannotSetTheirOwnPasswordThroughPatch(t *testing.T) {
	e := newEnv(t)
	set := map[string]any{"password": "attacker-chosen-1"}
	for _, given := range []string{"", "wrong-password", adminPassword} {
		assertError(t, e.patchUserAs(e.admin.ID, set, given), http.StatusForbidden, "forbidden")
	}
	e.login(adminName, adminPassword)
	assertError(t, e.tryLogin(adminName, "attacker-chosen-1"), http.StatusUnauthorized, "invalid_credentials")
}

func TestAPasswordChangeCombinedWithDisablingChangesNothingWhenRefused(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	both := map[string]any{"disabled": true, "password": "reset-password-123"}
	assertError(t, e.patchUserAs(alice.ID, both, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	if u, err := e.store.GetUser(alice.ID); err != nil || u.Disabled {
		t.Errorf("user = %+v, %v: a refused request disabled the account", u, err)
	}
	e.login(aliceName, alicePassword)
}

func TestEditingNonSensitiveFieldsNeedsNoPassword(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	if u := decodeUser(t, e.patchUserAs(alice.ID, map[string]any{"disabled": true}, ""), http.StatusOK); !u.Disabled {
		t.Errorf("user = %+v, want disabled", u)
	}
	if u := decodeUser(t, e.patchUserAs(alice.ID, map[string]any{"disabled": false}, ""), http.StatusOK); u.Disabled {
		t.Errorf("user = %+v, want enabled", u)
	}
	// Still a bad request when it sets nothing, and a 404 for an account that is not there.
	assertError(t, e.patchUserAs(alice.ID, map[string]any{}, ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.patchUserAs(9999, map[string]any{"disabled": true}, ""), http.StatusNotFound, "not_found")
}

// There is no way to make an existing account an admin through PATCH, so there is
// nothing to promote with; a role in the body is not acted on, password or not.
func TestPatchCannotPromoteAnAccount(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	assertError(t, e.patchUserAs(alice.ID, map[string]any{"role": "admin"}, ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.patchUserAs(alice.ID, map[string]any{"role": "admin"}, adminPassword), http.StatusBadRequest, "bad_request")
	decodeUser(t, e.patchUserAs(alice.ID, map[string]any{"disabled": false, "role": "admin"}, adminPassword), http.StatusOK)
	if u, err := e.store.GetUser(alice.ID); err != nil || u.Role != models.RoleUser {
		t.Errorf("user = %+v, %v: PATCH promoted the account", u, err)
	}
}

// The step-up counts against the same sign-in limits as the reset, so guessing
// the password through these routes gets no more guesses than at sign-in.
func TestGuessingTheStepUpPasswordThroughAccountChangesIsRateLimited(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	for i := range 10 {
		var rec *httptest.ResponseRecorder
		if i%2 == 0 {
			rec = e.createUserAs("dave", models.RoleAdmin, "wrong-password")
		} else {
			rec = e.patchUserAs(alice.ID, map[string]any{"password": "reset-password-123"}, "wrong-password")
		}
		assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	}
	assertError(t, e.createUserAs("dave", models.RoleAdmin, adminPassword), http.StatusTooManyRequests, "rate_limited")
	assertError(t, e.patchUserAs(alice.ID, map[string]any{"password": "reset-password-123"}, adminPassword), http.StatusTooManyRequests, "rate_limited")
	assertError(t, e.postJSON("/login", loginBody(adminName, adminPassword), anonymous...), http.StatusTooManyRequests, "rate_limited")
	if n := e.userCount(); n != 2 {
		t.Errorf("%d users exist, want 2", n)
	}
	e.logs.entries(t) // the log is valid JSON throughout
}

// Refusals are logged like a refused reset: a warning with the acting admin, the
// target and a reason, and no password.
func TestARefusedAccountChangeIsLoggedAsAWarning(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	assertError(t, e.createUserAs("dave", models.RoleAdmin, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, e.patchUserAs(alice.ID, map[string]any{"password": "reset-password-123"}, "wrong-password"), http.StatusUnauthorized, "invalid_credentials")
	var refused []map[string]any
	for _, m := range e.logs.entries(t) {
		if m["msg"] == accountChangeRefusedMsg {
			refused = append(refused, m)
		}
	}
	if len(refused) != 2 {
		t.Fatalf("%d records of a refused change, want 2; log:\n%s", len(refused), e.logs.String())
	}
	for i, action := range []string{"create_admin", "set_password"} {
		m := refused[i]
		if m["level"] != "WARN" || m["reason"] != "wrong_password" || m["action"] != action || m["admin_id"] != float64(e.admin.ID) {
			t.Errorf("record %d = %v", i, m)
		}
	}
	for _, secret := range []string{"wrong-password", adminPassword, "reset-password-123", "dave-password-1"} {
		if strings.Contains(e.logs.String(), secret) {
			t.Errorf("the log contains %q", secret)
		}
	}
}

// The attack this closes: a stolen admin token cannot make an admin whose password
// it knows, nor set a known password on the victim, so it has nothing to reset
// two-step verification with.
func TestAStolenAdminSessionCannotReachTheResetThroughAccountChanges(t *testing.T) {
	e := newEnv(t)
	victim := e.newMFAAccount("victim")
	victim.enroll()

	assertError(t, e.createUserAs("x", models.RoleAdmin, ""), http.StatusBadRequest, "bad_request")
	assertError(t, e.patchUserAs(e.admin.ID, map[string]any{"password": "attacker-chosen-1"}, ""), http.StatusForbidden, "forbidden")
	assertError(t, e.tryLogin("x", "x-password-1"), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, e.tryLogin(adminName, "attacker-chosen-1"), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, e.resetMFA(e.adminToken, victim.user.ID, "x-password-1"), http.StatusUnauthorized, "invalid_credentials")
	if !victim.status().Enabled {
		t.Fatalf("two-step verification was reset")
	}
}
