package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

const day = 24 * time.Hour

func TestMissingTokenIs401(t *testing.T) {
	e := newEnv(t)
	rec := e.get("/tracks", anonymous...)
	assertError(t, rec, http.StatusUnauthorized, "unauthorized")
	if got := rec.Header().Get("WWW-Authenticate"); got != "Bearer" {
		t.Errorf("WWW-Authenticate = %q, want Bearer", got)
	}
}

func TestMalformedAuthorizationHeadersAre401(t *testing.T) {
	e := newEnv(t)
	for _, h := range []string{"Basic YWxpY2U6cHc=", "Bearer", "Bearer ", "bearer", e.adminToken, "Token " + e.adminToken} {
		assertError(t, e.get("/tracks", "Authorization", h), http.StatusUnauthorized, "unauthorized")
	}
	// The scheme is case-insensitive (RFC 9110).
	if rec := e.get("/tracks", "Authorization", "bEaReR "+e.adminToken); rec.Code != http.StatusOK {
		t.Errorf("lowercase scheme: status %d", rec.Code)
	}
}

// Tokens in a URL would end up in proxy logs and browser history.
func TestTokenInTheQueryStringIsNotAccepted(t *testing.T) {
	e := newEnv(t)
	for _, q := range []string{"token", "access_token", "session"} {
		rec := e.get(fmt.Sprintf("/tracks?%s=%s", q, e.adminToken), anonymous...)
		assertError(t, rec, http.StatusUnauthorized, "unauthorized")
	}
}

// Criterion: an expired or revoked token gets 401 with code session_expired.
func TestUnknownTokenIsSessionExpired(t *testing.T) {
	e := newEnv(t)
	rec := e.get("/tracks", bearer("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")...)
	assertError(t, rec, http.StatusUnauthorized, "session_expired")
	if got := rec.Header().Get("WWW-Authenticate"); !strings.HasPrefix(got, "Bearer") {
		t.Errorf("WWW-Authenticate = %q", got)
	}
}

