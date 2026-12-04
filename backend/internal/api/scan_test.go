package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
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
