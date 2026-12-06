package api

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
)

const testVersion = "1.2.3-test"

// logBuffer is a goroutine-safe sink for a JSON slog handler.
type logBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *logBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *logBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// entries parses every JSON log record written so far.
func (b *logBuffer) entries(t *testing.T) []map[string]any {
	t.Helper()
	var out []map[string]any
	sc := bufio.NewScanner(strings.NewReader(b.String()))
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		line := sc.Bytes()
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal(line, &m); err != nil {
			t.Fatalf("log line is not JSON: %q: %v", line, err)
		}
		out = append(out, m)
	}
	return out
}

// requestLogs returns the access log records.
func (b *logBuffer) requestLogs(t *testing.T) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, e := range b.entries(t) {
		if e["msg"] == "request" {
			out = append(out, e)
		}
	}
	return out
}

// waitForRequestLog polls until n access log records exist.
func (b *logBuffer) waitForRequestLog(t *testing.T, n int) []map[string]any {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		logs := b.requestLogs(t)
		if len(logs) >= n {
			return logs
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %d request log lines; have:\n%s", n, b.String())
		}
		time.Sleep(10 * time.Millisecond)
	}
}

const (
	adminName     = "admin"
	adminPassword = "admin-password-1"
)

// testHashParams keeps password hashing fast in tests.
var testHashParams = auth.Params{MemoryKiB: 64, Iterations: 1, Parallelism: 1}

// testClock is a clock tests can move. Sessions, invites and rate limits all
// read the time through it.
type testClock struct {
	mu sync.Mutex
	t  time.Time
}

func newTestClock() *testClock {
	return &testClock{t: time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)}
}

