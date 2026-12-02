package api

import (
	"fmt"
	"net/http"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Criterion: given an empty library, every list endpoint returns [], never null.
func TestEmptyLibraryListsAreEmptyArrays(t *testing.T) {
	e := newEnv(t)
	pid := e.addPlaylist("Empty")

	for _, target := range []string{
		"/tracks",
		"/tracks?limit=5&offset=10",
		"/tracks/shuffle",
		"/tracks/search?q=anything",
		"/tracks/search?q=",
		"/artists",
		"/albums",
		"/artists/tracks?name=Nobody",
		"/albums/tracks?album=Nothing&artist=Nobody",
		fmt.Sprintf("/playlists/%d/tracks", pid),
	} {
		t.Run(target, func(t *testing.T) {
			rec := e.get(target)
			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, body %q", rec.Code, rec.Body.String())
			}
			if got := strings.TrimSpace(rec.Body.String()); got != "[]" {
				t.Fatalf("body = %q, want []", got)
			}
		})
	}

	// /playlists lists the one empty playlist; with none it must be [] too.
	e2 := newEnv(t)
	if got := strings.TrimSpace(e2.get("/playlists").Body.String()); got != "[]" {
		t.Fatalf("/playlists with no playlists = %q, want []", got)
	}
}

// Criterion: given ?limit=100000000, at most 500 items are returned.
func TestHugeLimitIsCappedAt500(t *testing.T) {
	e := newEnv(t)
	var ids []int64
	for i := range 600 {
		ids = append(ids, e.addTrack(models.Track{Title: fmt.Sprintf("Track %03d", i)}))
	}
	pid := e.addPlaylist("Big", ids...)

	for _, target := range []string{
		"/tracks?limit=100000000",
		"/tracks/shuffle?limit=100000000",
		"/tracks/search?q=Track&limit=100000000",
		"/tracks?limit=99999999999999999999999",
		fmt.Sprintf("/playlists/%d/tracks?limit=100000000", pid),
	} {
		t.Run(target, func(t *testing.T) {
			if n := len(decodeTracks(t, e.get(target))); n != 500 {
				t.Fatalf("got %d items, want 500", n)
			}
		})
	}

	// Defaults are unchanged for the app's existing calls.
	for target, want := range map[string]int{
		"/tracks":                                20,
		"/tracks/shuffle":                        100,
		"/tracks/search?q=Track":                 30,
		fmt.Sprintf("/playlists/%d/tracks", pid): 20,
		"/tracks/shuffle?limit=150":              150,
		"/tracks?limit=20&offset=590":            10,
	} {
		t.Run("default "+target, func(t *testing.T) {
			if n := len(decodeTracks(t, e.get(target))); n != want {
				t.Fatalf("got %d items, want %d", n, want)
			}
		})
	}
}

