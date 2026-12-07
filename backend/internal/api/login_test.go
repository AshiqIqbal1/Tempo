package api

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const aliceName, alicePassword = "alice", "alice-password-1"

func loginBody(username, password string) string {
	b, _ := json.Marshal(map[string]string{"username": username, "password": password})
	return string(b)
}

// loginFrom posts credentials as an anonymous client at the given address.
func (e *testEnv) loginFrom(addr, username, password string) *httptest.ResponseRecorder {
	e.t.Helper()
	req := httptest.NewRequest(http.MethodPost, "/login", strings.NewReader(loginBody(username, password)))
	req.Header.Set("Content-Type", "application/json")
	req.RemoteAddr = addr + ":40000"
	return e.serve(req)
}

func (e *testEnv) tryLogin(username, password string) *httptest.ResponseRecorder {
	e.t.Helper()
	return e.postJSON("/login", loginBody(username, password), anonymous...)
}

// Criterion: given valid credentials, POST /login returns a session token.
func TestLoginReturnsASessionToken(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)

	rec := e.postJSON("/login", `{"username":"alice","password":"alice-password-1","device_name":"Pixel 8"}`, anonymous...)
	s := decodeSession(t, rec, http.StatusOK)
	if len(s.Token) != 43 {
		t.Errorf("token %q has %d characters, want 43 (256 bits, base64url)", s.Token, len(s.Token))
	}
	if s.User.ID != alice.ID || s.User.Username != aliceName || s.User.Role != models.RoleUser {
		t.Errorf("user = %+v", s.User)
	}
	if want := e.clock.Now().Add(30 * 24 * time.Hour); !s.ExpiresAt.Equal(want) {
		t.Errorf("expires_at = %v, want %v (30 days)", s.ExpiresAt, want)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", cc)
	}
	var device string
	rawQuery(t, e, "SELECT device_name FROM sessions WHERE user_id = "+strconv.FormatInt(alice.ID, 10)+" AND device_name = 'Pixel 8'", &device)

	if rec := e.get("/me", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("GET /me with the new token: %d %s", rec.Code, rec.Body.String())
	}
	// Each login is its own session.
	if other := e.login(aliceName, alicePassword); other.Token == s.Token {
		t.Errorf("two logins returned the same token")
	}
}

func TestLoginUsernameIsCaseInsensitive(t *testing.T) {
	e := newEnv(t)
	e.newAccount("Alice", alicePassword, models.RoleUser)
	if s := e.login("aLiCe", alicePassword); s.User.Username != "Alice" {
		t.Errorf("username = %q, want the stored spelling Alice", s.User.Username)
	}
}

// Criterion: the database stores only the SHA-256 of the token and an
// argon2id password hash.
func TestCredentialsAreStoredHashed(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	s := e.login(aliceName, alicePassword)

	want := sha256.Sum256([]byte(s.Token))
	var stored []byte
	rawQuery(t, e, fmt.Sprintf("SELECT token_hash FROM sessions WHERE hex(token_hash) = '%X'", want), &stored)
	if !bytes.Equal(stored, want[:]) {
		t.Errorf("stored token hash %x is not the SHA-256 of the token", stored)
	}
	var hash string
	rawQuery(t, e, "SELECT password_hash FROM users WHERE username = 'alice'", &hash)
	if !strings.HasPrefix(hash, "$argon2id$v=19$") {
		t.Errorf("stored password hash %q is not argon2id", hash)
	}

	// Neither secret is anywhere in the database files.
	for _, f := range []string{e.dbPath, e.dbPath + "-wal"} {
		data, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		for _, secret := range []string{s.Token, alicePassword, adminPassword} {
			if bytes.Contains(data, []byte(secret)) {
				t.Errorf("%s contains a plaintext secret %q", f, secret[:6]+"...")
			}
		}
	}
}

// Criterion: a wrong password is 401 with the same message as an unknown user.
func TestWrongPasswordAndUnknownUserAreIndistinguishable(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)

	wrong := e.tryLogin(aliceName, "not the password")
	unknown := e.tryLogin("nobody", "not the password")
	for name, rec := range map[string]*httptest.ResponseRecorder{"wrong password": wrong, "unknown user": unknown} {
		env := assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
		if env.Error.Message != "invalid username or password" {
			t.Errorf("%s: message = %q, want %q", name, env.Error.Message, "invalid username or password")
		}
	}
	if w, u := wrong.Body.String(), unknown.Body.String(); w != u {
		t.Errorf("response bodies differ:\n wrong password: %s\n unknown user:   %s", w, u)
	}
}

