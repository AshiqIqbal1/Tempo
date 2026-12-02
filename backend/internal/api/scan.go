package api

import (
	"net/http"
	"runtime/debug"
	"time"
)

func (a *app) triggerScan(w http.ResponseWriter, r *http.Request) error {
	if a.baseCtx.Err() != nil {
		return &apiError{
			status:  http.StatusServiceUnavailable,
			code:    "unavailable",
			message: "The server is shutting down, so it cannot start a scan.",
		}
	}
	a.scanMu.Lock()
	if a.scanning {
		a.scanMu.Unlock()
		return writeJSON(w, r, http.StatusOK, map[string]string{"status": "already scanning"})
	}
	a.scanning = true
	a.scanMu.Unlock()

	go a.runScan()
	return writeJSON(w, r, http.StatusOK, map[string]string{"status": "scan started"})
}

func (a *app) runScan() {
	start := time.Now()
	defer func() {
		if p := recover(); p != nil {
			a.logger.Error("scan panicked", "panic", p, "stack", string(debug.Stack()))
		}
		a.scanMu.Lock()
		a.scanning = false
		a.scanMu.Unlock()
	}()
	a.logger.Info("scan started", "trigger", "api")
	if err := a.scan(a.baseCtx); err != nil {
		a.logger.Error("scan failed", "error", err, "duration_ms", time.Since(start).Milliseconds())
		return
	}
	a.logger.Info("scan finished", "duration_ms", time.Since(start).Milliseconds())
}
