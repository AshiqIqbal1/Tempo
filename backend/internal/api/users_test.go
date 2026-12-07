package api

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func userJSON(username, password, role string) string {
	m := map[string]string{"username": username, "password": password}
	if role != "" {
		m["role"] = role
	}
	b, _ := json.Marshal(m)
	return string(b)
}

func decodeUser(t *testing.T, rec *httptest.ResponseRecorder, status int) models.User {
	t.Helper()
	if rec.Code != status {
		t.Fatalf("status = %d, want %d; body %s", rec.Code, status, rec.Body.String())
	}
	var u models.User
	if err := json.Unmarshal(rec.Body.Bytes(), &u); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return u
}

func TestAdminCreatesAccounts(t *testing.T) {
	e := newEnv(t)
	u := decodeUser(t, e.postJSON("/users", userJSON("Carol", "carol-password-1", ""), bearer(e.adminToken)...), http.StatusCreated)
	if u.Username != "Carol" || u.Role != models.RoleUser || u.ID == 0 || u.Disabled {
		t.Errorf("created user = %+v, want an enabled regular user", u)
	}
	if s := e.login("carol", "carol-password-1"); s.User.ID != u.ID {
		t.Errorf("the new account cannot sign in")
	}
	a := decodeUser(t, e.createUserAs("dave", "admin", adminPassword), http.StatusCreated)
	if a.Role != models.RoleAdmin {
		t.Errorf("role = %q, want admin", a.Role)
	}

	assertError(t, e.postJSON("/users", userJSON("CAROL", "another-password-1", ""), bearer(e.adminToken)...), http.StatusConflict, "conflict")
	assertError(t, e.postJSON("/users", userJSON("x", "another-password-1", ""), bearer(e.adminToken)...), http.StatusBadRequest, "bad_request")
	assertError(t, e.postJSON("/users", userJSON("erin", "p4ss!", ""), bearer(e.adminToken)...), http.StatusBadRequest, "bad_request")
	assertError(t, e.postJSON("/users", userJSON("erin", "erin-password-12", "root"), bearer(e.adminToken)...), http.StatusBadRequest, "bad_request")
}