func TestLoginForAnUnknownUserStillCostsAPasswordHash(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	e.hasher.verifies.Store(0)

	e.tryLogin(aliceName, "wrong")
	if v, d := e.hasher.verifies.Load(), e.hasher.dummies.Load(); v != 1 || d != 0 {
		t.Errorf("known user: %d verifies, %d dummy verifies, want 1 and 0", v, d)
	}
	e.tryLogin("nobody", "wrong")
	if v, d := e.hasher.verifies.Load(), e.hasher.dummies.Load(); v != 1 || d != 1 {
		t.Errorf("after an unknown user: %d verifies, %d dummy verifies, want 1 and 1 (the same work either way)", v, d)
	}
}

func TestLoginIsRejectedForDisabledUsersLikeAWrongPassword(t *testing.T) {
	e := newEnv(t)
	alice, _ := e.newAccount(aliceName, alicePassword, models.RoleUser)
	if err := e.store.SetUserDisabled(alice.ID, true, e.clock.Now()); err != nil {
		t.Fatal(err)
	}
	rec := e.tryLogin(aliceName, alicePassword)
	env := assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	if env.Error.Message != "invalid username or password" {
		t.Errorf("message = %q", env.Error.Message)
	}
}

func TestLoginValidatesTheRequest(t *testing.T) {
	e := newEnv(t)
	for _, body := range []string{
		`{}`,
		`{"username":"alice"}`,
		`{"password":"alice-password-1"}`,
		`username=alice`,
		`{"username":"alice","password":"x","device_name":"` + strings.Repeat("d", 101) + `"}`,
	} {
		assertError(t, e.postJSON("/login", body, anonymous...), http.StatusBadRequest, "bad_request")
	}
}

func TestLoginUpgradesAnOutdatedPasswordHash(t *testing.T) {
	e := newEnv(t)
	ctx := context.Background()
	weak, err := auth.NewHasher(auth.Params{MemoryKiB: 32, Iterations: 1, Parallelism: 1}, 1).Hash(ctx, alicePassword)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.store.CreateUser(aliceName, weak, models.RoleUser, e.clock.Now()); err != nil {
		t.Fatal(err)
	}
	e.login(aliceName, alicePassword)

	var hash string
	rawQuery(t, e, "SELECT password_hash FROM users WHERE username = 'alice'", &hash)
	if !strings.HasPrefix(hash, "$argon2id$v=19$m=64,t=1,p=1$") {
		t.Errorf("hash after login = %q, want one with the current parameters", hash)
	}
	e.login(aliceName, alicePassword) // and it still verifies
}

// Criterion: given 10 failed logins for one username within 1 minute, further
// attempts get 429 with Retry-After until the window passes, and successful
// logins from other usernames are unaffected.
func TestTenFailedLoginsLockTheUsername(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	e.newAccount("bob", "bob-password-12", models.RoleUser)

	for range 10 {
		assertError(t, e.tryLogin(aliceName, "wrong"), http.StatusUnauthorized, "invalid_credentials")
		e.clock.Advance(2 * time.Second)
	}
	rec := e.tryLogin(aliceName, "wrong")
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
	retry, err := strconv.Atoi(rec.Header().Get("Retry-After"))
	if err != nil || retry < 1 || retry > 60 {
		t.Errorf("Retry-After = %q, want whole seconds from 1 to 60", rec.Header().Get("Retry-After"))
	}

	// The right password is refused while locked, or the lock would be no defence.
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusTooManyRequests, "rate_limited")
	// Other usernames are unaffected.
	e.login("bob", "bob-password-12")

	// The lock holds until the window passes: the first failure was 20 s ago.
	e.clock.Advance(time.Duration(retry-1) * time.Second)
	assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusTooManyRequests, "rate_limited")
	e.clock.Advance(2 * time.Second)
	e.login(aliceName, alicePassword)
}

func TestLoginLockIgnoresUsernameCase(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	for i := range 10 {
		e.tryLogin([]string{"alice", "ALICE", "Alice"}[i%3], "wrong")
	}
	assertError(t, e.tryLogin("aLiCe", alicePassword), http.StatusTooManyRequests, "rate_limited")
}

// Locking only existing usernames would tell an attacker which ones exist.
func TestUnknownUsernamesAreLockedToo(t *testing.T) {
	e := newEnv(t)
	for range 10 {
		assertError(t, e.tryLogin("ghost", "wrong"), http.StatusUnauthorized, "invalid_credentials")
	}
	assertError(t, e.tryLogin("ghost", "wrong"), http.StatusTooManyRequests, "rate_limited")
}

