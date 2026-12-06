package api

import (
	"fmt"
	"net/http"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// publicRoutes are the only routes that work without a session, in both the
// unprefixed tree and under /api/v1.
var publicRoutes = func() map[string]bool {
	m := map[string]bool{}
	for _, route := range []string{"GET /health", "POST /setup", "POST /login", "POST /register"} {
		m[route] = true
		m[v1Pattern(route)] = true
	}
	// The code step of a sign-in exists under /api/v1 only, and is public like the
	// password step that comes before it.
	m[v1Pattern("POST /login/mfa")] = true
	return m
}()

var routeIDs = strings.NewReplacer("{id}", "1", "{trackId}", "1")

// Criterion: given no token, the API answers 401. Every route that is not on
// the public list is checked, so a route added later without protection fails
// here.
func TestEveryRouteExceptThePublicOnesRequiresASession(t *testing.T) {
	e := newEnv(t)
	routes := e.handler.routes
	if len(routes) < 25 {
		t.Fatalf("only %d routes are registered, the test would prove little", len(routes))
	}
	seenPublic, seenV1 := 0, 0
	for _, route := range routes {
		method, path, _ := strings.Cut(route, " ")
		if strings.HasPrefix(path, apiV1+"/") {
			seenV1++
		}
		target := routeIDs.Replace(path)
		rec := e.do(method, target, strings.NewReader("{}"), "Content-Type", "application/json", "Authorization", "")
		if publicRoutes[route] {
			seenPublic++
			if rec.Code == http.StatusUnauthorized {
				t.Errorf("%s answered 401 without a token, but it is public", route)
			}
			continue
		}
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("%s without a token: status %d, want 401", route, rec.Code)
		}
		// And a bad token is an expired session, not a pass.
		rec = e.do(method, target, strings.NewReader("{}"), "Content-Type", "application/json", "Authorization", "Bearer bogus")
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("%s with an unknown token: status %d, want 401", route, rec.Code)
		}
	}
	if seenPublic != len(publicRoutes) {
		t.Errorf("found %d of %d public routes in the router", seenPublic, len(publicRoutes))
	}
	if seenV1 < 25 {
		t.Errorf("only %d routes under %s were checked", seenV1, apiV1)
	}
}

// Every route that exists under /api/v1 has the same protection as its
// unprefixed twin: public, admin or signed-in. A route registered in one tree
// only is allowed (the paginated lists), but an admin route must be admin in
// both.
func TestV1RoutesAreProtectedLikeTheirUnprefixedTwins(t *testing.T) {
	e := newEnv(t)
	admin := map[string]bool{}
	for _, route := range e.handler.adminRoutes {
		admin[route] = true
	}
	for _, route := range e.handler.routes {
		method, path, _ := strings.Cut(route, " ")
		if strings.HasPrefix(path, apiV1+"/") {
			continue
		}
		twin := method + " " + apiV1 + path
		if publicRoutes[route] != publicRoutes[twin] {
			t.Errorf("%s and %s differ in being public", route, twin)
		}
		if admin[route] {
			if !admin[twin] {
				t.Errorf("%s is admin-only but %s is not registered as admin-only", route, twin)
			}
		}
	}
}

// Criterion: given no token, streams and art are 401, while /health stays open.
func TestStreamAndArtworkNeedAToken(t *testing.T) {
	e := newEnv(t)
	id := e.addTrack(models.Track{Title: "song", Path: e.addFile("A/song.mp3", []byte("audio bytes"))})
	for _, path := range []string{
		fmt.Sprintf("/tracks/%d/stream", id),
		fmt.Sprintf("/tracks/%d/stream?quality=low", id),
		fmt.Sprintf("/tracks/%d/art", id),
		fmt.Sprintf("/tracks/%d/art/thumbnail", id),
		fmt.Sprintf("/api/v1/tracks/%d/stream", id),
		fmt.Sprintf("/api/v1/tracks/%d/art", id),
		fmt.Sprintf("/api/v1/tracks/%d/art/thumbnail", id),
	} {
		assertError(t, e.get(path, anonymous...), http.StatusUnauthorized, "unauthorized")
		assertError(t, e.get(path, bearer("bogus")...), http.StatusUnauthorized, "session_expired")
	}
	rec := e.get(fmt.Sprintf("/tracks/%d/stream", id), bearer(e.adminToken)...)
	if rec.Code != http.StatusOK || rec.Body.String() != "audio bytes" {
		t.Errorf("stream with a token: %d %q", rec.Code, rec.Body.String())
	}
	// Range requests keep working behind the token.
	rec = e.get(fmt.Sprintf("/tracks/%d/stream", id), "Range", "bytes=0-4", "Authorization", "Bearer "+e.adminToken)
	if rec.Code != http.StatusPartialContent || rec.Body.String() != "audio" {
		t.Errorf("range request with a token: %d %q", rec.Code, rec.Body.String())
	}
}

// Admin routes are closed to regular users, whatever the route table says.
func TestAdminRoutesAreClosedToRegularUsers(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	admin := e.handler.adminRoutes
	if len(admin) < 7 {
		t.Fatalf("only %d admin routes registered: %v", len(admin), admin)
	}
	for _, route := range admin {
		method, path, _ := strings.Cut(route, " ")
		rec := e.do(method, routeIDs.Replace(path), strings.NewReader("{}"), "Content-Type", "application/json", "Authorization", "Bearer "+token)
		if rec.Code != http.StatusForbidden {
			t.Errorf("%s as a regular user: status %d, want 403", route, rec.Code)
		}
	}
}

// A regular user cannot start a library scan; an admin can.
func TestScanNeedsTheAdminRole(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	rec := e.do(http.MethodPost, "/scan", nil, "Authorization", "Bearer "+token)
	assertError(t, rec, http.StatusForbidden, "forbidden")

	rec = e.do(http.MethodPost, "/scan", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("admin POST /scan: status %d, want 200; body %s", rec.Code, rec.Body.String())
	}
}

// Authentication runs before anything else about the request is looked at.
func TestAuthenticationComesBeforeValidation(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.get("/tracks/not-a-number/stream", anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.postJSON("/playlists", `not json`, anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.get("/tracks?limit=abc", anonymous...), http.StatusUnauthorized, "unauthorized")
}

// The account routes work under /api/v1 too: sign in, use the token on the
// paginated list, and sign out.
func TestAccountsWorkUnderAPIV1(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)

	s := decodeSession(t, e.postJSON(apiV1+"/login", loginBody(aliceName, alicePassword), anonymous...), http.StatusOK)
	if rec := e.get(apiV1+"/me", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("GET %s/me with the token: %d", apiV1, rec.Code)
	}
	if rec := e.get(apiV1+"/tracks", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("GET %s/tracks with the token: %d", apiV1, rec.Code)
	}
	if rec := e.get(apiV1+"/tracks", anonymous...); rec.Code != http.StatusUnauthorized {
		t.Errorf("GET %s/tracks without a token: %d, want 401", apiV1, rec.Code)
	}
	if rec := e.get(apiV1+"/health", anonymous...); rec.Code != http.StatusOK {
		t.Errorf("GET %s/health without a token: %d, want 200", apiV1, rec.Code)
	}
	if rec := e.postJSON(apiV1+"/logout", "{}", bearer(s.Token)...); rec.Code != http.StatusNoContent {
		t.Errorf("POST %s/logout: %d, want 204", apiV1, rec.Code)
	}
	assertError(t, e.get(apiV1+"/me", bearer(s.Token)...), http.StatusUnauthorized, "session_expired")
}
