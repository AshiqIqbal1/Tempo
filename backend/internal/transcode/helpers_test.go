package transcode

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

const testTimeout = 20 * time.Second

// newTestManager builds a Manager that uses the fake ffmpeg (the test binary).
func newTestManager(t *testing.T, mod func(*Config)) *Manager {
	t.Helper()
	cfg := Config{
		CacheDir:      filepath.Join(t.TempDir(), "cache"),
		MaxCacheBytes: 1 << 30,
		MaxConcurrent: 4,
		QueueTimeout:  5 * time.Second,
		Linger:        0,
		MinFreeBytes:  0,
		FFmpegPath:    os.Args[0],
		FFprobePath:   os.Args[0],
	}
	if mod != nil {
		mod(&cfg)
	}
	m, err := New(cfg)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	t.Cleanup(func() { _ = m.Close() })
	return m
}

// library maps track ids to source paths for the test server.
type library struct {
	mu     sync.Mutex
	tracks map[int64]string
}

func (l *library) add(id int64, path string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.tracks == nil {
		l.tracks = map[int64]string{}
	}
	l.tracks[id] = path
}

func (l *library) get(id int64) (string, bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	p, ok := l.tracks[id]
	return p, ok
}

// newTestServer mirrors the hook in the API stream handler.
func newTestServer(t *testing.T, m *Manager, lib *library) *httptest.Server {
	t.Helper()
	mux := http.NewServeMux()
	mux.HandleFunc("GET /tracks/{id}/stream", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			http.Error(w, "invalid id", http.StatusBadRequest)
			return
		}
		preset, err := ParseQuality(r.URL.Query().Get("quality"))
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		path, ok := lib.get(id)
		if !ok {
			http.Error(w, "track not found", http.StatusNotFound)
			return
		}
		served, err := m.Serve(w, r, id, path, preset)
		if errors.Is(err, ErrBusy) {
			http.Error(w, err.Error(), http.StatusServiceUnavailable)
			return
		}
		if served {
			return
		}
		http.ServeFile(w, r, path)
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv
}

// writeSource creates a fake source file with its control sidecar and
// returns the path and the original bytes.
func writeSource(t *testing.T, dir, name string, spec fakeSpec) (string, []byte) {
	t.Helper()
	path := filepath.Join(dir, name)
	original := bytes.Repeat([]byte("ORIGINAL AUDIO "+name+" "), 2000)
	if err := os.WriteFile(path, original, 0o644); err != nil {
		t.Fatal(err)
	}
	writeSpec(t, path, spec)
	return path, original
}

func writeSpec(t *testing.T, path string, spec fakeSpec) {
	t.Helper()
	raw, err := json.Marshal(spec)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path+".fake", raw, 0o644); err != nil {
		t.Fatal(err)
	}
}

func streamURL(srv *httptest.Server, id int64, quality string) string {
	u := srv.URL + "/tracks/" + strconv.FormatInt(id, 10) + "/stream"
	if quality != "" {
		u += "?quality=" + quality
	}
	return u
}

// fetch performs a GET and reads the whole body.
func fetch(t *testing.T, url string, header map[string]string) (*http.Response, []byte, error) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	for k, v := range header {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	return resp, body, err
}

func mustFetch(t *testing.T, url string, header map[string]string) (*http.Response, []byte) {
	t.Helper()
	resp, body, err := fetch(t, url, header)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	return resp, body
}

// openStream starts a GET and returns the response with an unread body.
func openStream(t *testing.T, ctx context.Context, url string) *http.Response {
	t.Helper()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	return resp
}

func readN(t *testing.T, r io.Reader, n int) []byte {
	t.Helper()
	buf := make([]byte, n)
	if _, err := io.ReadFull(r, buf); err != nil {
		t.Fatalf("reading first %d bytes: %v", n, err)
	}
	return buf
}

func release(t *testing.T, gate string) {
	t.Helper()
	if err := os.WriteFile(gate, nil, 0o644); err != nil {
		t.Fatal(err)
	}
}

// runCount reports how many times the fake ffmpeg ran for a source.
func runCount(path string) int {
	raw, err := os.ReadFile(path + ".runs")
	if err != nil {
		return 0
	}
	return len(strings.Fields(string(raw)))
}

func runPIDs(path string) []int {
	raw, err := os.ReadFile(path + ".runs")
	if err != nil {
		return nil
	}
	var pids []int
	for _, f := range strings.Fields(string(raw)) {
		if pid, err := strconv.Atoi(f); err == nil {
			pids = append(pids, pid)
		}
	}
	return pids
}

func processAlive(pid int) bool {
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}

// eventually polls cond until it holds or the test times out.
func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(testTimeout)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// cacheFiles lists completed cache entries and temporary files.
func cacheFiles(t *testing.T, dir string) (entries, temps []string) {
	t.Helper()
	des, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, de := range des {
		switch {
		case strings.HasSuffix(de.Name(), tmpSuffix):
			temps = append(temps, de.Name())
		case strings.HasSuffix(de.Name(), cacheExt):
			entries = append(entries, de.Name())
		}
	}
	return entries, temps
}

func waitNoJobs(t *testing.T, m *Manager) {
	t.Helper()
	eventually(t, "in-flight transcodes to finish", func() bool { return m.Stats().Jobs == 0 })
}

// dirBytes sums the sizes of the files directly inside dir.
func dirBytes(t *testing.T, dir string) uint64 {
	t.Helper()
	des, err := os.ReadDir(dir)
	if err != nil {
		t.Error(err)
		return 0
	}
	var total uint64
	for _, de := range des {
		if info, err := de.Info(); err == nil && info.Mode().IsRegular() {
			total += uint64(info.Size())
		}
	}
	return total
}
