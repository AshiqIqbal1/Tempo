package db

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"
)

func closestTitles(t *testing.T, database *DB, text string, limit int) []string {
	t.Helper()
	got, err := database.ClosestTracks(text, limit)
	if err != nil {
		t.Fatalf("ClosestTracks(%q): %v", text, err)
	}
	return titles(got)
}

// A word of the query that matches is enough, and the tracks that match more of
// the words come first. The exact search needs every word.
func TestClosestTracksMatchesAnyWordAndRanksMoreWordsFirst(t *testing.T) {
	database, _ := fixtureDB(t)

	if strict := search(t, database, "Bohemian Rhapsody Led Zeppelin"); len(strict) != 0 {
		t.Fatalf("the strict search finds %v: the test needs a query it cannot answer", titleList(strict))
	}
	got := closestTitles(t, database, "Bohemian Rhapsody Led Zeppelin", 5)
	if len(got) == 0 || got[0] != "Bohemian Rhapsody" {
		t.Errorf("closest = %q, want Bohemian Rhapsody first", got)
	}

	got = closestTitles(t, database, "Karma Fayakun", 5)
	if !slices.Equal(got, []string{"Karma Police"}) {
		t.Errorf("one word of two matches: closest = %q, want only Karma Police", got)
	}

	// Two words beat one: Halo has the title and the artist, the others the artist.
	got = closestTitles(t, database, "Beyonce Halo Kun", 5)
	if len(got) < 2 || got[0] != "Halo" {
		t.Errorf("closest = %q, want Halo first, then the other Beyonce tracks", got)
	}
	for _, title := range got[1:] {
		if title == "Halo" {
			t.Errorf("Halo is listed twice in %q", got)
		}
	}
}

func TestClosestTracksIgnoresCaseAccentsAndPunctuation(t *testing.T) {
	database, _ := fixtureDB(t)
	for query, want := range map[string]string{
		"BJORK JOGA kun":      "Jóga",
		"dont stop kun":       "Don't Stop Me Now",
		"motorhead ace kunfu": "Ace of Spades",
	} {
		got := closestTitles(t, database, query, 5)
		if len(got) == 0 || got[0] != want {
			t.Errorf("closest(%q) = %q, want %q first", query, got, want)
		}
	}
}

// The relaxed search forgives one more typo than the exact one, for the words
// long enough that it still means something.
func TestClosestTracksForgivesMoreTyposThanTheSearch(t *testing.T) {
	database, _ := fixtureDB(t)
	if strict := search(t, database, "Wnderwl"); len(strict) != 0 {
		t.Fatalf("the strict search already finds %v", titleList(strict))
	}
	if got := closestTitles(t, database, "Wnderwl", 5); !slices.Equal(got, []string{"Wonderwall"}) {
		t.Errorf("closest(Wnderwl) = %q, want Wonderwall", got)
	}
	// A short word is not stretched: a typo in four letters is another word.
	if got := closestTitles(t, database, "Wnde", 5); len(got) != 0 {
		t.Errorf("closest(Wnde) = %q, want nothing", got)
	}
	// The start of a word is enough.
	if got := closestTitles(t, database, "Wond", 5); !slices.Equal(got, []string{"Wonderwall"}) {
		t.Errorf("closest(Wond) = %q, want Wonderwall", got)
	}
}

func TestClosestTracksSkipsFillerWordsUnlessThereIsNothingElse(t *testing.T) {
	database, _ := fixtureDB(t)
	// "the" and "of" would match half the library; "Sea" is what was meant.
	got := closestTitles(t, database, "the Sea of Kunfaya", 5)
	if !slices.Equal(got, []string{"Beyond the Sea"}) {
		t.Errorf("closest = %q, want only Beyond the Sea", got)
	}
	// A query of nothing but filler words is still searched, for "The The".
	if got := closestTitles(t, database, "the", 5); len(got) == 0 {
		t.Error("a query of one filler word found nothing")
	}
}

func TestClosestTracksFindsNothingWhenNothingIsClose(t *testing.T) {
	database, _ := fixtureDB(t)
	for _, q := range []string{"Kun Faya Kun", "xyzzy", "", "   ", "a", "!!!"} {
		if got := closestTitles(t, database, q, 5); len(got) != 0 {
			t.Errorf("closest(%q) = %q, want nothing", q, got)
		}
	}
	empty, _ := openTestDB(t)
	if got, err := empty.ClosestTracks("anything at all", 5); err != nil || len(got) != 0 {
		t.Errorf("an empty library gives %v, %v", got, err)
	}
}

func TestClosestTracksStopsAtTheLimitAndSkipsMissingFiles(t *testing.T) {
	database, _ := openTestDB(t)
	var ids []int64
	for i := 0; i < 9; i++ {
		ids = append(ids, addTrack(t, database, fixtureTrack{title: fmt.Sprintf("Midnight %d", i), artist: "Band", album: "Night", year: 2000}))
	}
	if got := closestTitles(t, database, "Midnight Kun", 5); len(got) != 5 {
		t.Errorf("closest = %q, want 5", got)
	}
	if got := closestTitles(t, database, "Midnight Kun", 20); len(got) != 9 {
		t.Errorf("closest with room = %d, want all 9", len(got))
	}
	if err := database.MarkMissing(t.Context(), ids[:8], time.Now()); err != nil {
		t.Fatal(err)
	}
	if got := closestTitles(t, database, "Midnight Kun", 5); !slices.Equal(got, []string{"Midnight 8"}) {
		t.Errorf("closest = %q: tracks whose file is gone must not be offered", got)
	}
}

func TestClosestTracksLeavesPathsOutAndKeepsAlbumIDs(t *testing.T) {
	database, ids := fixtureDB(t)
	got, err := database.ClosestTracks("karma kun", 5)
	if err != nil || len(got) != 1 {
		t.Fatalf("ClosestTracks = %v, %v", got, err)
	}
	if got[0].ID != ids["Karma Police|Radiohead"] || got[0].Path != "" {
		t.Errorf("track = %+v: want its id and no path", got[0])
	}
	if got[0].AlbumID != ids["Karma Police|Radiohead"] {
		t.Errorf("album id = %d, want the first track of OK Computer, %d", got[0].AlbumID, ids["Karma Police|Radiohead"])
	}
}

func TestClosestTracksRefusesTextItCannotSearch(t *testing.T) {
	database, _ := fixtureDB(t)
	for name, text := range map[string]string{"NUL": "karma\x00", "bad UTF-8": "karma\xff\xfe"} {
		if _, err := database.ClosestTracks(text, 5); !errors.Is(err, ErrInvalidQuery) {
			t.Errorf("%s: err = %v, want ErrInvalidQuery", name, err)
		}
	}
	if _, err := database.ClosestTracks(strings.Repeat("kun ", 40), 5); err != nil {
		t.Errorf("a long query: %v", err)
	}
}
