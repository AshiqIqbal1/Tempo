package db

import (
	"slices"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

type seed struct {
	title, artist, album string
	year                 int
}

func seedLibrary(t *testing.T, database *DB, rows ...seed) []int64 {
	t.Helper()
	var ids []int64
	for i, r := range rows {
		nt := track("/music/" + r.artist + "/" + r.album + "/" + r.title + ".mp3")
		nt.Title, nt.Artist, nt.Album, nt.Year = r.title, r.artist, r.album, r.year
		nt.Path = "/music/" + string(rune('a'+i)) + "/" + r.title + ".mp3"
		id, _, err := database.InsertTrack(nt)
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	return ids
}

func titles(tracks []models.LibraryTrack) []string {
	var out []string
	for _, tr := range tracks {
		out = append(out, tr.Title)
	}
	return out
}

func fixtureLibrary(t *testing.T) (*DB, []int64) {
	database, _ := openTestDB(t)
	ids := seedLibrary(t, database,
		seed{"Airbag", "Radiohead", "OK Computer", 1997},
		seed{"Paranoid Android", "Radiohead", "OK Computer", 1997},
		seed{"Karma Police", "Radiohead", "OK Computer", 1997},
		seed{"Reckoner", "Radiohead", "In Rainbows", 2007},
		seed{"Get Lucky", "Daft Punk", "Random Access Memories", 2013},
		seed{"Smells Like Teen Spirit", "Nirvana", "Nevermind", 1991},
		seed{"100% Pure", "Percent Band", "Wildcards", 1999},
		seed{"Under_score", "Percent Band", "Wildcards", 1999},
	)
	return database, ids
}

func TestFindTracksFiltersCombineWithAnd(t *testing.T) {
	database, _ := fixtureLibrary(t)
	tests := []struct {
		name string
		f    TrackFilter
		want []string
	}{
		{"artist", TrackFilter{Artist: "radio", Sort: "title"}, []string{"Airbag", "Karma Police", "Paranoid Android", "Reckoner"}},
		{"album", TrackFilter{Album: "in rainbows"}, []string{"Reckoner"}},
		{"years", TrackFilter{YearMin: 1990, YearMax: 1999, Sort: "title"}, []string{"100% Pure", "Airbag", "Karma Police", "Paranoid Android", "Smells Like Teen Spirit", "Under_score"}},
		{"artist and years", TrackFilter{Artist: "Radiohead", YearMin: 2000}, []string{"Reckoner"}},
		{"every word must match", TrackFilter{Words: []string{"daft", "lucky"}}, []string{"Get Lucky"}},
		{"words can span title and artist", TrackFilter{Words: []string{"karma", "radiohead"}}, []string{"Karma Police"}},
		{"no match", TrackFilter{Words: []string{"nothing"}}, nil},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, total, err := database.FindTracks(tc.f)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(titles(got), tc.want) {
				t.Errorf("titles = %q, want %q", titles(got), tc.want)
			}
			if total != len(tc.want) {
				t.Errorf("total = %d, want %d", total, len(tc.want))
			}
		})
	}
}

func TestFindTracksLimitKeepsTheTotal(t *testing.T) {
	database, _ := fixtureLibrary(t)
	got, total, err := database.FindTracks(TrackFilter{Artist: "Radiohead", Limit: 2, Sort: "year_desc"})
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || total != 4 {
		t.Errorf("got %d rows of %d, want 2 of 4", len(got), total)
	}
	if got[0].Title != "Reckoner" {
		t.Errorf("year_desc starts with %q, want Reckoner", got[0].Title)
	}
}

