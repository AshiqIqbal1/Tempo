package api

import (
	"fmt"
	"net/http"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// systemPlaylist makes a shared auto playlist the way a scan does and returns its id.
func systemPlaylist(t *testing.T, e *testEnv, name string, trackIDs ...int64) int64 {
	t.Helper()
	execRaw(t, e, fmt.Sprintf("INSERT INTO playlists (name, kind) VALUES ('%s', 'system')", name))
	var id int64
	rawQuery(t, e, fmt.Sprintf("SELECT id FROM playlists WHERE name = '%s'", name), &id)
	for pos, tid := range trackIDs {
		execRaw(t, e, fmt.Sprintf("INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES (%d, %d, %d)", id, tid, pos))
	}
	return id
}

// A regular user can read a shared playlist but cannot delete it or change its
// tracks, and the playlist is left as it was.
func TestRegularUsersCannotChangeSystemPlaylists(t *testing.T) {
	e := newEnv(t)
	_, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	track := e.addTrack(models.Track{Title: "one"})
	other := e.addTrack(models.Track{Title: "two"})
	sys := systemPlaylist(t, e, "2021-2026", track)
	as := bearer(token)

	assertError(t, e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d", sys), nil, as...), http.StatusForbidden, "system_playlist_read_only")
	assertError(t, e.postJSON(fmt.Sprintf("/playlists/%d/tracks", sys), fmt.Sprintf(`{"track_id":%d}`, other), as...), http.StatusForbidden, "system_playlist_read_only")
	assertError(t, e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d/tracks/%d", sys, track), nil, as...), http.StatusForbidden, "system_playlist_read_only")

	if n := countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM playlists WHERE id = %d", sys)); n != 1 {
		t.Errorf("the system playlist was deleted by a regular user")
	}
	if n := countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = %d", sys)); n != 1 {
		t.Errorf("the system playlist has %d tracks after a regular user's changes, want 1", n)
	}
}

func TestAdminsCanChangeSystemPlaylists(t *testing.T) {
	e := newEnv(t)
	first := e.addTrack(models.Track{Title: "one"})
	second := e.addTrack(models.Track{Title: "two"})
	sys := systemPlaylist(t, e, "Audiobooks", first)

	if rec := e.postJSON(fmt.Sprintf("/playlists/%d/tracks", sys), fmt.Sprintf(`{"track_id":%d}`, second)); rec.Code != http.StatusNoContent {
		t.Fatalf("admin add track: %d %s", rec.Code, rec.Body.String())
	}
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d/tracks/%d", sys, first), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("admin remove track: %d %s", rec.Code, rec.Body.String())
	}
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d", sys), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("admin delete playlist: %d %s", rec.Code, rec.Body.String())
	}
}

func TestRegularUsersStillChangeTheirOwnPlaylists(t *testing.T) {
	e := newEnv(t)
	alice, token := e.newAccount(aliceName, alicePassword, models.RoleUser)
	track := e.addTrack(models.Track{Title: "one"})
	mine, err := e.store.CreatePlaylist(alice.ID, "Mine")
	if err != nil {
		t.Fatal(err)
	}
	as := bearer(token)

	if rec := e.postJSON(fmt.Sprintf("/playlists/%d/tracks", mine), fmt.Sprintf(`{"track_id":%d}`, track), as...); rec.Code != http.StatusNoContent {
		t.Fatalf("add track to own playlist: %d %s", rec.Code, rec.Body.String())
	}
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d/tracks/%d", mine, track), nil, as...); rec.Code != http.StatusNoContent {
		t.Fatalf("remove track from own playlist: %d %s", rec.Code, rec.Body.String())
	}
}