// Edge case: malformed ids and query values are 400 with the error envelope, never 500.
func TestMalformedInputIs400(t *testing.T) {
	e := newEnv(t)
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P", tid)

	cases := []struct{ method, target, body string }{
		{"GET", "/tracks/abc/stream", ""},
		{"GET", "/tracks/-1/stream", ""},
		{"GET", "/tracks/0/art", ""},
		{"GET", "/tracks/99999999999999999999/stream", ""},
		{"GET", "/tracks/1.5/art/thumbnail", ""},
		{"GET", "/tracks?limit=abc", ""},
		{"GET", "/tracks?limit=-1", ""},
		{"GET", "/tracks?limit=0", ""},
		{"GET", "/tracks?offset=-5", ""},
		{"GET", "/tracks?offset=ten", ""},
		{"GET", "/tracks/shuffle?limit=1e3", ""},
		{"GET", "/tracks/search?q=x&limit=zero", ""},
		{"GET", "/playlists/x/tracks", ""},
		{"GET", fmt.Sprintf("/playlists/%d/tracks?offset=-1", pid), ""},
		{"GET", "/artists/tracks", ""},
		{"GET", "/albums/tracks?artist=A", ""},
		{"DELETE", "/playlists/abc", ""},
		{"DELETE", fmt.Sprintf("/playlists/%d/tracks/zz", pid), ""},
		{"DELETE", "/playlists/zz/tracks/1", ""},
		{"POST", "/playlists", "{not json"},
		{"POST", "/playlists", `{"name":""}`},
		{"POST", "/playlists", `{"name":"   "}`},
		{"POST", "/playlists", `{"name":42}`},
		{"POST", fmt.Sprintf("/playlists/%d/tracks", pid), "{"},
		{"POST", fmt.Sprintf("/playlists/%d/tracks", pid), `{}`},
		{"POST", fmt.Sprintf("/playlists/%d/tracks", pid), `{"track_id":"1"}`},
		{"POST", fmt.Sprintf("/playlists/%d/tracks", pid), `{"track_id":-4}`},
		{"POST", "/playlists/nope/tracks", `{"track_id":1}`},
	}
	for _, c := range cases {
		t.Run(c.method+" "+c.target+" "+c.body, func(t *testing.T) {
			rec := e.do(c.method, c.target, strings.NewReader(c.body), "Content-Type", "application/json")
			assertError(t, rec, http.StatusBadRequest, "bad_request")
		})
	}
}

