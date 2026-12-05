package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// waitForScanLog polls until a log record with msg exists and returns it.
func (b *logBuffer) waitForScanLog(t *testing.T, msg string) map[string]any {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		for _, e := range b.entries(t) {
			if e["msg"] == msg {
				return e
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %q log record; have:\n%s", msg, b.String())
		}
		time.Sleep(10 * time.Millisecond)
	}
}

type scanResponse struct {
	Status string `json:"status"`
	Scan   struct {
		State      string `json:"state"`
		Trigger    string `json:"trigger"`
		StartedAt  string `json:"started_at"`
		FinishedAt string `json:"finished_at"`
		Error      string `json:"error"`
		Summary    map[string]int
	} `json:"scan"`
}

var errFolder = errors.New("cannot read the music folder: open /srv/music: permission denied")

func decodeScan(t *testing.T, rec *httptest.ResponseRecorder) scanResponse {
	t.Helper()
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200; body %s", rec.Code, rec.Body.String())
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(rec.Body.Bytes(), &raw); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	var b scanResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	var scan struct {
		Summary map[string]int `json:"summary"`
	}
	if err := json.Unmarshal(raw["scan"], &scan); err != nil {
		t.Fatalf("decode scan %q: %v", raw["scan"], err)
	}
	b.Scan.Summary = scan.Summary
	return b
}

// A POST /scan while the startup scan runs must not start a second scan of
// the same folder, and the response reports the running scan's status.
func TestPostScanDuringStartupScanReportsAlreadyScanning(t *testing.T) {
	var calls atomic.Int32
	started := make(chan struct{}, 4)
	release := make(chan struct{})
	e := newEnv(t, withScan(func(context.Context) error {
		calls.Add(1)
		started <- struct{}{}
		<-release
		return nil
	}))

	if _, began, err := e.scans.Start("startup"); err != nil || !began {
		t.Fatalf("Start: began %v, err %v", began, err)
	}
	<-started
	if rec := e.logs.waitForScanLog(t, "scan started"); rec["trigger"] != "startup" {
		t.Errorf("scan started trigger = %v, want startup", rec["trigger"])
	}

	rec := e.do(http.MethodPost, "/scan", nil)
	body := decodeScan(t, rec)
	if body.Status != "already scanning" || body.Scan.State != "running" || body.Scan.Trigger != "startup" || body.Scan.StartedAt == "" {
		t.Fatalf("POST /scan during startup scan: %s, want already scanning and the running startup scan's status", rec.Body.String())
	}
	// The server starting another scan is refused the same way.
	if _, began, err := e.scans.Start("startup"); err != nil || began {
		t.Errorf("a second Start began = %v, err = %v, want it refused", began, err)
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("scan ran %d times, want 1", n)
	}

	// Once the startup scan finishes, POST /scan starts a new one.
	close(release)
	e.logs.waitForScanLog(t, "scan finished")
	deadline := time.Now().Add(5 * time.Second)
	for {
		rec = e.do(http.MethodPost, "/scan", nil)
		if strings.Contains(rec.Body.String(), `"scan started"`) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("POST /scan after the startup scan finished: %d %s", rec.Code, rec.Body.String())
		}
		time.Sleep(10 * time.Millisecond)
	}
	if body := decodeScan(t, rec); body.Scan.State != "running" || body.Scan.Trigger != "api" {
		t.Errorf("POST /scan that started a scan returned %s, want a running api scan", rec.Body.String())
	}
	<-started
	if n := calls.Load(); n != 2 {
		t.Fatalf("scan ran %d times, want 2", n)
	}
}

func TestStartupScanNotStartedAfterShutdownBegins(t *testing.T) {
	var calls atomic.Int32
	ctx, cancel := context.WithCancel(context.Background())
	e := newEnv(t, withContext(ctx), withScan(func(context.Context) error {
		calls.Add(1)
		return nil
	}))
	cancel()

	if _, began, err := e.scans.Start("startup"); !errors.Is(err, scanner.ErrShuttingDown) || began {
		t.Fatalf("Start after the root context was canceled: began %v, err %v, want ErrShuttingDown", began, err)
	}
	time.Sleep(100 * time.Millisecond)
	if n := calls.Load(); n != 0 {
		t.Fatalf("scan ran %d times after shutdown began, want 0", n)
	}
	for _, rec := range e.logs.entries(t) {
		if rec["msg"] == "scan started" {
			t.Fatalf("scan started after shutdown began: %v", rec)
		}
	}
}