func (c *testClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *testClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

// spyHasher counts password verifications, to show that a login for an
// unknown user costs as much work as one for a known user.
type spyHasher struct {
	*auth.Hasher
	verifies, dummies atomic.Int32
	gate              atomic.Pointer[verifyGate]
}

// verifyGate holds one password check after it has run: reached closes when the
// check is done and the request is waiting, release lets it go on. It lets a
// test finish another request while a sign-in sits between its password check
// and the session it is about to write.
type verifyGate struct {
	reached, release chan struct{}
	once             sync.Once
}

// let releases the held check. It is safe to call twice.
func (g *verifyGate) let() { g.once.Do(func() { close(g.release) }) }

// hold arms the gate for the next password check only.
func (s *spyHasher) hold(t *testing.T) *verifyGate {
	t.Helper()
	g := &verifyGate{reached: make(chan struct{}), release: make(chan struct{})}
	t.Cleanup(g.let)
	s.gate.Store(g)
	return g
}

func (s *spyHasher) Verify(ctx context.Context, encoded, password string) (bool, bool, error) {
	s.verifies.Add(1)
	ok, stale, err := s.Hasher.Verify(ctx, encoded, password)
	if g := s.gate.Swap(nil); g != nil {
		close(g.reached)
		<-g.release
	}
	return ok, stale, err
}

func (s *spyHasher) VerifyDummy(ctx context.Context, password string) error {
	s.dummies.Add(1)
	return s.Hasher.VerifyDummy(ctx, password)
}

type testEnv struct {
	t        *testing.T
	musicDir string
	dbPath   string
	store    *db.DB
	logs     *logBuffer
	logger   *slog.Logger
	opts     Options
	scans    *scanner.Manager
	handler  *Router
	clock    *testClock
	hasher   *spyHasher

	// admin and adminToken are the account and session every request carries
	// unless it names its own Authorization header. They are zero in a bare
	// environment, which starts with no accounts at all.
	admin      models.User
	adminToken string
}

// envConfig is what envOptions change: the router options, and the function
// the scan manager runs.
type envConfig struct {
	Options
	scan scanner.RunFunc
}

type envOption func(*envConfig)

func withStore(wrap func(*db.DB) Store) envOption {
	return func(c *envConfig) { c.Store = wrap(c.Store.(*db.DB)) }
}

// withScan sets the function the scan manager runs.
func withScan(fn func(context.Context) error) envOption {
	return withScanRun(func(ctx context.Context, _ *scanner.Progress) (scanner.Summary, error) {
		return scanner.Summary{}, fn(ctx)
	})
}

func withScanRun(fn scanner.RunFunc) envOption { return func(c *envConfig) { c.scan = fn } }

func withContext(ctx context.Context) envOption { return func(c *envConfig) { c.Context = ctx } }

func withSetupCode(code string) envOption { return func(c *envConfig) { c.SetupCode = code } }

// withoutMFAKeys builds the router as if the server had no key provider at all.
func withoutMFAKeys() envOption { return func(c *envConfig) { c.MFAKeys = nil } }

// newEnv builds a router over a fresh SQLite database and an empty music
// folder, with an admin account and a session for it.
func newEnv(t *testing.T, opts ...envOption) *testEnv { return buildEnv(t, true, opts...) }

// newBareEnv is newEnv without any account, as a server is before setup.
func newBareEnv(t *testing.T, opts ...envOption) *testEnv { return buildEnv(t, false, opts...) }

func buildEnv(t *testing.T, withAdmin bool, opts ...envOption) *testEnv {
	t.Helper()
	dir := t.TempDir()
	musicDir := filepath.Join(dir, "music")
	if err := os.Mkdir(musicDir, 0o755); err != nil {
		t.Fatal(err)
	}
	dbPath := filepath.Join(dir, "tempo.db")
	store, err := db.New(dbPath)
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	logs := &logBuffer{}
	logger := slog.New(slog.NewJSONHandler(logs, &slog.HandlerOptions{Level: slog.LevelDebug}))
	clock := newTestClock()
	hasher := &spyHasher{Hasher: auth.NewHasher(testHashParams, 4)}
	// The key file is made in the test's data folder the first time someone enrols.
	keys, err := mfa.NewKeys(mfa.KeysOptions{Dir: dir, Logger: logger})
	if err != nil {
		t.Fatalf("mfa keys: %v", err)
	}
	cfg := &envConfig{
		Options: Options{
			Store:    store,
			MusicDir: musicDir,
			Version:  testVersion,
			Logger:   logger,
			Context:  context.Background(),
			Hasher:   hasher,
			Now:      clock.Now,
			MFAKeys:  keys,
		},
		scan: func(context.Context, *scanner.Progress) (scanner.Summary, error) { return scanner.Summary{}, nil },
	}
	for _, fn := range opts {
		fn(cfg)
	}
	scans := scanner.NewManager(cfg.Context, cfg.scan, logger)
	cfg.Scans = scans
	e := &testEnv{t: t, musicDir: musicDir, dbPath: dbPath, store: store, logs: logs, logger: logger, opts: cfg.Options,
		clock: clock, hasher: hasher, scans: scans}
	if withAdmin {
		e.admin, e.adminToken = e.newAccount(adminName, adminPassword, models.RoleAdmin)
	}
	e.handler = NewRouter(cfg.Options)
	return e
}

// newAccount creates an account and a session for it directly in the
// database, and returns the user and the session's token.
func (e *testEnv) newAccount(username, password, role string) (models.User, string) {
	e.t.Helper()
	hash, err := e.hasher.Hasher.Hash(context.Background(), password)
	if err != nil {
		e.t.Fatal(err)
	}
	var u models.User
	if role == models.RoleAdmin && e.admin.ID == 0 {
		u, err = e.store.CreateFirstAdmin(username, hash, e.clock.Now())
	} else {
		u, err = e.store.CreateUser(username, hash, role, e.clock.Now())
	}
	if err != nil {
		e.t.Fatalf("create account %q: %v", username, err)
	}
	token, tokenHash, err := auth.NewToken()
	if err != nil {
		e.t.Fatal(err)
	}
	err = e.store.CreateSession(db.NewSession{
		TokenHash: tokenHash, UserID: u.ID, DeviceName: "test",
		CreatedAt: e.clock.Now(), ExpiresAt: e.clock.Now().Add(30 * 24 * time.Hour),
	})
	if err != nil {
		e.t.Fatal(err)
	}
	return u, token
}

// authed returns the router behind a wrapper that adds the admin's token to
// requests that carry no Authorization header, for tests that talk to the API
// over a real listener with a plain http.Client.
func (e *testEnv) authed() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if _, ok := r.Header["Authorization"]; !ok && e.adminToken != "" {
			r.Header.Set("Authorization", "Bearer "+e.adminToken)
		}
		e.handler.ServeHTTP(w, r)
	})
}

