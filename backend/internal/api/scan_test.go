package api

import (
	"context"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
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

// A POST /scan while the startup scan runs must not start a second scan of
// the same folder.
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

	if err := e.handler.StartScan("startup"); err != nil {
		t.Fatalf("StartScan: %v", err)
	}
	<-started
	if rec := e.logs.waitForScanLog(t, "scan started"); rec["trigger"] != "startup" {
		t.Errorf("scan started trigger = %v, want startup", rec["trigger"])
	}

	rec := e.do(http.MethodPost, "/scan", nil)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"already scanning"`) {
		t.Fatalf("POST /scan during startup scan: %d %s", rec.Code, rec.Body.String())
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

	if err := e.handler.StartScan("startup"); err == nil {
		t.Fatal("StartScan after the root context was canceled returned nil")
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
