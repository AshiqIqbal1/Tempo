package api

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const playsPath = "/api/v1/history/plays"

type playRecord struct {
	ID, UserID, TrackID, StartedAt, PlayedMs int64
	Source                                   string
}

// playRecords returns every row of play_events, read straight from the file.
func playRecords(t *testing.T, e *testEnv) []playRecord {
	t.Helper()
	conn, err := sql.Open("sqlite", "file:"+e.dbPath+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	rows, err := conn.Query("SELECT id, user_id, track_id, started_at, played_ms, source FROM play_events ORDER BY id")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []playRecord
	for rows.Next() {
		var r playRecord
		if err := rows.Scan(&r.ID, &r.UserID, &r.TrackID, &r.StartedAt, &r.PlayedMs, &r.Source); err != nil {
			t.Fatal(err)
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

func playBody(trackID int64, extra string) string {
	if extra != "" {
		extra = "," + extra
	}
	return fmt.Sprintf(`{"track_id":%d%s}`, trackID, extra)
}

// SD1: POST /history/plays with a valid track id succeeds and stores one row,
// for the user who sent it and nobody else.
func TestPostingAPlayStoresOneRowForTheCaller(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	trackID := e.addTrack(models.Track{Title: "song"})

	startedAt := e.clock.Now().Add(-90 * time.Second).UTC()
	body := playBody(trackID, fmt.Sprintf(`"started_at":%q,"played_ms":31000,"source":"album"`, startedAt.Format(time.RFC3339)))
	rec := e.postJSON(playsPath, body, bearer(token)...)
	if rec.Code != http.StatusCreated {
		t.Fatalf("status = %d, want 201; body %s", rec.Code, rec.Body.String())
	}
	var reply struct {
		ID int64 `json:"id"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &reply); err != nil || reply.ID <= 0 {
		t.Fatalf("reply %q: id %d, err %v; want the id of the stored play", rec.Body.String(), reply.ID, err)
	}

	got := playRecords(t, e)
	want := playRecord{ID: reply.ID, UserID: alice.ID, TrackID: trackID, StartedAt: startedAt.Unix(), PlayedMs: 31000, Source: "album"}
	if len(got) != 1 || got[0] != want {
		t.Errorf("play_events = %+v, want exactly %+v", got, want)
	}
	if got[0].UserID == e.admin.ID {
		t.Errorf("the play was stored for the admin, not the caller")
	}
}

// Each user's plays are stored under their own account.
func TestPlaysAreStoredPerUser(t *testing.T) {
	e := newEnv(t)
	alice, aliceToken := e.newAccount(aliceName, alicePassword, models.RoleUser)
	trackID := e.addTrack(models.Track{Title: "song"})

	for _, token := range []string{aliceToken, e.adminToken, aliceToken} {
		if rec := e.postJSON(playsPath, playBody(trackID, ""), bearer(token)...); rec.Code != http.StatusCreated {
			t.Fatalf("status = %d, want 201; body %s", rec.Code, rec.Body.String())
		}
	}
	var forAlice, forAdmin int
	for _, r := range playRecords(t, e) {
		switch r.UserID {
		case alice.ID:
			forAlice++
		case e.admin.ID:
			forAdmin++
		default:
			t.Errorf("a play was stored for user %d", r.UserID)
		}
	}
	if forAlice != 2 || forAdmin != 1 {
		t.Errorf("alice has %d plays and the admin %d, want 2 and 1", forAlice, forAdmin)
	}
}

// Only the track id is required. The play starts now, lasted no time we know
// of and has no source.
func TestAPlayWithOnlyATrackIDUsesDefaults(t *testing.T) {
	e := newEnv(t)
	trackID := e.addTrack(models.Track{Title: "song"})

	rec := e.postJSON(playsPath, playBody(trackID, ""))
	if rec.Code != http.StatusCreated {
		t.Fatalf("status = %d, want 201; body %s", rec.Code, rec.Body.String())
	}
	got := playRecords(t, e)
	if len(got) != 1 || got[0].StartedAt != e.clock.Now().Unix() || got[0].PlayedMs != 0 || got[0].Source != "" {
		t.Errorf("play_events = %+v, want one play starting at %d with no duration and no source", got, e.clock.Now().Unix())
	}
}

// SD1: a track id that does not exist answers 404 with the error envelope and
// stores nothing. So does a track whose file a scan could no longer find.
func TestAPlayForATrackThatDoesNotExistIs404(t *testing.T) {
	e := newEnv(t)
	gone := e.addTrack(models.Track{Title: "gone"})
	if err := e.store.MarkMissing(t.Context(), []int64{gone}, e.clock.Now()); err != nil {
		t.Fatal(err)
	}

	for name, trackID := range map[string]int64{"unknown": 99999, "missing": gone} {
		env := assertError(t, e.postJSON(playsPath, playBody(trackID, `"played_ms":31000`)), http.StatusNotFound, "not_found")
		if !strings.Contains(env.Error.Message, "Track") {
			t.Errorf("%s: message %q does not name the track", name, env.Error.Message)
		}
	}
	if got := playRecords(t, e); len(got) != 0 {
		t.Errorf("play_events = %+v, want none", got)
	}
}

// SD1: without a session the answer is 401 and nothing is stored, whether the
// token is missing or unknown.
func TestAPlayWithoutASessionIs401(t *testing.T) {
	e := newEnv(t)
	trackID := e.addTrack(models.Track{Title: "song"})
	body := playBody(trackID, `"played_ms":31000`)

	assertError(t, e.postJSON(playsPath, body, anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.postJSON(playsPath, body, bearer("bogus")...), http.StatusUnauthorized, "session_expired")
	if got := playRecords(t, e); len(got) != 0 {
		t.Errorf("play_events = %+v, want none", got)
	}
}

func TestAPlayWithBadInputIs400AndStoresNothing(t *testing.T) {
	e := newEnv(t)
	trackID := e.addTrack(models.Track{Title: "song"})
	future := e.clock.Now().Add(time.Hour).UTC().Format(time.RFC3339)

	cases := map[string]string{
		"no body fields":          `{}`,
		"zero track id":           `{"track_id":0}`,
		"negative track id":       `{"track_id":-4}`,
		"track id as text":        `{"track_id":"abc"}`,
		"fractional track id":     `{"track_id":1.5}`,
		"not an object":           `[1,2]`,
		"not JSON":                `play it`,
		"negative played_ms":      playBody(trackID, `"played_ms":-1`),
		"played_ms not a number":  playBody(trackID, `"played_ms":"long"`),
		"played_ms beyond a week": playBody(trackID, `"played_ms":604800001`),
		"started_at not a time":   playBody(trackID, `"started_at":"yesterday"`),
		"started_at in future":    playBody(trackID, fmt.Sprintf(`"started_at":%q`, future)),
		"source too long":         playBody(trackID, fmt.Sprintf(`"source":%q`, strings.Repeat("x", 33))),
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			assertError(t, e.postJSON(playsPath, body), http.StatusBadRequest, "bad_request")
		})
	}
	if got := playRecords(t, e); len(got) != 0 {
		t.Errorf("play_events = %+v, want none", got)
	}
}

// A clock a few minutes ahead of the server's is fine.
func TestAPlayStartedAFewMinutesAheadIsAccepted(t *testing.T) {
	e := newEnv(t)
	trackID := e.addTrack(models.Track{Title: "song"})
	ahead := e.clock.Now().Add(2 * time.Minute).UTC().Format(time.RFC3339)
	if rec := e.postJSON(playsPath, playBody(trackID, fmt.Sprintf(`"started_at":%q`, ahead))); rec.Code != http.StatusCreated {
		t.Fatalf("status = %d, want 201; body %s", rec.Code, rec.Body.String())
	}
}

// A failure of the store is a 500 in the error envelope that does not leak the cause.
func TestAPlayThatCannotBeStoredIs500(t *testing.T) {
	e := newEnv(t, withStore(func(s *db.DB) Store { return failingStore{s} }))
	trackID := e.addTrack(models.Track{Title: "song"})

	rec := e.postJSON(playsPath, playBody(trackID, ""))
	env := assertError(t, rec, http.StatusInternalServerError, "internal_error")
	if strings.Contains(env.Error.Message, errBoom.Error()) {
		t.Errorf("the message leaks the cause: %q", env.Error.Message)
	}
}

// SD1: the genre is part of the track in every list, with an empty string for
// a track that has none.
func TestTracksCarryTheirGenre(t *testing.T) {
	e := newEnv(t)
	e.addTrack(models.Track{Title: "with", Genre: "Jazz"})
	e.addTrack(models.Track{Title: "without"})

	genres := func(tracks []map[string]any) map[string]any {
		out := map[string]any{}
		for _, tr := range tracks {
			out[tr["title"].(string)] = tr["genre"]
		}
		return out
	}
	want := map[string]any{"with": "Jazz", "without": ""}

	if got := genres(decodeTracks(t, e.get("/tracks"))); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("GET /tracks genres = %v, want %v", got, want)
	}
	page := e.getPage("/api/v1/tracks")
	if got := genres(page.Items); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("GET /api/v1/tracks genres = %v, want %v", got, want)
	}
}