func bearer(token string) []string { return []string{"Authorization", "Bearer " + token} }

// anonymous is a header pair that stops do from adding the admin's token.
var anonymous = []string{"Authorization", ""}

// addFile writes an audio file under the music folder and returns its absolute path.
func (e *testEnv) addFile(rel string, content []byte) string {
	e.t.Helper()
	p := filepath.Join(e.musicDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		e.t.Fatal(err)
	}
	if err := os.WriteFile(p, content, 0o644); err != nil {
		e.t.Fatal(err)
	}
	return p
}

// addTrack inserts a track row and returns its id.
func (e *testEnv) addTrack(tr models.Track) int64 {
	e.t.Helper()
	if tr.Path == "" {
		tr.Path = filepath.Join(e.musicDir, tr.Artist, tr.Album, tr.Title+".mp3")
	}
	if tr.Artist == "" {
		tr.Artist = "Artist"
	}
	if tr.Album == "" {
		tr.Album = "Album"
	}
	id, _, err := e.store.InsertTrack(db.NewTrack{Track: tr})
	if err != nil || id == 0 {
		e.t.Fatalf("insert track %+v: id=%d err=%v", tr, id, err)
	}
	return id
}

func (e *testEnv) addPlaylist(name string, trackIDs ...int64) int64 {
	e.t.Helper()
	id, err := e.store.CreatePlaylist(e.admin.ID, name)
	if err != nil || id == 0 {
		e.t.Fatalf("create playlist %q: id=%d err=%v", name, id, err)
	}
	for _, tid := range trackIDs {
		if err := e.store.AddTrackToPlaylist(id, tid); err != nil {
			e.t.Fatal(err)
		}
	}
	return id
}

// do runs one request through the router.
func (e *testEnv) do(method, target string, body io.Reader, headers ...string) *httptest.ResponseRecorder {
	e.t.Helper()
	req := httptest.NewRequest(method, target, body)
	if e.adminToken != "" {
		req.Header.Set("Authorization", "Bearer "+e.adminToken)
	}
	for i := 0; i+1 < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	rec := httptest.NewRecorder()
	e.handler.ServeHTTP(rec, req)
	return rec
}

func (e *testEnv) get(target string, headers ...string) *httptest.ResponseRecorder {
	e.t.Helper()
	return e.do(http.MethodGet, target, nil, headers...)
}

// serve runs a prepared request through the router as is.
func (e *testEnv) serve(req *http.Request) *httptest.ResponseRecorder {
	e.t.Helper()
	rec := httptest.NewRecorder()
	e.handler.ServeHTTP(rec, req)
	return rec
}

func (e *testEnv) postJSON(target, body string, headers ...string) *httptest.ResponseRecorder {
	e.t.Helper()
	return e.do(http.MethodPost, target, strings.NewReader(body), append([]string{"Content-Type", "application/json"}, headers...)...)
}

func (e *testEnv) sendJSON(method, target, body string, headers ...string) *httptest.ResponseRecorder {
	e.t.Helper()
	return e.do(method, target, strings.NewReader(body), append([]string{"Content-Type", "application/json"}, headers...)...)
}

