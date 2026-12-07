package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Criterion: a server error is the JSON envelope with a human-readable message,
// and its log line has the request id, route, status and duration but no query values.
func TestServerErrorEnvelopeAndLogLine(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return failingStore{d} }))

	rec := e.get("/tracks?limit=7&offset=3&secret=hunter2-query-value")
	env := assertError(t, rec, http.StatusInternalServerError, "internal_error")
	if strings.Contains(env.Error.Message, errBoom.Error()) {
		t.Errorf("message leaks the internal error: %q", env.Error.Message)
	}
	reqID := rec.Header().Get("X-Request-Id")
	if reqID == "" {
		t.Fatal("response has no X-Request-Id header")
	}

	logs := e.logs.requestLogs(t)
	if len(logs) != 1 {
		t.Fatalf("got %d request log lines, want 1:\n%s", len(logs), e.logs.String())
	}
	l := logs[0]
	if l["level"] != "ERROR" {
		t.Errorf("level = %v, want ERROR", l["level"])
	}
	if l["request_id"] != reqID {
		t.Errorf("request_id = %v, want %q", l["request_id"], reqID)
	}
	if l["route"] != "/tracks" || l["method"] != "GET" {
		t.Errorf("route/method = %v %v, want GET /tracks", l["method"], l["route"])
	}
	if l["status"] != float64(500) {
		t.Errorf("status = %v, want 500", l["status"])
	}
	if _, ok := l["duration_ms"].(float64); !ok {
		t.Errorf("duration_ms missing or not a number: %v", l["duration_ms"])
	}
	if !strings.Contains(fmt.Sprint(l["error"]), errBoom.Error()) {
		t.Errorf("error field %v does not carry the cause", l["error"])
	}
	all := e.logs.String()
	for _, leak := range []string{"hunter2-query-value", "limit=7", "offset=3", "secret="} {
		if strings.Contains(all, leak) {
			t.Errorf("logs contain query string value %q:\n%s", leak, all)
		}
	}
}

// Every request gets exactly one structured access log line.
func TestAccessLogForSuccessfulRequest(t *testing.T) {
	e := newEnv(t)
	id := e.addTrack(models.Track{Title: "Song"})
	rec := e.get(fmt.Sprintf("/tracks/%d/art?x=private-value", id))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d", rec.Code)
	}
	logs := e.logs.requestLogs(t)
	if len(logs) != 1 {
		t.Fatalf("want 1 request log, got:\n%s", e.logs.String())
	}
	l := logs[0]
	if l["level"] != "INFO" || l["route"] != "/tracks/{id}/art" || l["status"] != float64(404) {
		t.Errorf("unexpected log line %v", l)
	}
	if strings.Contains(e.logs.String(), "private-value") {
		t.Errorf("query value logged")
	}
}

// Criterion: panics are recovered into a 500 envelope and the server keeps serving.
func TestPanicIsRecoveredInto500Envelope(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return panicStore{d} }))
	rec := e.get("/artists")
	assertError(t, rec, http.StatusInternalServerError, "internal_error")

	var sawPanic bool
	for _, l := range e.logs.entries(t) {
		if l["level"] == "ERROR" && strings.Contains(fmt.Sprint(l["error"]), "boom: simulated bug") {
			sawPanic = true
			if !strings.Contains(fmt.Sprint(l["stack"]), "panicStore") {
				t.Errorf("panic log has no stack: %v", l)
			}
		}
	}
	if !sawPanic {
		t.Fatalf("panic was not logged at error level:\n%s", e.logs.String())
	}
	if rec := e.get("/albums"); rec.Code != http.StatusOK {
		t.Fatalf("server did not keep serving after a panic: %d", rec.Code)
	}
}

// Criterion: a DELETE that fails in the database is 5xx, not 204.
func TestDeleteFailureInDatabaseIs5xx(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return failingStore{d} }))
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P", tid)

	assertError(t, e.do("DELETE", fmt.Sprintf("/playlists/%d", pid), nil), http.StatusInternalServerError, "internal_error")
	assertError(t, e.do("DELETE", fmt.Sprintf("/playlists/%d/tracks/%d", pid, tid), nil), http.StatusInternalServerError, "internal_error")
}

func TestDeletePlaylist(t *testing.T) {
	e := newEnv(t)
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P", tid)

	if rec := e.do("DELETE", fmt.Sprintf("/playlists/%d/tracks/%d", pid, tid), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("remove track: status %d %s", rec.Code, rec.Body.String())
	}
	if n := len(decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", pid)))); n != 0 {
		t.Fatalf("track still in playlist")
	}
	if rec := e.do("DELETE", fmt.Sprintf("/playlists/%d", pid), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete playlist: status %d %s", rec.Code, rec.Body.String())
	}
	if got := strings.TrimSpace(e.get("/playlists").Body.String()); got != "[]" {
		t.Fatalf("playlist still listed: %s", got)
	}
	assertError(t, e.do("DELETE", fmt.Sprintf("/playlists/%d", pid), nil), http.StatusNotFound, "not_found")
	assertError(t, e.do("DELETE", "/playlists/9999/tracks/1", nil), http.StatusNotFound, "not_found")
}

