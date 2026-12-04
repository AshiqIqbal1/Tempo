package api

import (
	"errors"
	"net/http"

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
type scanBody struct {
	Status string         `json:"status,omitempty"`
	Scan   scanner.Status `json:"scan"`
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
	return writeJSON(w, r, http.StatusOK, scanBody{Status: outcome, Scan: status})
}

// scanStatus reports the status of the running scan, or of the last one.
func (a *Router) scanStatus(w http.ResponseWriter, r *http.Request) error {
	return writeJSON(w, r, http.StatusOK, scanBody{Scan: a.scans.Status()})
}
