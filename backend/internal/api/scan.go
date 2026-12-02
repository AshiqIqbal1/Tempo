package api

import (
	"errors"
	"net/http"
	"runtime/debug"
	"time"
)

var (
	errScanRunning  = errors.New("a scan is already running")
	errShuttingDown = &apiError{
		status:  http.StatusServiceUnavailable,
		code:    "unavailable",
		message: "The server is shutting down, so it cannot start a scan.",
	}
)

func (a *Router) triggerScan(w http.ResponseWriter, r *http.Request) error {
	if err := a.StartScan("api"); errors.Is(err, errScanRunning) {
		return writeJSON(w, r, http.StatusOK, map[string]string{"status": "already scanning"})
	} else if err != nil {
		return err
	}
	return writeJSON(w, r, http.StatusOK, map[string]string{"status": "scan started"})
}

// StartScan starts a library scan in the background; trigger names its cause
// in the logs. It starts nothing and returns an error when a scan is already
// running or the root context is canceled.
func (a *Router) StartScan(trigger string) error {
	if a.baseCtx.Err() != nil {
		return errShuttingDown
	}
	a.scanMu.Lock()
	defer a.scanMu.Unlock()
	if a.scanning {
		return errScanRunning
	}
	a.scanning = true
	go a.runScan(trigger)
	return nil
}

func (a *Router) runScan(trigger string) {
	start := time.Now()
	defer func() {
		if p := recover(); p != nil {
			a.logger.Error("scan panicked", "panic", p, "stack", string(debug.Stack()))
		}
		a.scanMu.Lock()
		a.scanning = false
		a.scanMu.Unlock()
	}()
	a.logger.Info("scan started", "trigger", trigger)
	if err := a.scan(a.baseCtx); err != nil {
		a.logger.Error("scan failed", "error", err, "duration_ms", time.Since(start).Milliseconds())
		return
	}
	a.logger.Info("scan finished", "duration_ms", time.Since(start).Milliseconds())
}