// GET /scan reports the scan's status: idle before the first scan, running with
// its trigger, then the outcome and summary of the last scan.
func TestGetScanReportsStatus(t *testing.T) {
	release := make(chan struct{})
	started := make(chan struct{}, 1)
	var fail atomic.Bool
	e := newEnv(t, withScanRun(func(ctx context.Context, p *scanner.Progress) (scanner.Summary, error) {
		started <- struct{}{}
		<-release
		if fail.Load() {
			return scanner.Summary{Seen: 2}, errFolder
		}
		return scanner.Summary{Seen: 12, Added: 3, Unchanged: 9}, nil
	}))

	idle := decodeScan(t, e.get("/scan"))
	if idle.Scan.State != "idle" || idle.Scan.StartedAt != "" {
		t.Errorf("status before any scan = %+v, want idle", idle.Scan)
	}

	if rec := e.do(http.MethodPost, "/scan", nil); decodeScan(t, rec).Status != "scan started" {
		t.Fatalf("POST /scan = %s", rec.Body.String())
	}
	<-started
	running := decodeScan(t, e.get("/scan"))
	if running.Scan.State != "running" || running.Scan.Trigger != "api" || running.Scan.FinishedAt != "" {
		t.Errorf("status while running = %+v", running.Scan)
	}

	close(release)
	var done scanResponse
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if done = decodeScan(t, e.get("/scan")); done.Scan.State != "running" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the scan never finished")
		}
	}
	if done.Scan.State != "completed" || done.Scan.FinishedAt == "" || done.Scan.Summary["seen"] != 12 || done.Scan.Summary["added"] != 3 || done.Scan.Summary["unchanged"] != 9 {
		t.Errorf("status after the scan = %+v, want completed with its summary", done.Scan)
	}

	fail.Store(true)
	e.do(http.MethodPost, "/scan", nil)
	<-started
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if done = decodeScan(t, e.get("/scan")); done.Scan.State != "running" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the failing scan never finished")
		}
	}
	if done.Scan.State != "failed" || done.Scan.Error == "" {
		t.Errorf("status after a failed scan = %+v, want failed with an error message", done.Scan)
	}
	if body := e.get("/scan").Body.String(); strings.Contains(body, "/srv/music") || strings.Contains(body, "permission denied") {
		t.Errorf("GET /scan = %s, exposes the folder path or the OS error", body)
	}
	if logged := fmt.Sprint(e.logs.waitForScanLog(t, "scan failed")["error"]); !strings.Contains(logged, "/srv/music") || !strings.Contains(logged, "permission denied") {
		t.Errorf("scan failed log error = %q, want the folder path and the OS error", logged)
	}
}

// scanStatusBody is the part of GET /scan that C6 added: a flat summary of
// whether a scan runs, how far it is, and how the last one went.
type scanStatusBody struct {
	State     string                 `json:"state"`
	Progress  map[string]int         `json:"progress"`
	LastRunAt *string                `json:"last_run_at"`
	LastError *string                `json:"last_error"`
	Scan      struct{ State string } `json:"scan"`
}

func decodeStatus(t *testing.T, rec *httptest.ResponseRecorder) scanStatusBody {
	t.Helper()
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200; body %s", rec.Code, rec.Body.String())
	}
	var b scanStatusBody
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return b
}