func TestExpiredTokenIsSessionExpired(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	s := e.login(aliceName, alicePassword)
	if rec := e.get("/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Fatalf("fresh token: %d", rec.Code)
	}
	e.clock.Advance(30*day + time.Second)
	assertError(t, e.get("/tracks", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
	// Every endpoint says so, not just the library.
	assertError(t, e.get("/me", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
	assertError(t, e.postJSON("/logout", "", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
}

func TestRevokedTokenIsSessionExpired(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	s := e.login(aliceName, alicePassword)

	if rec := e.postJSON("/logout", "", bearer(s.Token)...); rec.Code != http.StatusNoContent {
		t.Fatalf("logout: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.get("/tracks", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
	if n := countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM sessions WHERE hex(token_hash) = '%X'", auth.HashToken(s.Token))); n != 0 {
		t.Errorf("the session row remains after logout")
	}
}

func TestLogoutEndsOnlyThatDevice(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	phone := e.login(aliceName, alicePassword)
	tablet := e.login(aliceName, alicePassword)

	if rec := e.postJSON("/logout", "", bearer(phone.Token)...); rec.Code != http.StatusNoContent {
		t.Fatalf("logout: %d", rec.Code)
	}
	if rec := e.get("/tracks", bearer(tablet.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the other device was signed out: %d", rec.Code)
	}
}

// A session that is in use stays signed in; one that is not, expires.
func TestSessionExpirySlidesWithUse(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	s := e.login(aliceName, alicePassword)

	e.clock.Advance(20 * day)
	if rec := e.get("/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Fatalf("day 20: %d", rec.Code)
	}
	e.clock.Advance(20 * day) // day 40, which is past the original expiry
	if rec := e.get("/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Fatalf("day 40, after use on day 20: %d", rec.Code)
	}
	e.clock.Advance(31 * day) // unused for more than 30 days
	assertError(t, e.get("/tracks", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
}

// Writing last_used_at on every request would put every stream and cover
// behind the single database writer.
func TestLastUsedIsNotWrittenOnEveryRequest(t *testing.T) {
	e := newEnv(t)
	lastUsed := func() int64 {
		var v int64
		rawQuery(t, e, "SELECT last_used_at FROM sessions WHERE user_id = "+fmt.Sprint(e.admin.ID), &v)
		return v
	}
	start := lastUsed()

	e.clock.Advance(time.Minute)
	e.get("/tracks")
	if got := lastUsed(); got != start {
		t.Errorf("last_used_at changed after 1 minute (%d to %d); it should only update every few minutes", start, got)
	}
	e.clock.Advance(15 * time.Minute)
	e.get("/tracks")
	if got := lastUsed(); got != e.clock.Now().Unix() {
		t.Errorf("last_used_at = %d after 16 minutes, want %d", got, e.clock.Now().Unix())
	}
}

func TestExpiredSessionsArePurgedAtLogin(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	e.login(aliceName, alicePassword)
	e.clock.Advance(31 * day)
	e.login(aliceName, alicePassword)
	if n := countRows(t, e, "SELECT COUNT(*) FROM sessions"); n != 1 {
		t.Errorf("%d sessions remain, want only the new one (the admin's and the first login expired)", n)
	}
}

func TestMeReturnsTheSignedInUser(t *testing.T) {
	e := newEnv(t)
	rec := e.get("/me")
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d %s", rec.Code, rec.Body.String())
	}
	body := rec.Body.String()
	for _, want := range []string{`"username":"admin"`, `"role":"admin"`, `"id":`} {
		if !strings.Contains(body, want) {
			t.Errorf("GET /me = %s, missing %s", body, want)
		}
	}
	for _, secret := range []string{"password", "argon2", "hash"} {
		if strings.Contains(strings.ToLower(body), secret) {
			t.Errorf("GET /me exposes %q: %s", secret, body)
		}
	}
}

func TestChangePassword(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	phone := e.login(aliceName, alicePassword)
	tablet := e.login(aliceName, alicePassword)
	change := func(current, next string) *httptest.ResponseRecorder {
		return e.postJSON("/me/password", fmt.Sprintf(`{"current_password":%q,"new_password":%q}`, current, next), bearer(phone.Token)...)
	}

	env := assertError(t, change("not my password", "a brand new password"), http.StatusUnauthorized, "invalid_credentials")
	if strings.Contains(env.Error.Message, "invalid username or password") {
		t.Errorf("message %q should say the current password is wrong", env.Error.Message)
	}
	assertError(t, change(alicePassword, "p4ss!"), http.StatusBadRequest, "bad_request")
	if rec := e.tryLogin(aliceName, alicePassword); rec.Code != http.StatusOK {
		t.Fatalf("a rejected change altered the password: %d", rec.Code)
	}

	if rec := change(alicePassword, "a brand new password"); rec.Code != http.StatusNoContent {
		t.Fatalf("change: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")
	e.login(aliceName, "a brand new password")
	// The device that changed it stays signed in; every other device does not.
	if rec := e.get("/me", bearer(phone.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the session that changed the password was ended: %d", rec.Code)
	}
	assertError(t, e.get("/me", bearer(tablet.Token)...), http.StatusUnauthorized, "session_expired")
}

func TestChangePasswordGuessesAreRateLimited(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	for range 10 {
		rec := e.postJSON("/me/password", `{"current_password":"wrong","new_password":"a brand new password"}`, bearer(token)...)
		assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	}
	rec := e.postJSON("/me/password", fmt.Sprintf(`{"current_password":%q,"new_password":"a brand new password"}`, alicePassword), bearer(token)...)
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
}

// Criterion: neither the password nor the token appears in any log line.
func TestNoSecretsInLogs(t *testing.T) {
	e := newBareEnv(t, withSetupCode(testSetupCode))
	const pw, newPW = "log-test-password-1", "log-test-password-2"

	setup := decodeSession(t, e.postJSON("/setup", setupBody(testSetupCode, "owner", pw), anonymous...), http.StatusCreated)
	e.tryLogin("owner", "wrong-password-xyz")
	e.tryLogin("nobody", "wrong-password-abc")
	login := e.login("owner", pw)
	e.get("/tracks?limit=5&q=secret-query-value", bearer(login.Token)...)
	e.get("/tracks", "Authorization", "Bearer made-up-token-value-123")
	e.postJSON("/me/password", fmt.Sprintf(`{"current_password":%q,"new_password":%q}`, pw, newPW), bearer(login.Token)...)
	inv := e.postJSON("/invites", `{}`, bearer(login.Token)...)
	e.postJSON("/logout", "", bearer(login.Token)...)
	// Two-step verification: its secret, link, codes and challenge never reach the
	// log either (the fuller version of this check is in mfa_test.go).
	signedIn := e.login("owner", newPW)
	acct := &mfaAccount{t: t, e: e, user: signedIn.User, password: newPW, token: signedIn.Token}
	enrol := acct.start()
	acct.post("/me/mfa/enroll/confirm", jsonBody("code", acct.code()))
	e.clock.Advance(30 * time.Second)
	challenge := acct.challenge()
	badCode := acct.wrong()
	acct.step2(challenge, "code", badCode)
	mfaSecrets := map[string]string{
		"authenticator secret": totp.EncodeSecret(acct.secret), "enrolment link": enrol.URI, "challenge token": challenge,
	}

	// Fail the rate limit too, which logs.
	for range 12 {
		e.tryLogin("owner", "wrong-password-xyz")
	}

	out := e.logs.String()
	for name, secret := range mfaSecrets {
		if strings.Contains(out, secret) {
			t.Errorf("the log contains the %s", name)
		}
	}
	if logContainsCode(out, badCode) {
		t.Errorf("the log contains a code that was sent")
	}
	var inviteCode string
	if i := strings.Index(inv.Body.String(), `"code":"`); i >= 0 {
		inviteCode = strings.SplitN(inv.Body.String()[i+8:], `"`, 2)[0]
	}
	for name, secret := range map[string]string{
		"password": pw, "new password": newPW, "wrong password": "wrong-password-xyz", "other wrong password": "wrong-password-abc",
		"setup token": setup.Token, "login token": login.Token, "bad token": "made-up-token-value-123",
		"setup code": testSetupCode, "invite code": inviteCode, "query value": "secret-query-value",
		"Authorization header": "Authorization", "bearer": "Bearer ",
	} {
		if secret != "" && strings.Contains(out, secret) {
			t.Errorf("the log contains the %s", name)
		}
	}
	if inviteCode == "" {
		t.Errorf("no invite code was issued to check against: %s", inv.Body.String())
	}
	if len(out) == 0 {
		t.Errorf("nothing was logged at all")
	}
}

// /health stays open so container health checks and the app's connect screen work.
func TestHealthStaysOpen(t *testing.T) {
	e := newEnv(t)
	for _, headers := range [][]string{anonymous, {"Authorization", "Bearer garbage"}} {
		rec := e.get("/health", headers...)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"status":"ok"`) {
			t.Errorf("GET /health with %v: %d %s", headers, rec.Code, rec.Body.String())
		}
	}
}