func TestListUsersShowsPlaylistCountsAndNoSecrets(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	if rec := e.postJSON("/playlists", `{"name":"Mine"}`, bearer(token)...); rec.Code != http.StatusOK {
		t.Fatalf("create playlist: %d", rec.Code)
	}
	rec := e.get("/users", bearer(e.adminToken)...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /users: %d %s", rec.Code, rec.Body.String())
	}
	var users []struct {
		Username      string `json:"username"`
		Role          string `json:"role"`
		PlaylistCount int    `json:"playlist_count"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &users); err != nil || len(users) != 2 {
		t.Fatalf("users = %s (err %v)", rec.Body.String(), err)
	}
	if users[0].Username != "admin" || users[1].Username != "alice" || users[1].PlaylistCount != 1 {
		t.Errorf("users = %+v, want admin then alice with 1 playlist", users)
	}
	for _, secret := range []string{"password", "argon2", "token"} {
		if strings.Contains(strings.ToLower(rec.Body.String()), secret) {
			t.Errorf("GET /users exposes %q", secret)
		}
	}
}

func TestOnlyAdminsManageAccountsAndInvites(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	for _, tc := range []struct{ method, path, body string }{
		{"GET", "/users", ""},
		{"POST", "/users", userJSON("mallory", "mallory-password-1", "admin")},
		{"PATCH", fmt.Sprintf("/users/%d", alice.ID), `{"disabled":true}`},
		{"DELETE", fmt.Sprintf("/users/%d", e.admin.ID), ""},
		{"POST", "/invites", `{}`},
		{"GET", "/invites", ""},
		{"DELETE", "/invites/1", ""},
	} {
		rec := e.sendJSON(tc.method, tc.path, tc.body, bearer(token)...)
		assertError(t, rec, http.StatusForbidden, "forbidden")
	}
	// Nothing happened.
	if n := countRows(t, e, "SELECT COUNT(*) FROM users"); n != 2 {
		t.Errorf("%d users exist, want 2", n)
	}
	if _, err := e.store.GetUser(e.admin.ID); err != nil {
		t.Errorf("the admin was deleted by a regular user: %v", err)
	}
}

// Criterion: given an admin deletes a user, that user's sessions stop working
// immediately and their playlists are deleted (the owner's answer to OQ6 is
// still open; this is the recommended one).
func TestDeletingAUserEndsTheirSessionsAtOnce(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	second := e.login(aliceName, alicePassword)
	_, bobToken := e.newAccount("bob", "bob-password-12", models.RoleUser)
	if rec := e.postJSON("/playlists", `{"name":"Alice mix"}`, bearer(token)...); rec.Code != http.StatusOK {
		t.Fatal(rec.Body.String())
	}
	if rec := e.postJSON("/playlists", `{"name":"Bob mix"}`, bearer(bobToken)...); rec.Code != http.StatusOK {
		t.Fatal(rec.Body.String())
	}

	rec := e.do(http.MethodDelete, fmt.Sprintf("/users/%d", alice.ID), nil, bearer(e.adminToken)...)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("DELETE /users/%d: %d %s", alice.ID, rec.Code, rec.Body.String())
	}
	for _, tok := range []string{token, second.Token} {
		assertError(t, e.get("/tracks", bearer(tok)...), http.StatusUnauthorized, "session_expired")
	}
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")
	if n := countRows(t, e, "SELECT COUNT(*) FROM playlists WHERE name = 'Alice mix'"); n != 0 {
		t.Errorf("the deleted user's playlist remains")
	}
	// Other users are untouched.
	if rec := e.get("/me", bearer(bobToken)...); rec.Code != http.StatusOK {
		t.Errorf("bob was signed out: %d", rec.Code)
	}
	if n := countRows(t, e, "SELECT COUNT(*) FROM playlists WHERE name = 'Bob mix'"); n != 1 {
		t.Errorf("bob's playlist was deleted")
	}
}

func TestLastAdminCannotBeDeleted(t *testing.T) {
	e := newEnv(t)
	rec := e.do(http.MethodDelete, fmt.Sprintf("/users/%d", e.admin.ID), nil, bearer(e.adminToken)...)
	assertError(t, rec, http.StatusConflict, "conflict")
	if rec := e.get("/me", bearer(e.adminToken)...); rec.Code != http.StatusOK {
		t.Errorf("the admin lost the session: %d", rec.Code)
	}
	// With a second admin, the first can go.
	second, _ := e.newAccount("second", "second-password-1", models.RoleAdmin)
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/users/%d", e.admin.ID), nil, bearer(e.adminToken)...); rec.Code != http.StatusNoContent {
		t.Errorf("deleting one of two admins: %d %s", rec.Code, rec.Body.String())
	}
	assertError(t, e.do(http.MethodDelete, fmt.Sprintf("/users/%d", second.ID), nil, bearer(e.login("second", "second-password-1").Token)...),
		http.StatusConflict, "conflict")
}

func TestDeleteUserValidatesTheID(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.do(http.MethodDelete, "/users/9999", nil), http.StatusNotFound, "not_found")
	assertError(t, e.do(http.MethodDelete, "/users/abc", nil), http.StatusBadRequest, "bad_request")
	assertError(t, e.do(http.MethodDelete, "/users/0", nil), http.StatusBadRequest, "bad_request")
}

func TestAdminDisablesAndEnablesAnAccount(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	path := fmt.Sprintf("/users/%d", alice.ID)

	u := decodeUser(t, e.sendJSON("PATCH", path, `{"disabled":true}`), http.StatusOK)
	if !u.Disabled {
		t.Errorf("user = %+v, want disabled", u)
	}
	assertError(t, e.get("/tracks", bearer(token)...), http.StatusUnauthorized, "session_expired")
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")

	u = decodeUser(t, e.sendJSON("PATCH", path, `{"disabled":false}`), http.StatusOK)
	if u.Disabled {
		t.Errorf("user = %+v, want enabled", u)
	}
	e.login(aliceName, alicePassword)

	// The last enabled admin cannot lock everyone out.
	assertError(t, e.sendJSON("PATCH", fmt.Sprintf("/users/%d", e.admin.ID), `{"disabled":true}`), http.StatusConflict, "conflict")
	assertError(t, e.sendJSON("PATCH", "/users/9999", `{"disabled":true}`), http.StatusNotFound, "not_found")
}

func TestAdminResetsAPassword(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	path := fmt.Sprintf("/users/%d", alice.ID)

	assertError(t, e.sendJSON("PATCH", path, `{}`), http.StatusBadRequest, "bad_request")
	assertError(t, e.sendJSON("PATCH", path, `{"password":"p4ss!","admin_password":"`+adminPassword+`"}`), http.StatusBadRequest, "bad_request")

	decodeUser(t, e.sendJSON("PATCH", path, `{"password":"reset-password-123","admin_password":"`+adminPassword+`"}`), http.StatusOK)
	assertError(t, e.get("/me", bearer(token)...), http.StatusUnauthorized, "session_expired")
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")
	e.login(aliceName, "reset-password-123")
}

var inviteCodePattern = regexp.MustCompile(`^[0-9A-HJKMNP-TV-Z]{5}(-[0-9A-HJKMNP-TV-Z]{5}){3}$`)

type inviteBody struct {
	ID        int64     `json:"id"`
	Code      string    `json:"code"`
	Role      string    `json:"role"`
	ExpiresAt time.Time `json:"expires_at"`
}

func (e *testEnv) newInvite(body string) inviteBody {
	e.t.Helper()
	rec := e.postJSON("/invites", body, bearer(e.adminToken)...)
	if rec.Code != http.StatusCreated {
		e.t.Fatalf("POST /invites: %d %s", rec.Code, rec.Body.String())
	}
	var inv inviteBody
	if err := json.Unmarshal(rec.Body.Bytes(), &inv); err != nil {
		e.t.Fatal(err)
	}
	return inv
}

func registerBody(code, username, password string) string {
	b, _ := json.Marshal(map[string]string{"invite_code": code, "username": username, "password": password})
	return string(b)
}

func TestInviteCodeCreatesOneAccount(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	if !inviteCodePattern.MatchString(inv.Code) || inv.Role != models.RoleUser || inv.ID == 0 {
		t.Fatalf("invite = %+v", inv)
	}
	if want := e.clock.Now().Add(7 * day); !inv.ExpiresAt.Equal(want) {
		t.Errorf("expires_at = %v, want %v (7 days)", inv.ExpiresAt, want)
	}

	s := decodeSession(t, e.postJSON("/register", registerBody(strings.ToLower(inv.Code), "newbie", "newbie-password-1"), anonymous...), http.StatusCreated)
	if s.User.Username != "newbie" || s.User.Role != models.RoleUser {
		t.Errorf("registered user = %+v", s.User)
	}
	if rec := e.get("/me", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the new account's token does not work: %d", rec.Code)
	}
	e.login("newbie", "newbie-password-1")

	// One code, one account.
	rec := e.postJSON("/register", registerBody(inv.Code, "second", "second-password-1"), anonymous...)
	assertError(t, rec, http.StatusForbidden, "forbidden")
	if n := countRows(t, e, "SELECT COUNT(*) FROM users WHERE username = 'second'"); n != 0 {
		t.Errorf("a used invite created a second account")
	}
}

func TestInviteCodeIsStoredHashed(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	for _, f := range []string{e.dbPath, e.dbPath + "-wal"} {
		if data, err := os.ReadFile(f); err == nil && bytes.Contains(data, []byte(inv.Code)) {
			t.Errorf("%s contains the plaintext invite code", f)
		}
	}
	list := e.get("/invites", bearer(e.adminToken)...)
	if list.Code != http.StatusOK || strings.Contains(list.Body.String(), inv.Code) || !strings.Contains(list.Body.String(), `"id":`) {
		t.Errorf("GET /invites = %d %s; it must list the invite without its code", list.Code, list.Body.String())
	}
}

// An invite always makes a regular user, even when the request asks for an admin.
func TestInviteAlwaysMakesARegularUser(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{"role":"admin"}`)
	if inv.Role != models.RoleUser {
		t.Errorf("invite role = %q, want user", inv.Role)
	}
	s := decodeSession(t, e.postJSON("/register", registerBody(inv.Code, "second-user", "second-password-1"), anonymous...), http.StatusCreated)
	if s.User.Role != models.RoleUser {
		t.Errorf("registered role = %q, want user", s.User.Role)
	}
}

