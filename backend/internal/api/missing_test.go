package api

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// A2: a track whose file is gone is marked missing. It is not listed, found by
// search, streamed, shown in a playlist or accepted into one, but its playlist
// entry is kept and returns with it.
func TestMissingTracksAreHiddenFromEveryEndpoint(t *testing.T) {
	e := newEnv(t)
	goneFile := e.addFile("Gone Artist/Gone Album/gone.mp3", []byte("audio"))
	stayFile := e.addFile("Stay Artist/Stay Album/stay.mp3", []byte("audio"))
	ids, err := e.store.UpsertTracks(context.Background(), []db.NewTrack{
		{Track: models.Track{Title: "Gone Song", Artist: "Gone Artist", Album: "Gone Album", Path: goneFile}, Art: []byte("art"), Thumbnail: []byte("thumb")},
		{Track: models.Track{Title: "Stay Song", Artist: "Stay Artist", Album: "Stay Album", Path: stayFile}},
	}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	gone, stay := ids[0], ids[1]
	playlist := e.addPlaylist("Both", gone, stay)

	if err := e.store.MarkMissing(context.Background(), []int64{gone}, time.Now()); err != nil {
		t.Fatal(err)
	}

	titles := func(target string) []string {
		var out []string
		for _, tr := range decodeTracks(t, e.get(target)) {
			out = append(out, tr["title"].(string))
		}
		return out
	}
	for _, target := range []string{"/tracks", "/tracks/search?q=Song", fmt.Sprintf("/playlists/%d/tracks", playlist), "/tracks/shuffle"} {
		if got := titles(target); len(got) != 1 || got[0] != "Stay Song" {
			t.Errorf("GET %s listed %v, want only Stay Song", target, got)
		}
	}
	// The paginated lists under /api/v1 hide it too.
	for _, target := range []string{"/api/v1/tracks", fmt.Sprintf("/api/v1/playlists/%d/tracks", playlist)} {
		if got := e.getPage(target).Items; len(got) != 1 || got[0]["title"] != "Stay Song" {
			t.Errorf("GET %s listed %v, want only Stay Song", target, got)
		}
	}
	for _, target := range []string{
		"/api/v1/artists/tracks?name=Gone+Artist",
		"/api/v1/albums/tracks?album=Gone+Album&artist=Gone+Artist",
	} {
		if got := e.getPage(target).Items; len(got) != 0 {
			t.Errorf("GET %s listed %v, want nothing", target, got)
		}
	}
	for target, field := range map[string]string{"/api/v1/artists": "artist", "/api/v1/albums": "album"} {
		for _, item := range e.getPage(target).Items {
			if strings.HasPrefix(item[field].(string), "Gone") {
				t.Errorf("GET %s lists the missing track's %s: %v", target, field, item)
			}
		}
	}
	if rec := e.get(fmt.Sprintf("/tracks/%d/stream", gone)); rec.Code != http.StatusNotFound {
		t.Errorf("stream of a missing track = %d, want 404", rec.Code)
	}
	for _, suffix := range []string{"art", "art/thumbnail"} {
		if rec := e.get(fmt.Sprintf("/tracks/%d/%s", gone, suffix)); rec.Code != http.StatusNotFound {
			t.Errorf("%s of a missing track = %d, want 404", suffix, rec.Code)
		}
	}
	if rec := e.get("/albums"); strings.Contains(rec.Body.String(), "Gone Album") {
		t.Errorf("/albums lists the missing track's album: %s", rec.Body.String())
	}
	if rec := e.get("/playlists"); !strings.Contains(rec.Body.String(), `"track_count":1`) {
		t.Errorf("/playlists = %s, want the playlist to count only the visible track", rec.Body.String())
	}
	rec := e.do(http.MethodPost, fmt.Sprintf("/playlists/%d/tracks", playlist), strings.NewReader(fmt.Sprintf(`{"track_id":%d}`, gone)))
	if rec.Code != http.StatusNotFound {
		t.Errorf("adding a missing track to a playlist = %d %s, want 404", rec.Code, rec.Body.String())
	}

	// The file returns at the same path: the track and its playlist entry are back.
	if _, err := e.store.UpsertTracks(context.Background(), []db.NewTrack{
		{Track: models.Track{Title: "Gone Song", Artist: "Gone Artist", Album: "Gone Album", Path: goneFile}},
	}, time.Now()); err != nil {
		t.Fatal(err)
	}
	if got := titles(fmt.Sprintf("/playlists/%d/tracks", playlist)); len(got) != 2 {
		t.Errorf("playlist after the file returned = %v, want both tracks", got)
	}
	if rec := e.get(fmt.Sprintf("/tracks/%d/stream", gone)); rec.Code != http.StatusOK {
		t.Errorf("stream after the file returned = %d, want 200", rec.Code)
	}
}