// Criterion: q=_ and q=% match only literal underscores and percent signs.
func TestSearchTreatsWildcardsLiterally(t *testing.T) {
	e := newEnv(t)
	e.addTrack(models.Track{Title: "100% _wild_ card", Artist: "Percent Artist", Album: "Wildcards"})
	e.addTrack(models.Track{Title: "Under_score", Artist: "Plain", Album: "Plain"})
	e.addTrack(models.Track{Title: `Back\slash`, Artist: "Plain", Album: "Plain"})
	e.addTrack(models.Track{Title: "Plain song", Artist: "Plain", Album: "Plain"})
	e.addTrack(models.Track{Title: "Other", Artist: "Fifty%", Album: "Plain"})
	e.addTrack(models.Track{Title: "Another", Artist: "Plain", Album: "Snake_case"})

	cases := map[string][]string{
		"_":      {"100% _wild_ card", "Another", "Under_score"},
		"%":      {"100% _wild_ card", "Other"},
		`\`:      {`Back\slash`},
		"_wild_": {"100% _wild_ card"},
		"0%":     {"100% _wild_ card"},
		"y%":     {"Other"},
		"%%":     nil,
		"__":     nil,
	}
	for q, want := range cases {
		t.Run("q="+q, func(t *testing.T) {
			got := titles(decodeTracks(t, e.get("/tracks/search?q="+url.QueryEscape(q))))
			if strings.Join(got, "|") != strings.Join(want, "|") {
				t.Fatalf("q=%q matched %q, want %q", q, got, want)
			}
		})
	}
}

// The artist filter uses LIKE for "A / B" splits; its wildcards must be literal too.
func TestArtistTracksTreatsWildcardsLiterally(t *testing.T) {
	e := newEnv(t)
	e.addTrack(models.Track{Title: "Real", Artist: "A_C"})
	e.addTrack(models.Track{Title: "Feature", Artist: "A_C/Guest"})
	e.addTrack(models.Track{Title: "Impostor", Artist: "ABC/Guest"})
	got := titles(decodeTracks(t, e.get("/artists/tracks?name="+url.QueryEscape("A_C"))))
	if strings.Join(got, "|") != "Feature|Real" {
		t.Fatalf("artist A_C matched %q, want [Feature Real]", got)
	}
}

// Edge case: unicode search terms work; invalid UTF-8 and very long terms are not errors.
func TestUnicodeSearch(t *testing.T) {
	e := newEnv(t)
	e.addTrack(models.Track{Title: "Café del Mar 🎵", Artist: "Ünïcødé", Album: "Été"})
	e.addTrack(models.Track{Title: "日本語のうた", Artist: "歌手", Album: "アルバム"})
	e.addTrack(models.Track{Title: "أغنية عربية", Artist: "فنان", Album: "ألبوم"})
	e.addTrack(models.Track{Title: "Jóga", Artist: "Björk / Guest", Album: "Homogenic"})

	for q, want := range map[string]string{
		"Café":    "Café del Mar 🎵",
		"🎵":       "Café del Mar 🎵",
		"日本語":     "日本語のうた",
		"アルバム":    "日本語のうた",
		"عربية":   "أغنية عربية",
		"Björk":   "Jóga",
		"Ünïcødé": "Café del Mar 🎵",
	} {
		t.Run(q, func(t *testing.T) {
			got := titles(decodeTracks(t, e.get("/tracks/search?q="+url.QueryEscape(q))))
			if len(got) != 1 || got[0] != want {
				t.Fatalf("q=%q matched %q, want [%q]", q, got, want)
			}
		})
	}
	// A NUL byte would truncate the SQLite LIKE pattern ("a\x00b" matched "Jóga"),
	// and invalid UTF-8 cannot match any title, so both are rejected as malformed.
	for name, raw := range map[string]string{
		"invalid utf-8": "%FF%FE",
		"nul byte":      "a%00b",
	} {
		t.Run(name, func(t *testing.T) {
			assertError(t, e.get("/tracks/search?q="+raw), http.StatusBadRequest, "bad_request")
		})
	}
	t.Run("very long", func(t *testing.T) {
		if n := len(decodeTracks(t, e.get("/tracks/search?q="+strings.Repeat("x", 4000)))); n != 0 {
			t.Fatalf("got %d results, want 0", n)
		}
	})
}

// Criterion: track JSON never contains absolute server paths, and keeps the
// string "path" field the current app requires.
func TestTrackJSONHasNoAbsolutePaths(t *testing.T) {
	e := newEnv(t)
	id := e.addTrack(models.Track{
		Title: "Song", Artist: "Artist", Album: "Album",
		Path: filepath.Join(e.musicDir, "Artist", "Album", "01 - Song.mp3"),
	})
	e.addTrack(models.Track{Title: "Stray", Artist: "Artist", Album: "Album", Path: "/srv/elsewhere/Stray.mp3"})
	pid := e.addPlaylist("P", id)

	for _, target := range []string{
		"/tracks",
		"/tracks/shuffle",
		"/tracks/search?q=S",
		"/artists/tracks?name=Artist",
		"/albums/tracks?album=Album&artist=Artist",
		fmt.Sprintf("/playlists/%d/tracks", pid),
	} {
		t.Run(target, func(t *testing.T) {
			rec := e.get(target)
			body := rec.Body.String()
			if strings.Contains(body, e.musicDir) || strings.Contains(body, "/srv/elsewhere") {
				t.Fatalf("body leaks a server path: %s", body)
			}
			for _, tr := range decodeTracks(t, rec) {
				p, ok := tr["path"].(string)
				if !ok {
					t.Fatalf("path field missing or not a string: %v", tr)
				}
				if strings.HasPrefix(p, "/") || filepath.IsAbs(p) || strings.Contains(p, "..") {
					t.Fatalf("path %q is absolute or escapes", p)
				}
				switch tr["title"] {
				case "Song":
					if p != "Artist/Album/01 - Song.mp3" {
						t.Fatalf("path = %q, want library-relative Artist/Album/01 - Song.mp3", p)
					}
				case "Stray":
					if p != "Stray.mp3" {
						t.Fatalf("path outside the library = %q, want the bare file name", p)
					}
				}
			}
		})
	}
}

// A playlist that does not exist is a 404 rather than an empty list.
func TestPlaylistTracksUnknownPlaylistIs404(t *testing.T) {
	e := newEnv(t)
	assertError(t, e.get("/playlists/9999/tracks"), http.StatusNotFound, "not_found")
}

func titles(tracks []map[string]any) []string {
	var out []string
	for _, tr := range tracks {
		out = append(out, tr["title"].(string))
	}
	slices.Sort(out)
	return out
}
