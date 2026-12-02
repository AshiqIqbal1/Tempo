package api

import "net/http"

type healthBody struct {
	Status  string `json:"status"`
	Version string `json:"version"`
}

// health reports liveness. It never touches the database or the scan, so it
// stays fast while a scan holds the database. It is logged at debug level
// because container health checks call it every few seconds.
func (a *Router) health(w http.ResponseWriter, r *http.Request) error {
	infoFrom(r).quiet = true
	return writeJSON(w, r, http.StatusOK, healthBody{Status: "ok", Version: a.version})
}
