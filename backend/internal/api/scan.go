package api

import (
	"errors"
	"net/http"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
)

var errShuttingDown = &apiError{
	status:  http.StatusServiceUnavailable,
	code:    "unavailable",
	message: "The server is shutting down, so it cannot start a scan.",
}

// scanBody is the response of POST /scan and GET /scan. Status is the short
// outcome of a POST /scan, kept for the app: "scan started" or "already
// scanning". Scan is the status of the scan that is running, or of the last one.
//
// The rest is the summary a status screen wants. State is "running" while a
// scan runs and "idle" otherwise, and Progress holds the live counts of the
// running scan or the counts of the last one. LastRunAt is when the last scan
// finished and LastError says how it failed; both are null when there is
// nothing to report, and a scan that ends well clears the error.
type scanBody struct {
	Status    string          `json:"status,omitempty"`
	Scan      scanner.Status  `json:"scan"`
	State     string          `json:"state"`
	Progress  scanner.Summary `json:"progress"`
	LastRunAt *time.Time      `json:"last_run_at"`
	LastError *string         `json:"last_error"`
}

// newScanBody describes the scans for the response, given the status of the
// running scan or of the last one.
func (a *Router) newScanBody(status scanner.Status) scanBody {
	b := scanBody{Scan: status, State: "idle", Progress: status.Summary}
	if status.State == scanner.StateRunning {
		b.State = "running"
	}
	if last, ok := a.scans.LastRun(); ok {
		b.LastRunAt = last.FinishedAt
		if last.Error != "" {
			b.LastError = &last.Error
		}
		if b.State == "idle" {
			b.Progress = last.Summary
		}
	}
	return b
}

// triggerScan starts a scan unless one is already running. Either way it
// reports the status of the running scan.
func (a *Router) triggerScan(w http.ResponseWriter, r *http.Request) error {
	status, started, err := a.scans.Start("api")
	if errors.Is(err, scanner.ErrShuttingDown) {
		return errShuttingDown
	}
	if err != nil {
		return internalError(err)
	}
	outcome := "already scanning"
	if started {
		outcome = "scan started"
	}
	body := a.newScanBody(status)
	body.Status = outcome
	return writeJSON(w, r, http.StatusOK, body)
}

// scanStatus reports the status of the running scan, or of the last one.
func (a *Router) scanStatus(w http.ResponseWriter, r *http.Request) error {
	return writeJSON(w, r, http.StatusOK, a.newScanBody(a.scans.Status()))
}
