package db

import (
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func TestArtistKeyIgnoresCaseAndSpacing(t *testing.T) {
	if ArtistKey("  Sid   Sriram ") != ArtistKey("sid sriram") {
		t.Errorf("keys differ: %q and %q", ArtistKey("  Sid   Sriram "), ArtistKey("sid sriram"))
	}
	if ArtistKey("Beyoncé") == ArtistKey("Beyonce") {
		t.Error("the key keeps accents: two spellings are two artists until the matcher says otherwise")
	}
}

func TestArtistPhotosAreOffByDefaultAndTheChoiceIsKept(t *testing.T) {
	d := newTestDB(t)
	on, err := d.ArtistPhotosEnabled()
	if err != nil || on {
		t.Fatalf("ArtistPhotosEnabled on a new database = %v, %v, want false", on, err)
	}
	if err := d.SetArtistPhotosEnabled(true); err != nil {
		t.Fatal(err)
	}
	if on, _ := d.ArtistPhotosEnabled(); !on {
		t.Error("the setting was not saved")
	}
	if err := d.SetArtistPhotosEnabled(false); err != nil {
		t.Fatal(err)
	}
	if on, _ := d.ArtistPhotosEnabled(); on {
		t.Error("the setting was not turned off again")
	}
}

func TestArtistPhotoTargetsAreTheArtistsTheAppLists(t *testing.T) {
	d := newTestDB(t)
	// Tags that hold several names count under the lead artist alone.
	addTracks(t, d, "Armaan Malik / Amaal Mallik", 3)
	addTracks(t, d, "Armaan Malik feat. Someone", 3)
	addTracks(t, d, "armaan malik", 1)
	addTracks(t, d, "Little Feat", 5)
	addTracks(t, d, "Few", 2)

	targets, err := d.ArtistPhotoTargets(5)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]int{}
	for _, a := range targets {
		got[a.Artist] = a.TrackCount
	}
	want := map[string]int{"Armaan Malik": 6, "Little Feat": 5}
	if len(got) != len(want) {
		t.Fatalf("targets = %v, want %v", got, want)
	}
	for name, n := range want {
		if got[name] != n {
			t.Errorf("targets = %v, want %v", got, want)
		}
	}
	// The second spelling is a separate artist with one track, below the bar.
	if _, ok := got["armaan malik"]; ok {
		t.Error("an artist with one track was a target")
	}
	// A name that is only a second name in a tag is never looked up.
	if _, ok := got["Amaal Mallik"]; ok {
		t.Error("the second name of a joined tag was a target")
	}
	if targets[0].Artist > targets[1].Artist {
		t.Errorf("targets are not sorted by name: %v", targets)
	}
}

func TestArtistPhotoRecordsAreSavedAndReplaced(t *testing.T) {
	d := newTestDB(t)
	at := time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)
	hash := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

	if err := d.SaveArtistPhoto(models.ArtistPhoto{Key: "adele", Name: "Adele", Hash: hash, SourceID: "75798", CheckedAt: at}); err != nil {
		t.Fatal(err)
	}
	if err := d.SaveArtistPhoto(models.ArtistPhoto{Key: "nobody", Name: "Nobody", CheckedAt: at}); err != nil {
		t.Fatal(err)
	}
	records, err := d.ArtistPhotoRecords()
	if err != nil {
		t.Fatal(err)
	}
	if len(records) != 2 {
		t.Fatalf("records = %+v, want 2", records)
	}
	if r := records["adele"]; r.Hash != hash || r.SourceID != "75798" || !r.CheckedAt.Equal(at) || r.Name != "Adele" {
		t.Errorf("adele = %+v", r)
	}
	if r := records["nobody"]; r.Hash != "" || !r.CheckedAt.Equal(at) {
		t.Errorf("nobody = %+v, want a record with no photo", r)
	}

	// A later check replaces the record.
	later := at.Add(24 * time.Hour)
	if err := d.SaveArtistPhoto(models.ArtistPhoto{Key: "nobody", Name: "Nobody", Hash: hash, CheckedAt: later}); err != nil {
		t.Fatal(err)
	}
	records, _ = d.ArtistPhotoRecords()
	if len(records) != 2 || records["nobody"].Hash != hash || !records["nobody"].CheckedAt.Equal(later) {
		t.Errorf("records after the replacement = %+v", records)
	}
}

func TestArtistListsCarryThePhotoOfEachArtistThatHasOne(t *testing.T) {
	d := newTestDB(t)
	addTracks(t, d, "Adele", 5)
	addTracks(t, d, "adele", 1) // another spelling of the same artist
	addTracks(t, d, "Nobody", 5)
	addTracks(t, d, "Missed", 5)
	hash := "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	at := time.Now()
	if err := d.SaveArtistPhoto(models.ArtistPhoto{Key: ArtistKey("Adele"), Name: "Adele", Hash: hash, CheckedAt: at}); err != nil {
		t.Fatal(err)
	}
	// A check that found nothing adds no photo.
	if err := d.SaveArtistPhoto(models.ArtistPhoto{Key: ArtistKey("Missed"), Name: "Missed", CheckedAt: at}); err != nil {
		t.Fatal(err)
	}

	photoOf := func(artists []models.ArtistGroup) map[string]string {
		m := map[string]string{}
		for _, a := range artists {
			m[a.Artist] = a.PhotoHash
		}
		return m
	}

	all, err := d.GetArtists()
	if err != nil {
		t.Fatal(err)
	}
	if got := photoOf(all); got["Adele"] != hash || got["Nobody"] != "" || got["Missed"] != "" {
		t.Errorf("GetArtists photos = %v", got)
	}

	page, err := d.ListArtists("", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	got := photoOf(page.Items)
	if got["Adele"] != hash || got["adele"] != hash || got["Nobody"] != "" || got["Missed"] != "" {
		t.Errorf("ListArtists photos = %v: every spelling of an artist shares its photo", got)
	}
}

func TestMigrationElevenAddsThePhotoTableNextToTheSettingsOfTen(t *testing.T) {
	d := newTestDB(t)
	for _, table := range []string{"settings", "artist_photos"} {
		var n int
		if err := d.read.QueryRow("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?", table).Scan(&n); err != nil || n != 1 {
			t.Errorf("table %s: count %d, err %v, want it created", table, n, err)
		}
	}
	if latestVersion() < 11 {
		t.Errorf("latestVersion = %d, want at least 11", latestVersion())
	}
}