func TestInviteCodeExpires(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	e.clock.Advance(7*day + time.Second)
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "late", "late-password-123"), anonymous...), http.StatusForbidden, "forbidden")
	if list := e.get("/invites", bearer(e.adminToken)...); strings.Contains(list.Body.String(), `"id":`) {
		t.Errorf("an expired invite is still listed: %s", list.Body.String())
	}
}

func TestBadInviteCodesAreRejected(t *testing.T) {
	e := newEnv(t)
	e.newInvite(`{}`)
	for _, code := range []string{"", "ZZZZZ-ZZZZZ-ZZZZZ-ZZZZZ", "not a code"} {
		assertError(t, e.postJSON("/register", registerBody(code, "newbie", "newbie-password-1"), anonymous...), http.StatusForbidden, "forbidden")
	}
	if n := countRows(t, e, "SELECT COUNT(*) FROM users"); n != 1 {
		t.Errorf("%d users exist, want only the admin", n)
	}
}

func TestInviteIsKeptWhenTheDetailsAreWrong(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "x", "newbie-password-1"), anonymous...), http.StatusBadRequest, "bad_request")
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "newbie", "p4ss!"), anonymous...), http.StatusBadRequest, "bad_request")
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "ADMIN", "newbie-password-1"), anonymous...), http.StatusConflict, "conflict")
	decodeSession(t, e.postJSON("/register", registerBody(inv.Code, "newbie", "newbie-password-1"), anonymous...), http.StatusCreated)
}

