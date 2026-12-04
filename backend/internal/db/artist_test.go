package db

import (
	"fmt"
	"path/filepath"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func TestPrimaryArtist(t *testing.T) {
	cases := map[string]string{
		"Björk":                 "Björk",
		"Björk / Guest":         "Björk",
		"Björk/Guest":           "Björk",
		"A feat. B":             "A",
		"A Feat. B":             "A",
		"A ft. B":               "A",
		"A featuring B":         "A",
		"  A  /  B  ":           "A",
		"A / B / C":             "A",
		"Sigur Rós feat. X":     "Sigur Rós",
		"Beyoncé":               "Beyoncé",
		"坂本龍一 / Guest":          "坂本龍一",
		"Feather":               "Feather",
		"/ Odd":                 "/ Odd",
		"":                      "",
		"Little Feat":           "Little Feat",
		"Little Feat & Friends": "Little Feat & Friends",
		"Little Feat / Guest":   "Little Feat",
		"Little Feat Guest":     "Little Feat Guest",
		"Band Ft Knox":          "Band Ft Knox",
		"A FT. B":               "A",
		"A Featuring B":         "A",
	}
	for in, want := range cases {
		if got := PrimaryArtist(in); got != want {
			t.Errorf("PrimaryArtist(%q) = %q, want %q", in, got, want)
		}
	}
}

func newTestDB(t *testing.T) *DB {
	t.Helper()
	d, err := New(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	return d
}

func addTracks(t *testing.T, d *DB, artist string, n int) {
	t.Helper()
	for i := 0; i < n; i++ {
		_, _, err := d.InsertTrack(NewTrack{Track: models.Track{
			Title: fmt.Sprintf("t%d", i), Artist: artist, Album: "al",
			Path: fmt.Sprintf("/m/%s/%d.mp3", artist, i),
		}})
		if err != nil {
			t.Fatal(err)
		}
	}
}

func TestListedArtistOpensItsTracks(t *testing.T) {
	for _, tags := range [][]string{
		{"A / B", "A/B", "A feat. B", "A ft. B", "A featuring B", "A"},
		{"Little Feat / Guest", "Little Feat"},
		{"Björk / Guest", "Björk"},
		{"坂本龍一 / Guest", "坂本龍一"},
	} {
		d := newTestDB(t)
		total := 0
		for _, tag := range tags {
			addTracks(t, d, tag, 3)
			total += 3
		}
		primary := PrimaryArtist(tags[0])
		artists, err := d.GetArtists()
		if err != nil {
			t.Fatal(err)
		}
		if len(artists) != 1 || artists[0].Artist != primary || artists[0].TrackCount != total {
			t.Fatalf("GetArtists = %+v, want one %q with %d tracks", artists, primary, total)
		}
		tracks, err := d.GetTracksByArtist(artists[0].Artist)
		if err != nil {
			t.Fatal(err)
		}
		if len(tracks) != total {
			t.Errorf("GetTracksByArtist(%q) = %d tracks, want %d", primary, len(tracks), total)
		}
	}
}

func TestBandNamedFeatIsNotSplit(t *testing.T) {
	d := newTestDB(t)
	addTracks(t, d, "Little Feat", 5)
	addTracks(t, d, "Little Feat & Friends", 5)
	artists, err := d.GetArtists()
	if err != nil {
		t.Fatal(err)
	}
	if len(artists) != 2 || artists[0].Artist != "Little Feat" || artists[1].Artist != "Little Feat & Friends" {
		t.Fatalf("GetArtists = %+v, want Little Feat and Little Feat & Friends", artists)
	}
	for _, a := range artists {
		tracks, err := d.GetTracksByArtist(a.Artist)
		if err != nil {
			t.Fatal(err)
		}
		if len(tracks) != 5 {
			t.Errorf("GetTracksByArtist(%q) = %d tracks, want 5", a.Artist, len(tracks))
		}
	}
}

func TestArtistsBelowMinimumStayHidden(t *testing.T) {
	d := newTestDB(t)
	addTracks(t, d, "Few / Guest", 4)
	addTracks(t, d, "Many", 5)
	artists, err := d.GetArtists()
	if err != nil {
		t.Fatal(err)
	}
	if len(artists) != 1 || artists[0].Artist != "Many" {
		t.Fatalf("GetArtists = %+v, want only Many", artists)
	}
}

func TestGetTracksByArtistDoesNotMatchPrefixes(t *testing.T) {
	d := newTestDB(t)
	addTracks(t, d, "Ann", 1)
	addTracks(t, d, "Anna / X", 1)
	addTracks(t, d, "Ann feat. Y", 1)
	tracks, err := d.GetTracksByArtist("Ann")
	if err != nil {
		t.Fatal(err)
	}
	if len(tracks) != 2 {
		t.Fatalf("got %d tracks, want 2 (Ann, Ann feat. Y)", len(tracks))
	}
	none, err := d.GetTracksByArtist("Nobody")
	if err != nil || len(none) != 0 {
		t.Fatalf("unknown artist: %v %v", none, err)
	}
}