func TestFindTracksWildcardsMatchLiterally(t *testing.T) {
	database, _ := fixtureLibrary(t)
	got, _, err := database.FindTracks(TrackFilter{Words: []string{"%"}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(titles(got), []string{"100% Pure"}) {
		t.Errorf("a percent sign matched %q", titles(got))
	}
	got, _, err = database.FindTracks(TrackFilter{Words: []string{"_"}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(titles(got), []string{"Under_score"}) {
		t.Errorf("an underscore matched %q", titles(got))
	}
}

func TestFindTracksHidesMissingTracks(t *testing.T) {
	database, ids := fixtureLibrary(t)
	if _, err := database.write.Exec("UPDATE tracks SET missing_since = 1 WHERE id = ?", ids[0]); err != nil {
		t.Fatal(err)
	}
	got, total, err := database.FindTracks(TrackFilter{Artist: "Radiohead"})
	if err != nil || total != 3 || slices.Contains(titles(got), "Airbag") {
		t.Errorf("missing track still found: %q, total %d, %v", titles(got), total, err)
	}
	byID, err := database.TracksByIDs(ids[:2])
	if err != nil || len(byID) != 1 || byID[0].Title != "Paranoid Android" {
		t.Errorf("TracksByIDs returned %+v, %v; want only the track that is still there", byID, err)
	}
}

func TestFindTracksReportsTheAlbumID(t *testing.T) {
	database, ids := fixtureLibrary(t)
	got, _, err := database.FindTracks(TrackFilter{Album: "OK Computer"})
	if err != nil {
		t.Fatal(err)
	}
	for _, tr := range got {
		if tr.AlbumID != ids[0] {
			t.Errorf("%s has album id %d, want %d (the first track of the album)", tr.Title, tr.AlbumID, ids[0])
		}
	}
}

func TestFindAlbumsGroupsByAlbumAndArtist(t *testing.T) {
	database, ids := fixtureLibrary(t)
	got, err := database.FindAlbums("rainbows", "", 5)
	if err != nil || len(got) != 1 || got[0].Album != "In Rainbows" || got[0].TrackCount != 1 || got[0].FirstTrackID != ids[3] {
		t.Fatalf("FindAlbums = %+v, %v", got, err)
	}
	got, err = database.FindAlbums("", "radiohead", 5)
	if err != nil || len(got) != 2 {
		t.Fatalf("FindAlbums by artist = %+v, %v; want 2 albums", got, err)
	}
}

func TestTracksByIDsKeepsOnlyKnownIDs(t *testing.T) {
	database, ids := fixtureLibrary(t)
	got, err := database.TracksByIDs([]int64{ids[4], 9999, ids[5]})
	if err != nil || len(got) != 2 {
		t.Fatalf("TracksByIDs = %+v, %v", got, err)
	}
	if got, err := database.TracksByIDs(nil); err != nil || len(got) != 0 {
		t.Errorf("TracksByIDs(nil) = %+v, %v", got, err)
	}
}

func TestFacetsAndCounts(t *testing.T) {
	database, _ := fixtureLibrary(t)
	artists, err := database.Facets("artist", 2)
	if err != nil || len(artists) != 2 || artists[0].Name != "Radiohead" || artists[0].Count != 4 {
		t.Fatalf("artist facets = %+v, %v", artists, err)
	}
	decades, err := database.Facets("decade", 10)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, f := range decades {
		names = append(names, f.Name)
	}
	if !slices.Equal(names, []string{"1990s", "2000s", "2010s"}) && !slices.Equal(names, []string{"1990s", "2010s", "2000s"}) {
		t.Errorf("decades = %q", names)
	}
	if decades[0].Name != "1990s" || decades[0].Count != 6 {
		t.Errorf("busiest decade = %+v, want 1990s with 6", decades[0])
	}
	if _, err := database.Facets("mood", 5); err == nil {
		t.Error("an unknown facet kind was accepted")
	}
	tracks, artistCount, albumCount, err := database.LibraryCounts()
	if err != nil || tracks != 8 || artistCount != 4 || albumCount != 5 {
		t.Errorf("LibraryCounts = %d tracks, %d artists, %d albums, %v; want 8, 4, 5", tracks, artistCount, albumCount, err)
	}
}

func TestAlbumTracksReturnsOneAlbumInOrder(t *testing.T) {
	database, ids := fixtureLibrary(t)
	got, err := database.AlbumTracks(ids[0], 100)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"Airbag", "Paranoid Android", "Karma Police"}; !slices.Equal(titles(got), want) {
		t.Errorf("AlbumTracks = %q, want %q", titles(got), want)
	}
	for _, tr := range got {
		if tr.AlbumID != ids[0] {
			t.Errorf("%s has album id %d, want %d", tr.Title, tr.AlbumID, ids[0])
		}
	}
	// Any track of the album names it, and the limit holds.
	if again, _ := database.AlbumTracks(ids[2], 2); len(again) != 2 {
		t.Errorf("AlbumTracks by another track of the album = %+v, want 2 (the limit)", again)
	}
	// An id that is not a track gives nothing.
	if none, err := database.AlbumTracks(9999, 100); err != nil || len(none) != 0 {
		t.Errorf("AlbumTracks(9999) = %+v, %v", none, err)
	}
}
