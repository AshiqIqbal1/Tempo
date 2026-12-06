package api

import (
	"context"
	"encoding/json"
	"fmt"
	"image/color"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// accentOfCover is the accent the server stores for a cover: that of its
// thumbnail, which for a flat colour is the colour give or take what the JPEG
// of the thumbnail loses.
func accentOfCover(t *testing.T, cover []byte) string {
	t.Helper()
	thumb, err := artwork.Thumbnail(cover)
	if err != nil {
		t.Fatal(err)
	}
	accent, ok := artwork.CoverAccent(cover, thumb)
	if !ok {
		t.Fatal("the cover has no accent")
	}
	return accent
}

// redCover is the cover of Red Song in accentLibrary.
var redCover = testmedia.Solid(300, 300, color.RGBA{200, 30, 30, 255}, true)

// accentLibrary scans three albums of one song each: a red cover, a grey cover
// (which has no colour) and no cover. It returns the id of each song.
func (e *testEnv) accentLibrary() (red, grey, plain int64) {
	e.t.Helper()
	for _, f := range []struct {
		rel, title, album string
		cover             []byte
	}{
		{"red.mp3", "Red Song", "Red Album", redCover},
		{"grey.mp3", "Grey Song", "Grey Album", testmedia.Solid(300, 300, color.RGBA{120, 120, 120, 255}, true)},
		{"plain.mp3", "Plain Song", "Plain Album", nil},
	} {
		testmedia.Write(e.t, filepath.Join(e.musicDir, f.rel), testmedia.MP3{Title: f.title, Artist: "Artist", Album: f.album, Cover: f.cover})
	}
	if _, err := scanner.Scan(context.Background(), e.musicDir, e.store, scanner.Options{}); err != nil {
		e.t.Fatalf("scan: %v", err)
	}
	ids := map[string]int64{}
	tracks, err := e.store.GetTracks(10, 0)
	if err != nil {
		e.t.Fatal(err)
	}
	for _, tr := range tracks {
		ids[tr.Title] = tr.ID
	}
	return ids["Red Song"], ids["Grey Song"], ids["Plain Song"]
}

// jsonItems reads the tracks or albums of a response, whether it is a plain
// array or a page envelope.
func jsonItems(t *testing.T, target string, body []byte) []map[string]any {
	t.Helper()
	var plain []map[string]any
	if err := json.Unmarshal(body, &plain); err == nil {
		return plain
	}
	var page struct {
		Items []map[string]any `json:"items"`
	}
	if err := json.Unmarshal(body, &page); err != nil {
		t.Fatalf("GET %s: %q is neither a list nor a page: %v", target, body, err)
	}
	return page.Items
}

// Criterion: every route that returns tracks sends the accent of the cover of
// each, as the "accent" field, and leaves the field out for a track whose cover
// has no colour or that has no cover.
func TestEveryTrackRouteSendsTheAccent(t *testing.T) {
	e := newEnv(t)
	red, _, _ := e.accentLibrary()
	redAccent := accentOfCover(t, redCover)
	playlist := e.addPlaylist("Mix", red)
	smart := e.smartPlaylistID(`{"artist":"Artist"}`)

	// Each target lists the tracks of the library, or of one album, and a
	// route that is not a list of all of them says which title to look at.
	for _, target := range []string{
		"/tracks",
		"/tracks/search?q=song",
		"/tracks/shuffle",
		"/albums/tracks?album=Red+Album&artist=Artist",
		"/artists/tracks?name=Artist",
		fmt.Sprintf("/playlists/%d/tracks", playlist),
		apiV1 + "/tracks",
		apiV1 + "/tracks?q=song",
		apiV1 + "/tracks?artist=Artist",
		apiV1 + "/tracks/search?q=song",
		apiV1 + "/tracks/shuffle",
		apiV1 + "/albums/tracks?album=Red+Album&artist=Artist",
		apiV1 + "/artists/tracks?name=Artist",
		fmt.Sprintf("%s/playlists/%d/tracks", apiV1, playlist),
		fmt.Sprintf("%s/playlists/%d/tracks", apiV1, smart),
	} {
		rec := e.get(target)
		if rec.Code != http.StatusOK {
			t.Errorf("GET %s: status %d, body %s", target, rec.Code, rec.Body.String())
			continue
		}
		items := jsonItems(t, target, rec.Body.Bytes())
		found := false
		for _, it := range items {
			title := it["title"].(string)
			accent, has := it["accent"]
			switch title {
			case "Red Song":
				found = true
				if accent != redAccent {
					t.Errorf("GET %s: Red Song accent = %v, want %s (item %v)", target, accent, redAccent, it)
				}
			case "Grey Song", "Plain Song":
				if has {
					t.Errorf("GET %s: %s has an accent %v, want the field left out", target, title, accent)
				}
			}
		}
		if !found {
			t.Errorf("GET %s did not list Red Song: %v", target, items)
		}
	}
}

func (e *testEnv) smartPlaylistID(rules string) int64 {
	e.t.Helper()
	rec := e.sendJSON(http.MethodPost, apiV1+"/smart-playlists", `{"name":"Smart","rules":`+rules+`}`)
	if rec.Code != http.StatusCreated {
		e.t.Fatalf("create smart playlist: %d %s", rec.Code, rec.Body.String())
	}
	var p struct {
		ID int64 `json:"id"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil || p.ID == 0 {
		e.t.Fatalf("smart playlist reply %s: %v", rec.Body.String(), err)
	}
	return p.ID
}

// Criterion: the album lists send the accent of the cover of the album's first
// track.
func TestAlbumRoutesSendTheAccentOfTheFirstTrack(t *testing.T) {
	e := newEnv(t)
	e.accentLibrary()
	redAccent := accentOfCover(t, redCover)
	for _, target := range []string{"/albums", apiV1 + "/albums"} {
		rec := e.get(target)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s: status %d, body %s", target, rec.Code, rec.Body.String())
		}
		got := map[string]any{}
		for _, a := range jsonItems(t, target, rec.Body.Bytes()) {
			accent, has := a["accent"]
			if !has {
				accent = nil
			}
			got[a["album"].(string)] = accent
		}
		want := map[string]any{"Red Album": redAccent, "Grey Album": nil, "Plain Album": nil}
		if fmt.Sprint(got) != fmt.Sprint(want) {
			t.Errorf("GET %s: accents = %v, want %v", target, got, want)
		}
	}
}

// The raw JSON of a track and an album has the field with the colour, and a
// track or album that has none does not.
func TestAccentIsInTheJSONOfATrackAndAnAlbum(t *testing.T) {
	e := newEnv(t)
	e.accentLibrary()
	redAccent := accentOfCover(t, redCover)

	rec := e.get(apiV1 + "/tracks?q=" + url.QueryEscape("Red Song"))
	if !strings.Contains(rec.Body.String(), `"accent":"`+redAccent+`"`) {
		t.Errorf("track JSON has no accent: %s", rec.Body.String())
	}
	rec = e.get(apiV1 + "/albums")
	if n := strings.Count(rec.Body.String(), `"accent"`); n != 1 {
		t.Errorf("the album list has %d accent fields, want 1 (for Red Album only): %s", n, rec.Body.String())
	}
}

// The accent follows the cover when a track's cover changes.
func TestAccentChangesWithTheCover(t *testing.T) {
	e := newEnv(t)
	red, _, _ := e.accentLibrary()
	before, err := e.store.GetTrack(red)
	if err != nil || before.Accent == "" {
		t.Fatalf("Red Song before = %+v, err %v", before, err)
	}

	testmedia.Write(t, filepath.Join(e.musicDir, "red.mp3"), testmedia.MP3{
		Title: "Red Song", Artist: "Artist", Album: "Red Album",
		Cover: testmedia.Solid(300, 300, color.RGBA{30, 60, 200, 255}, true),
	})
	if _, err := scanner.Scan(context.Background(), e.musicDir, e.store, scanner.Options{}); err != nil {
		t.Fatal(err)
	}
	after, err := e.store.GetTrack(red)
	if err != nil {
		t.Fatal(err)
	}
	var r, g, b int
	if _, err := fmt.Sscanf(after.Accent, "#%02X%02X%02X", &r, &g, &b); err != nil || b < 150 || r > 80 {
		t.Errorf("accent after the cover became blue = %q, want a blue one (before %q)", after.Accent, before.Accent)
	}
}
