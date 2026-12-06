package db

import (
	"context"
	"slices"
	"testing"
	"time"
)

func voiceTitles(rows []NameRow) []string {
	var out []string
	for _, r := range rows {
		out = append(out, r.Title)
	}
	slices.Sort(out)
	return out
}

func TestNameMatchesFindsTracksWithEveryWord(t *testing.T) {
	database, _ := fixtureLibrary(t)
	tests := []struct {
		name string
		text string
		want []string
	}{
		{"a title", "get lucky", []string{"Get Lucky"}},
		{"case and spacing do not matter", "  GET   lucky ", []string{"Get Lucky"}},
		{"an artist finds its tracks", "radiohead", []string{"Airbag", "Karma Police", "Paranoid Android", "Reckoner"}},
		{"words may span the title and the artist", "karma radiohead", []string{"Karma Police"}},
		{"accents are ignored", "kärma", []string{"Karma Police"}},
		{"a word that is not there", "nothing", nil},
		{"a short word", "ok", []string{"Airbag", "Karma Police", "Paranoid Android"}}, // the album OK Computer
		{"nothing to look for", "   ", nil},
		{"text that cannot be searched", "bad\x00text", nil},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := database.NameMatches(tc.text, 100)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(voiceTitles(got), tc.want) {
				t.Errorf("NameMatches(%q) = %q, want %q", tc.text, voiceTitles(got), tc.want)
			}
		})
	}
}

func TestNameMatchesStopsAtTheLimit(t *testing.T) {
	database, _ := fixtureLibrary(t)
	got, err := database.NameMatches("radiohead", 2)
	if err != nil || len(got) != 2 {
		t.Fatalf("NameMatches(radiohead, 2) = %d rows, %v, want 2", len(got), err)
	}
}

func TestNameMatchesLeavesOutMissingTracks(t *testing.T) {
	database, ids := fixtureLibrary(t)
	if err := database.MarkMissing(context.Background(), ids[:1], time.Now()); err != nil { // Airbag
		t.Fatal(err)
	}
	got, err := database.NameMatches("airbag", 10)
	if err != nil || len(got) != 0 {
		t.Errorf("NameMatches(airbag) = %v, %v, want nothing: the file is missing", got, err)
	}
	rows, err := database.NameRows()
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range rows {
		if r.Title == "Airbag" {
			t.Errorf("NameRows lists a missing track: %+v", r)
		}
	}
}

func TestNameRowsListsEveryPresentTrackWithItsNames(t *testing.T) {
	database, ids := fixtureLibrary(t)
	rows, err := database.NameRows()
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != len(ids) {
		t.Fatalf("NameRows = %d rows, want %d", len(rows), len(ids))
	}
	if rows[0] != (NameRow{ID: ids[0], Title: "Airbag", Artist: "Radiohead", Album: "OK Computer"}) {
		t.Errorf("first row = %+v", rows[0])
	}
}

func TestNameStampChangesWhenTheLibraryDoes(t *testing.T) {
	database, ids := fixtureLibrary(t)
	first, err := database.NameStamp()
	if err != nil {
		t.Fatal(err)
	}
	again, _ := database.NameStamp()
	if again != first {
		t.Errorf("the stamp changed with nothing changed: %+v then %+v", first, again)
	}

	// A track added.
	nt := track("/music/new/New Song.mp3")
	if _, _, err := database.InsertTrack(nt); err != nil {
		t.Fatal(err)
	}
	added, _ := database.NameStamp()
	if added == first {
		t.Error("the stamp did not change when a track was added")
	}

	// A track gone.
	if err := database.MarkMissing(context.Background(), ids[:1], time.Now()); err != nil {
		t.Fatal(err)
	}
	gone, _ := database.NameStamp()
	if gone == added {
		t.Error("the stamp did not change when a track went missing")
	}

	// A track retagged by a scan keeps its id, and the count stays the same,
	// but its modification time moves.
	if _, err := database.write.Exec("UPDATE tracks SET mtime_ns = mtime_ns + 5000000000 WHERE id = ?", ids[1]); err != nil {
		t.Fatal(err)
	}
	retagged, _ := database.NameStamp()
	if retagged == gone {
		t.Error("the stamp did not change when a track's modification time did")
	}
}

func TestPlaylistNamesShowOwnedAndSharedPlaylists(t *testing.T) {
	database, ids := fixtureLibrary(t)
	now := time.Now()
	alice, err := database.CreateFirstAdmin("alice", "hash", now)
	if err != nil {
		t.Fatal(err)
	}
	bob, err := database.CreateUser("bob", "hash", "user", now)
	if err != nil {
		t.Fatal(err)
	}
	gym, _ := database.CreatePlaylist(alice.ID, "Gym")
	if _, err := database.CreatePlaylist(bob.ID, "Bob's secret"); err != nil {
		t.Fatal(err)
	}
	if err := database.AddTrackToPlaylist(gym, ids[0]); err != nil {
		t.Fatal(err)
	}
	// A scan fills a shared system playlist.
	sys := track("/music/sys/Shared.mp3")
	sys.Playlists = []string{"2021-2026"}
	if _, _, err := database.InsertTrack(sys); err != nil {
		t.Fatal(err)
	}

	got, err := database.PlaylistNames(alice.ID)
	if err != nil {
		t.Fatal(err)
	}
	type row struct {
		name   string
		owned  bool
		tracks int
	}
	var rows []row
	for _, p := range got {
		rows = append(rows, row{p.Name, p.Owned, p.Tracks})
	}
	want := []row{{"2021-2026", false, 1}, {"Gym", true, 1}}
	if !slices.Equal(rows, want) {
		t.Errorf("PlaylistNames(alice) = %+v, want %+v (never bob's playlist; a shared one is not owned)", rows, want)
	}
}
