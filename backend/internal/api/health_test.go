package api

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// Criterion: GET /health returns 200 JSON with status and version, cheaply,
// without touching the database or the scan.
func TestHealth(t *testing.T) {
	release := make(chan struct{})
	defer close(release)
	scanning := make(chan struct{})
	e := newEnv(t,
		withStore(func(d *db.DB) Store { return authOnlyStore{real: d} }), // any other store call panics
		withScan(func(context.Context) error { close(scanning); <-release; return nil }),
	)
	if rec := e.do("POST", "/scan", nil); rec.Code != http.StatusOK {
		t.Fatalf("start scan: %d %s", rec.Code, rec.Body.String())
	}
	<-scanning // a scan is now running and never finishes during the test

	for _, method := range []string{http.MethodGet, http.MethodHead} {
		begin := time.Now()
		rec := e.do(method, "/health", nil, anonymous...)
		if took := time.Since(begin); took > 100*time.Millisecond {
			t.Errorf("%s /health took %v", method, took)
		}
		if rec.Code != http.StatusOK {
			t.Fatalf("%s /health = %d %s", method, rec.Code, rec.Body.String())
		}
		if ct := rec.Header().Get("Content-Type"); ct != "application/json; charset=utf-8" {
			t.Errorf("Content-Type = %q", ct)
		}
		if method == http.MethodHead {
			continue
		}
		var body map[string]any
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatalf("body %q: %v", rec.Body.String(), err)
		}
		if body["status"] != "ok" || body["version"] != testVersion {
			t.Fatalf("body = %v, want status ok and version %q", body, testVersion)
		}
	}

	// Health checks run every few seconds; they are logged at debug level only.
	for _, l := range e.logs.requestLogs(t) {
		if l["route"] == "/health" && l["level"] != "DEBUG" {
			t.Errorf("health check logged at %v", l["level"])
		}
	}
}