// Criterion: a nonexistent track or playlist in POST /playlists/{id}/tracks is 404.
func TestAddToPlaylistMissingTrackOrPlaylistIs404(t *testing.T) {
	e := newEnv(t)
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P")

	env := assertError(t, e.do("POST", fmt.Sprintf("/playlists/%d/tracks", pid), strings.NewReader(`{"track_id":424242}`)), http.StatusNotFound, "not_found")
	if !strings.Contains(strings.ToLower(env.Error.Message), "track") {
		t.Errorf("message %q does not say the track is missing", env.Error.Message)
	}
	env = assertError(t, e.do("POST", "/playlists/9999/tracks", strings.NewReader(fmt.Sprintf(`{"track_id":%d}`, tid))), http.StatusNotFound, "not_found")
	if !strings.Contains(strings.ToLower(env.Error.Message), "playlist") {
		t.Errorf("message %q does not say the playlist is missing", env.Error.Message)
	}
	if n := len(decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", pid)))); n != 0 {
		t.Fatalf("a missing track was added anyway")
	}

	rec := e.do("POST", fmt.Sprintf("/playlists/%d/tracks", pid), strings.NewReader(fmt.Sprintf(`{"track_id":%d}`, tid)))
	if rec.Code != http.StatusNoContent {
		t.Fatalf("valid add: status %d %s", rec.Code, rec.Body.String())
	}
	if n := len(decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", pid)))); n != 1 {
		t.Fatalf("valid add did not add the track")
	}
}

func TestAddToPlaylistDatabaseFailureIs500(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return failingStore{d} }))
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P")
	rec := e.do("POST", fmt.Sprintf("/playlists/%d/tracks", pid), strings.NewReader(fmt.Sprintf(`{"track_id":%d}`, tid)))
	assertError(t, rec, http.StatusInternalServerError, "internal_error")
}

// Lookups distinguish "missing" (404) from "database failed" (500).
func TestLookupFailuresAre500Not404(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return failingStore{d} }))
	assertError(t, e.get("/tracks/1/art"), http.StatusInternalServerError, "internal_error")
	assertError(t, e.get("/tracks/1/stream"), http.StatusInternalServerError, "internal_error")
}

func TestUnknownRouteAndWrongMethodUseEnvelope(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.get("/nope"), http.StatusNotFound, "not_found")
	rec := e.do("DELETE", "/tracks", nil)
	assertError(t, rec, http.StatusMethodNotAllowed, "method_not_allowed")
	if allow := rec.Header().Get("Allow"); !strings.Contains(allow, "GET") {
		t.Errorf("Allow = %q, want it to list GET", allow)
	}
	l := e.logs.requestLogs(t)
	if len(l) != 2 || l[0]["status"] != float64(404) || l[1]["status"] != float64(405) {
		t.Fatalf("unexpected logs:\n%s", e.logs.String())
	}
}

func TestOversizedBodyIs413(t *testing.T) {
	e := newEnv(t)
	body := `{"name":"` + strings.Repeat("a", 2<<20) + `"}`
	assertError(t, e.do("POST", "/playlists", strings.NewReader(body)), http.StatusRequestEntityTooLarge, "payload_too_large")
}

func TestCreatePlaylistResponseShape(t *testing.T) {
	e := newEnv(t)
	rec := e.do("POST", "/playlists", strings.NewReader(`{"name":"Road trip"}`))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d %s", rec.Code, rec.Body.String())
	}
	var got map[string]int64
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil || got["id"] == 0 {
		t.Fatalf("body %q, want {\"id\":N}", rec.Body.String())
	}
}

func TestRequestID(t *testing.T) {
	e := newEnv(t)
	if got := e.get("/playlists", "X-Request-Id", "abc-123_DEF.4").Header().Get("X-Request-Id"); got != "abc-123_DEF.4" {
		t.Errorf("valid incoming id not echoed: %q", got)
	}
	for _, bad := range []string{"has space", strings.Repeat("x", 200), "line\u2028break", `quote"`} {
		got := e.get("/playlists", "X-Request-Id", bad).Header().Get("X-Request-Id")
		if got == "" || got == bad {
			t.Errorf("invalid incoming id %q not replaced: %q", bad, got)
		}
	}
	a := e.get("/playlists").Header().Get("X-Request-Id")
	b := e.get("/playlists").Header().Get("X-Request-Id")
	if a == "" || a == b {
		t.Errorf("generated ids not unique: %q %q", a, b)
	}
}

func TestTriggerScan(t *testing.T) {
	release := make(chan struct{})
	started := make(chan struct{}, 4)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	e := newEnv(t, withContext(ctx), withScan(func(context.Context) error {
		started <- struct{}{}
		<-release
		return errBoom
	}))

	rec := e.do("POST", "/scan", nil)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"scan started"`) {
		t.Fatalf("first scan: %d %s", rec.Code, rec.Body.String())
	}
	<-started
	rec = e.do("POST", "/scan", nil)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"already scanning"`) {
		t.Fatalf("second scan: %d %s", rec.Code, rec.Body.String())
	}
	close(release)

	// The scan error is logged rather than dropped.
	deadline := time.Now().Add(5 * time.Second)
	for !strings.Contains(e.logs.String(), errBoom.Error()) {
		if time.Now().After(deadline) {
			t.Fatalf("scan error not logged:\n%s", e.logs.String())
		}
		time.Sleep(10 * time.Millisecond)
	}

	// No new scans once shutdown has begun.
	cancel()
	assertError(t, e.do("POST", "/scan", nil), http.StatusServiceUnavailable, "unavailable")
}