func TestInviteGuessesCountTowardsTheAddressLimit(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	for i := range 30 {
		assertError(t, e.postJSON("/register", registerBody(fmt.Sprintf("AAAAA-AAAAA-AAAAA-%05d", i), "newbie", "newbie-password-1"), anonymous...), http.StatusForbidden, "forbidden")
	}
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "newbie", "newbie-password-1"), anonymous...), http.StatusTooManyRequests, "rate_limited")
}

func TestAdminRevokesAnInvite(t *testing.T) {
	e := newEnv(t)
	inv := e.newInvite(`{}`)
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/invites/%d", inv.ID), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("DELETE /invites/%d: %d %s", inv.ID, rec.Code, rec.Body.String())
	}
	assertError(t, e.postJSON("/register", registerBody(inv.Code, "newbie", "newbie-password-1"), anonymous...), http.StatusForbidden, "forbidden")
	assertError(t, e.do(http.MethodDelete, fmt.Sprintf("/invites/%d", inv.ID), nil), http.StatusNotFound, "not_found")
	assertError(t, e.do(http.MethodDelete, "/invites/abc", nil), http.StatusBadRequest, "bad_request")
}

func TestPlaylistsAreOwnedByTheirCreator(t *testing.T) {
	e := newEnv(t)
	alice, aliceToken := e.newAccount(aliceName, alicePassword, models.RoleUser)
	if rec := e.postJSON("/playlists", `{"name":"Favourites"}`, bearer(aliceToken)...); rec.Code != http.StatusOK {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	var owner int64
	var kind string
	rawQuery(t, e, "SELECT owner_id FROM playlists WHERE name = 'Favourites'", &owner)
	rawQuery(t, e, "SELECT kind FROM playlists WHERE name = 'Favourites'", &kind)
	if owner != alice.ID || kind != "user" {
		t.Errorf("playlist owner = %d kind = %q, want alice %d and user", owner, kind, alice.ID)
	}
	// A duplicate by the same user is still a conflict, and another user may
	// reuse the name.
	assertError(t, e.postJSON("/playlists", `{"name":"Favourites"}`, bearer(aliceToken)...), http.StatusConflict, "conflict")
	if rec := e.postJSON("/playlists", `{"name":"Favourites"}`, bearer(e.adminToken)...); rec.Code != http.StatusOK {
		t.Errorf("a second user creating the same name: %d %s", rec.Code, rec.Body.String())
	}
}

// An admin's own password needs the current one, so a stolen admin session
// cannot set a new one through the admin route.
func TestAdminCannotSetTheirOwnPasswordWithoutTheCurrentOne(t *testing.T) {
	e := newEnv(t)
	path := fmt.Sprintf("/users/%d", e.admin.ID)
	assertError(t, e.sendJSON("PATCH", path, `{"password":"taken-over-password-1"}`), http.StatusForbidden, "forbidden")
	assertError(t, e.tryLogin(adminName, "taken-over-password-1"), http.StatusUnauthorized, "invalid_credentials")
	e.login(adminName, adminPassword)
	if rec := e.get("/me", bearer(e.adminToken)...); rec.Code != http.StatusOK {
		t.Errorf("the admin's session ended: %d %s", rec.Code, rec.Body.String())
	}
}

// A new password set while someone's sign-in is checking the old one wins: that
// sign-in gets no session.
func TestASignInCheckingTheOldPasswordGetsNoSessionAfterAReset(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)

	gate := e.hasher.hold(t)
	late := make(chan *httptest.ResponseRecorder, 1)
	go func() { late <- e.tryLogin(aliceName, alicePassword) }()
	reached(t, gate.reached, "the sign-in's password check")
	decodeUser(t, e.sendJSON("PATCH", fmt.Sprintf("/users/%d", alice.ID), `{"password":"reset-password-123","admin_password":"`+adminPassword+`"}`), http.StatusOK)
	gate.let()

	assertError(t, <-late, http.StatusUnauthorized, "invalid_credentials")
	if n := e.sessionCount(alice.ID); n != 0 {
		t.Errorf("%d sessions after the reset, want none", n)
	}
	e.login(aliceName, "reset-password-123")
}