// C6: GET /scan says idle or running, with progress counts, the time of the
// last run and the last error, and still carries the fields the app reads.
func TestGetScanShowsIdleAndRunningWithCountsAndLastRun(t *testing.T) {
	release := make(chan struct{})
	started := make(chan struct{}, 1)
	var fail atomic.Bool
	e := newEnv(t, withScanRun(func(ctx context.Context, p *scanner.Progress) (scanner.Summary, error) {
		started <- struct{}{}
		<-release
		if fail.Load() {
			return scanner.Summary{Seen: 2}, errFolder
		}
		return scanner.Summary{Seen: 12, Added: 3, Unchanged: 9}, nil
	}))
	waitDone := func() {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := e.scans.Wait(ctx); err != nil {
			t.Fatal(err)
		}
	}

	before := decodeStatus(t, e.get("/scan"))
	if before.State != "idle" || before.LastRunAt != nil || before.LastError != nil || before.Progress["seen"] != 0 {
		t.Errorf("before any scan = %+v, want idle, no last run, no error, zero counts", before)
	}
	if _, ok := e.get("/scan").Header()["Content-Type"]; !ok {
		t.Error("no content type")
	}

	e.do(http.MethodPost, "/scan", nil)
	<-started
	running := decodeStatus(t, e.get("/scan"))
	if running.State != "running" || running.Scan.State != "running" {
		t.Errorf("while a scan runs = %+v, want state running (and scan.state kept as it was)", running)
	}
	if running.LastRunAt != nil {
		t.Errorf("last_run_at = %v while the first scan runs, want none", *running.LastRunAt)
	}

	release <- struct{}{}
	waitDone()
	done := decodeStatus(t, e.get("/scan"))
	if done.State != "idle" || done.Scan.State != "completed" {
		t.Errorf("after the scan = %+v, want idle, with scan.state completed as before", done)
	}
	if done.LastRunAt == nil || done.LastError != nil || done.Progress["seen"] != 12 || done.Progress["added"] != 3 || done.Progress["unchanged"] != 9 {
		t.Errorf("after the scan = %+v, want a last run time, no error and the run's counts", done)
	}
	if _, err := time.Parse(time.RFC3339, *done.LastRunAt); err != nil {
		t.Errorf("last_run_at %q is not an RFC 3339 time", *done.LastRunAt)
	}

	// While the next scan runs the last run stays visible next to the live state.
	fail.Store(true)
	e.do(http.MethodPost, "/scan", nil)
	<-started
	again := decodeStatus(t, e.get("/scan"))
	if again.State != "running" || again.LastRunAt == nil || *again.LastRunAt != *done.LastRunAt {
		t.Errorf("while the second scan runs = %+v, want running and the first run's time", again)
	}
	release <- struct{}{}
	waitDone()
	failed := decodeStatus(t, e.get("/scan"))
	if failed.State != "idle" || failed.LastError == nil || *failed.LastError == "" || failed.LastRunAt == nil {
		t.Errorf("after a failed scan = %+v, want idle with the last error", failed)
	}
	if body := e.get("/scan").Body.String(); strings.Contains(body, "/srv/music") {
		t.Errorf("GET /scan = %s, exposes the folder path", body)
	}

	// A later success clears the error.
	fail.Store(false)
	e.do(http.MethodPost, "/scan", nil)
	<-started
	release <- struct{}{}
	waitDone()
	if ok := decodeStatus(t, e.get("/scan")); ok.LastError != nil {
		t.Errorf("last_error = %q after a good scan, want none", *ok.LastError)
	}
}

// Only an admin may read it, as before.
func TestGetScanStillNeedsAnAdmin(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount("listener", "a-long-enough-password", "user")
	rec := e.get("/scan", "Authorization", "Bearer "+token)
	if rec.Code != http.StatusForbidden {
		t.Errorf("GET /scan as a user = %d, want 403", rec.Code)
	}
}

// C6: with the watcher on, an album copied into the music folder is served by
// the API within 30 s, without anyone asking for a scan.
func TestCopiedAlbumAppearsInTheAPI(t *testing.T) {
	var e *testEnv
	e = newEnv(t, withScanRun(func(ctx context.Context, p *scanner.Progress) (scanner.Summary, error) {
		return scanner.Scan(ctx, e.musicDir, e.store, scanner.Options{Progress: p, Logger: e.logger, Dirs: scanner.DirsFrom(ctx)})
	}))
	testmedia.Write(t, filepath.Join(e.musicDir, "Artist A", "Old", "01.mp3"), testmedia.MP3{Title: "Old Song", Artist: "Artist A", Album: "Old"})
	if _, err := scanner.Scan(context.Background(), e.musicDir, e.store, scanner.Options{}); err != nil {
		t.Fatal(err)
	}
	auto := scanner.StartAuto(context.Background(), e.scans, scanner.AutoOptions{Root: e.musicDir, Debounce: 200 * time.Millisecond, Logger: e.logger})
	defer auto.Close()
	if !auto.Watching() {
		t.Fatalf("the watcher did not start; log:\n%s", e.logs.String())
	}

	for i := 0; i < 3; i++ {
		testmedia.Write(t, filepath.Join(e.musicDir, "Artist B", "Fresh", fmt.Sprintf("%02d.mp3", i)),
			testmedia.MP3{Title: fmt.Sprintf("Fresh Song %d", i), Artist: "Artist B", Album: "Fresh"})
	}
	deadline := time.Now().Add(30 * time.Second)
	for {
		rec := e.get("/tracks?limit=100")
		if rec.Code == http.StatusOK && strings.Count(rec.Body.String(), "Fresh Song") == 3 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("the album is not in the API after 30 s: %d %s\nlog:\n%s", rec.Code, rec.Body.String(), e.logs.String())
		}
		time.Sleep(25 * time.Millisecond)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := e.scans.Wait(ctx); err != nil {
		t.Fatal(err)
	}
	body := decodeStatus(t, e.get("/scan"))
	if body.State != "idle" || body.LastRunAt == nil || body.Progress["added"] != 3 {
		t.Errorf("GET /scan after the watcher's scan = %+v, want idle, a last run, and the 3 added tracks", body)
	}
}
