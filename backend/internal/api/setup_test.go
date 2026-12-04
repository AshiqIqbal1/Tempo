package api

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const testSetupCode = "ABCDE-FGHJK-MNPQR-STVWX"

// setupEnv is a server that has never been set up and has a setup code.
func setupEnv(t *testing.T) *testEnv {
	t.Helper()
	return newBareEnv(t, withSetupCode(testSetupCode))
}

func setupBody(code, username, password string) string {
	b, _ := json.Marshal(map[string]string{"code": code, "username": username, "password": password})
	return string(b)
}

// rawQuery runs a read-only query on the environment's database file, the way
// an operator with the sqlite3 tool would.
func rawQuery(t *testing.T, e *testEnv, query string, dest ...any) {
	t.Helper()
	conn, err := sql.Open("sqlite", "file:"+e.dbPath+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := conn.QueryRow(query).Scan(dest...); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
}

func countRows(t *testing.T, e *testEnv, query string) int {
	t.Helper()
	var n int
	rawQuery(t, e, query, &n)
	return n
}

// Criterion: given a fresh database and no admin, POST /setup with the setup
// code creates the admin.
func TestSetupWithTheCodeCreatesTheAdmin(t *testing.T) {
	e := setupEnv(t)
	// The code is typed from a log line, so case and dashes do not matter.
	rec := e.postJSON("/setup", setupBody("abcde-fghjk-mnpqr-stvwx", "owner", "correct horse battery"), anonymous...)
	s := decodeSession(t, rec, http.StatusCreated)
	if s.User.Username != "owner" || s.User.Role != models.RoleAdmin {
		t.Errorf("user = %+v, want admin owner", s.User)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store on a reply that carries a token", cc)
	}

	me := e.get("/me", bearer(s.Token)...)
	if me.Code != http.StatusOK || !strings.Contains(me.Body.String(), `"owner"`) {
		t.Errorf("GET /me with the setup token: %d %s", me.Code, me.Body.String())
	}
	login := e.login("owner", "correct horse battery")
	if login.User.ID != s.User.ID {
		t.Errorf("login after setup returned user %d, want %d", login.User.ID, s.User.ID)
	}
}

// Criterion: without the code it returns 403.
func TestSetupWithoutTheCodeIs403(t *testing.T) {
	e := setupEnv(t)
	for name, body := range map[string]string{
		"no code field": `{"username":"owner","password":"correct horse battery"}`,
		"empty code":    setupBody("", "owner", "correct horse battery"),
		"wrong code":    setupBody("ZZZZZ-ZZZZZ-ZZZZZ-ZZZZZ", "owner", "correct horse battery"),
		"close code":    setupBody("ABCDE-FGHJK-MNPQR-STVWY", "owner", "correct horse battery"),
	} {
		rec := e.postJSON("/setup", body, anonymous...)
		assertError(t, rec, http.StatusForbidden, "forbidden")
		if has, _ := e.store.HasAdmin(); has {
			t.Fatalf("%s: an admin was created", name)
		}
	}
}

// An unset code must never match an empty guess.
func TestSetupWithNoConfiguredCodeIs403(t *testing.T) {
	e := newBareEnv(t) // no setup code at all
	for _, code := range []string{"", testSetupCode} {
		rec := e.postJSON("/setup", setupBody(code, "owner", "correct horse battery"), anonymous...)
		assertError(t, rec, http.StatusForbidden, "forbidden")
	}
	if has, _ := e.store.HasAdmin(); has {
		t.Fatal("an admin was created without a setup code")
	}
}

// Criterion: once used, the code is invalid.
func TestSetupCodeWorksOnce(t *testing.T) {
	e := setupEnv(t)
	decodeSession(t, e.postJSON("/setup", setupBody(testSetupCode, "owner", "correct horse battery"), anonymous...), http.StatusCreated)

	rec := e.postJSON("/setup", setupBody(testSetupCode, "intruder", "another long password"), anonymous...)
	assertError(t, rec, http.StatusForbidden, "forbidden")
	if n := countRows(t, e, "SELECT COUNT(*) FROM users"); n != 1 {
		t.Errorf("%d users exist after reusing the code, want 1", n)
	}
}

func TestSetupNeverWorksWhenAnAdminExists(t *testing.T) {
	e := newEnv(t, withSetupCode(testSetupCode)) // an admin exists, and a stale code is configured
	rec := e.postJSON("/setup", setupBody(testSetupCode, "intruder", "another long password"), anonymous...)
	assertError(t, rec, http.StatusForbidden, "forbidden")
	if n := countRows(t, e, "SELECT COUNT(*) FROM users"); n != 1 {
		t.Errorf("%d users, want 1", n)
	}
}

func TestSetupRejectsBadCredentialsWithoutBurningTheCode(t *testing.T) {
	e := setupEnv(t)
	for name, body := range map[string]string{
		"short username": setupBody(testSetupCode, "x", "correct horse battery"),
		"bad characters": setupBody(testSetupCode, "bad name!", "correct horse battery"),
		"short password": setupBody(testSetupCode, "owner", "p4ss!"),
		"not json":       `{"code":`,
		"wrong types":    `{"code":1,"username":2,"password":3}`,
	} {
		rec := e.postJSON("/setup", body, anonymous...)
		assertError(t, rec, http.StatusBadRequest, "bad_request")
		if strings.Contains(rec.Body.String(), "p4ss!") {
			t.Errorf("%s: the error repeats the password", name)
		}
	}
	// The code still works.
	decodeSession(t, e.postJSON("/setup", setupBody(testSetupCode, "owner", "correct horse battery"), anonymous...), http.StatusCreated)
}

func TestConcurrentSetupCreatesOneAdmin(t *testing.T) {
	e := setupEnv(t)
	var wg sync.WaitGroup
	var mu sync.Mutex
	codes := map[int]int{}
	for i := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			rec := e.postJSON("/setup", setupBody(testSetupCode, fmt.Sprintf("owner%d", i), "correct horse battery"), anonymous...)
			mu.Lock()
			codes[rec.Code]++
			mu.Unlock()
		}()
	}
	wg.Wait()
	if codes[http.StatusCreated] != 1 || codes[http.StatusForbidden] != 7 {
		t.Errorf("status counts = %v, want one 201 and seven 403", codes)
	}
	if n := countRows(t, e, "SELECT COUNT(*) FROM users"); n != 1 {
		t.Errorf("%d users, want 1", n)
	}
}