func TestSuccessfulLoginsAreNotCountedAsFailures(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	for range 25 {
		e.login(aliceName, alicePassword)
	}
}

// Rate limit per IP: guessing across many usernames is stopped by address.
func TestPasswordSprayingIsStoppedPerAddress(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	for i := range 30 {
		assertError(t, e.loginFrom("203.0.113.9", fmt.Sprintf("user%d", i), "wrong"), http.StatusUnauthorized, "invalid_credentials")
	}
	// Correct credentials from the sprayer's address are refused ...
	assertError(t, e.loginFrom("203.0.113.9", aliceName, alicePassword), http.StatusTooManyRequests, "rate_limited")
	// ... while the same account signs in from elsewhere.
	decodeSession(t, e.loginFrom("203.0.113.10", aliceName, alicePassword), http.StatusOK)
}

func TestFailuresAcrossAnIPv6PrefixShareALimit(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	for i := range 30 {
		addr := fmt.Sprintf("[2001:db8:5:6:%x::1]", i+1)
		assertError(t, e.loginFrom(addr, fmt.Sprintf("user%d", i), "wrong"), http.StatusUnauthorized, "invalid_credentials")
	}
	assertError(t, e.loginFrom("[2001:db8:5:6:ffff::9]", aliceName, alicePassword), http.StatusTooManyRequests, "rate_limited")
}

// A burst of parallel guesses must not slip past the counter: the attempt is
// reserved before the slow password hash runs.
func TestParallelGuessesAreCappedAtTheLimit(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	results := make(chan int, 40)
	for range 40 {
		go func() { results <- e.tryLogin(aliceName, "wrong").Code }()
	}
	var failed, limited int
	for range 40 {
		switch <-results {
		case http.StatusUnauthorized:
			failed++
		case http.StatusTooManyRequests:
			limited++
		}
	}
	if failed != 10 || limited != 30 {
		t.Errorf("40 parallel wrong guesses: %d answered 401 and %d answered 429, want 10 and 30", failed, limited)
	}
}

// rehashFirstStore stands in for a second sign-in to the same account that
// upgrades the stored hash, to a new hash of the same password, just after this
// sign-in has read and checked the old one.
type rehashFirstStore struct {
	Store
	password string
	done     bool
}

func (s *rehashFirstStore) upgrade(userID int64, oldHash string) error {
	if s.done {
		return nil
	}
	s.done = true
	hash, err := auth.NewHasher(testHashParams, 1).Hash(context.Background(), s.password)
	if err != nil {
		return err
	}
	return s.Store.UpgradePasswordHash(userID, oldHash, hash)
}

func (s *rehashFirstStore) CreatePasswordSession(n db.NewSession, passwordHash string) (bool, error) {
	if err := s.upgrade(n.UserID, passwordHash); err != nil {
		return false, err
	}
	return s.Store.CreatePasswordSession(n, passwordHash)
}

func (s *rehashFirstStore) CreateMFAChallenge(tokenHash []byte, userID int64, passwordHash string, now time.Time) (time.Time, error) {
	if err := s.upgrade(userID, passwordHash); err != nil {
		return time.Time{}, err
	}
	return s.Store.CreateMFAChallenge(tokenHash, userID, passwordHash, now)
}

// A hash upgrade by another sign-in leaves the password the same, so a sign-in
// that checked the right password against the old hash still gets in.
func TestLoginSurvivesAConcurrentHashUpgrade(t *testing.T) {
	t.Run("session", func(t *testing.T) {
		s := &rehashFirstStore{password: alicePassword}
		e := newEnv(t, withStore(func(d *db.DB) Store { s.Store = d; return s }))
		e.newAccount(aliceName, alicePassword, models.RoleUser)
		e.login(aliceName, alicePassword)
		if !s.done {
			t.Fatal("the hash was never upgraded mid sign-in")
		}
	})
	t.Run("challenge", func(t *testing.T) {
		s := &rehashFirstStore{password: mfaPW, done: true}
		e := newEnv(t, withStore(func(d *db.DB) Store { s.Store = d; return s }))
		a := e.newMFAAccount(aliceName)
		a.enroll()
		s.done = false
		a.challenge()
		if !s.done {
			t.Fatal("the hash was never upgraded mid sign-in")
		}
	})
	t.Run("password really changed", func(t *testing.T) {
		s := &rehashFirstStore{password: "another-password-1"}
		e := newEnv(t, withStore(func(d *db.DB) Store { s.Store = d; return s }))
		e.newAccount(aliceName, alicePassword, models.RoleUser)
		assertError(t, e.tryLogin(aliceName, alicePassword), http.StatusUnauthorized, "invalid_credentials")
	})
}
