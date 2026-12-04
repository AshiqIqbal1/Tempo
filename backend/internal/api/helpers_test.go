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
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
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

type testEnv struct {
	t        *testing.T
	dbPath   string
	musicDir string
	store    *db.DB
	logs     *logBuffer
	logger   *slog.Logger
	opts     Options
	handler  *Router
}

type envOption func(*Options)

func withStore(wrap func(*db.DB) Store) envOption {
	return func(o *Options) { o.Store = wrap(o.Store.(*db.DB)) }
}

func withScan(fn ScanFunc) envOption { return func(o *Options) { o.Scan = fn } }

func withContext(ctx context.Context) envOption { return func(o *Options) { o.Context = ctx } }

// newEnv builds a router over a fresh SQLite database and an empty music folder.
func newEnv(t *testing.T, opts ...envOption) *testEnv {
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
	o := Options{
		Store:    store,
		MusicDir: musicDir,
		Version:  testVersion,
		Logger:   logger,
		Scan:     func(context.Context) error { return nil },
		Context:  context.Background(),
	}
	for _, fn := range opts {
		fn(&o)
	}
	return &testEnv{t: t, dbPath: dbPath, musicDir: musicDir, store: store, logs: logs, logger: logger, opts: o, handler: NewRouter(o)}
}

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
	id, err := e.store.CreatePlaylist(name)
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
func (failingStore) GetArt(int64) ([]byte, error)               { return nil, errBoom }
func (failingStore) GetTrack(int64) (*models.Track, error)      { return nil, errBoom }
func (failingStore) GetPlaylistTracks(int64, int, int) ([]models.Track, error) {
	return nil, errBoom
}

// panicStore panics when artists are listed.
type panicStore struct{ Store }

func (panicStore) GetArtists() ([]models.ArtistGroup, error) { panic("boom: simulated bug") }

// explodingStore panics on every call; used to prove a route never touches the store.
type explodingStore struct{ Store }