func TestSetupGuessesCountTowardsTheAddressLimit(t *testing.T) {
	e := setupEnv(t)
	for i := range 30 {
		rec := e.postJSON("/setup", setupBody(fmt.Sprintf("AAAAA-AAAAA-AAAAA-%05d", i), "owner", "correct horse battery"), anonymous...)
		assertError(t, rec, http.StatusForbidden, "forbidden")
	}
	// The address is now blocked, even for the right code.
	rec := e.postJSON("/setup", setupBody(testSetupCode, "owner", "correct horse battery"), anonymous...)
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
	if rec.Header().Get("Retry-After") == "" {
		t.Errorf("429 without Retry-After")
	}
	// Another address is unaffected.
	req := httptest.NewRequest(http.MethodPost, "/setup", strings.NewReader(setupBody(testSetupCode, "owner", "correct horse battery")))
	req.Header.Set("Content-Type", "application/json")
	req.RemoteAddr = "198.51.100.7:4321"
	decodeSession(t, e.serve(req), http.StatusCreated)
}

// Criterion: given an existing single-user database with playlists, when the
// first admin is created, every pre-existing non-system playlist is owned by
// that admin with all its tracks in the original order.
func TestSetupGivesExistingPlaylistsToTheAdmin(t *testing.T) {
	e := setupEnv(t)
	for _, q := range []string{
		`INSERT INTO tracks (id, title, artist, album, path) VALUES
			(1,'one','x','y','/m/1'),(2,'two','x','y','/m/2'),(3,'three','x','y','/m/3')`,
		`INSERT INTO playlists (id, name, owner_id, kind) VALUES
			(1,'2021-2026',NULL,'system'),(2,'Favourites',NULL,'user'),(3,'Road trip',NULL,'user')`,
		`INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES
			(1,1,0),(2,3,0),(2,1,1),(2,2,2),(3,2,4),(3,3,9)`,
	} {
		execRaw(t, e, q)
	}

	s := decodeSession(t, e.postJSON("/setup", setupBody(testSetupCode, "owner", "correct horse battery"), anonymous...), http.StatusCreated)

	for _, id := range []int{2, 3} {
		var owner int64
		rawQuery(t, e, fmt.Sprintf("SELECT owner_id FROM playlists WHERE id = %d", id), &owner)
		if owner != s.User.ID {
			t.Errorf("playlist %d owner = %d, want the admin %d", id, owner, s.User.ID)
		}
	}
	if n := countRows(t, e, "SELECT COUNT(*) FROM playlists WHERE id = 1 AND owner_id IS NULL AND kind = 'system'"); n != 1 {
		t.Errorf("the system playlist was given to the admin")
	}
	fav := decodeTracks(t, e.get("/playlists/2/tracks?limit=10", bearer(s.Token)...))
	if len(fav) != 3 || fav[0]["id"] != float64(3) || fav[1]["id"] != float64(1) || fav[2]["id"] != float64(2) {
		t.Errorf("Favourites tracks = %v, want ids 3, 1, 2 in the original order", fav)
	}
}

func execRaw(t *testing.T, e *testEnv, query string) {
	t.Helper()
	conn, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.Exec(query); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
}