// sessionReply is the reply of login, setup and register.
type sessionReply struct {
	Token     string      `json:"token"`
	ExpiresAt time.Time   `json:"expires_at"`
	User      models.User `json:"user"`
}

func decodeSession(t *testing.T, rec *httptest.ResponseRecorder, wantStatus int) sessionReply {
	t.Helper()
	if rec.Code != wantStatus {
		t.Fatalf("status = %d, want %d; body %s", rec.Code, wantStatus, rec.Body.String())
	}
	var s sessionReply
	if err := json.Unmarshal(rec.Body.Bytes(), &s); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	if s.Token == "" {
		t.Fatalf("no token in %s", rec.Body.String())
	}
	return s
}

// login signs in through the API as an anonymous client.
func (e *testEnv) login(username, password string) sessionReply {
	e.t.Helper()
	body, _ := json.Marshal(map[string]string{"username": username, "password": password})
	return decodeSession(e.t, e.postJSON("/login", string(body), anonymous...), http.StatusOK)
}

func decodeTracks(t *testing.T, rec *httptest.ResponseRecorder) []map[string]any {
	t.Helper()
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200; body %s", rec.Code, rec.Body.String())
	}
	var out []map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return out
}

type envelope struct {
	Error struct {
		Code    string `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

// assertError checks the status and that the body is the JSON error envelope.
func assertError(t *testing.T, rec *httptest.ResponseRecorder, status int, code string) envelope {
	t.Helper()
	if rec.Code != status {
		t.Fatalf("status = %d, want %d; body %q", rec.Code, status, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		t.Errorf("Content-Type = %q, want application/json", ct)
	}
	var env envelope
	if err := json.Unmarshal(rec.Body.Bytes(), &env); err != nil {
		t.Fatalf("error body is not JSON: %q: %v", rec.Body.String(), err)
	}
	if env.Error.Code != code {
		t.Errorf("error.code = %q, want %q (body %s)", env.Error.Code, code, rec.Body.String())
	}
	if len(env.Error.Message) < 8 || !strings.Contains(env.Error.Message, " ") {
		t.Errorf("error.message %q is not a human-readable sentence", env.Error.Message)
	}
	return env
}

var errBoom = errors.New("disk I/O error: simulated failure")

// failingStore fails the write operations a DELETE or POST relies on.
type failingStore struct{ Store }

func (failingStore) GetTracks(int, int) ([]models.Track, error) { return nil, errBoom }
func (failingStore) DeletePlaylist(int64) error                 { return errBoom }
func (failingStore) RemoveTrackFromPlaylist(int64, int64) error { return errBoom }
func (failingStore) AddTrackToPlaylist(int64, int64) error      { return errBoom }
func (failingStore) GetTrackArtwork(int64, models.ArtSize) (models.Artwork, error) {
	return models.Artwork{}, errBoom
}
func (failingStore) GetTrack(int64) (*models.Track, error) { return nil, errBoom }
func (failingStore) RecordPlay(db.NewPlay) (int64, error)  { return 0, errBoom }
func (failingStore) GetPlaylistTracks(int64, int, int) ([]models.Track, error) {
	return nil, errBoom
}

// panicStore panics when artists are listed.
type panicStore struct{ Store }

func (panicStore) GetArtists() ([]models.ArtistGroup, error) { panic("boom: simulated bug") }

// explodingStore panics on every call; used to prove a route never touches the store.
type explodingStore struct{ Store }

// authOnlyStore answers the session lookup from the real database, which the
// auth middleware needs, and panics on every other call.
type authOnlyStore struct {
	explodingStore
	real *db.DB
}

func (s authOnlyStore) GetSession(h []byte, now time.Time) (models.User, db.SessionInfo, error) {
	return s.real.GetSession(h, now)
}

func (s authOnlyStore) TouchSession(h []byte, lastUsed, expires time.Time) error {
	return s.real.TouchSession(h, lastUsed, expires)
}
