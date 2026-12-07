package scanner

import (
	"os"
	"slices"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// found returns the titles that a search for text returns.
func found(t *testing.T, e *env, text string) []string {
	t.Helper()
	page, err := e.db.QueryTracks(db.Query{Text: text, Limit: 50})
	if err != nil {
		t.Fatalf("search %q: %v", text, err)
	}
	var titles []string
	for _, tr := range page.Items {
		titles = append(titles, tr.Title)
	}
	return titles
}

func indexedCount(e *env) int { return e.count("SELECT COUNT(*) FROM track_search") }

// Criterion: adding, changing and deleting a file through a scan updates the
// search index, and a file that returns is found again.
func TestScanKeepsTheSearchIndexInStep(t *testing.T) {
	e := newEnv(t)
	target := e.file("Quokka/One/01.mp3")
	other := e.file("Narwhal/Two/01.mp3")
	// ID3 text here is ISO-8859-1, so the accents are written as Latin-1 bytes.
	writeMP3(t, target, "Caf\xe9 M\xfcller", "Quokka", "One", "2019")
	writeMP3(t, other, "Walrus Anthem", "Narwhal", "Two", "2019")
	touch(t, target, 0)
	touch(t, other, 0)

	// Add: a first scan indexes both files, and accents do not matter.
	e.scan(Options{})
	if got := found(t, e, "cafe muller"); !slices.Equal(got, []string{"Café Müller"}) {
		t.Fatalf("after adding: search \"cafe muller\" = %v", got)
	}
	if got := found(t, e, "quokka"); !slices.Equal(got, []string{"Café Müller"}) {
		t.Fatalf("after adding: search quokka = %v", got)
	}
	if n := indexedCount(e); n != 2 {
		t.Fatalf("%d tracks indexed after adding two files, want 2", n)
	}

	// Change: new tags replace the old words in the index.
	original, err := os.ReadFile(target)
	if err != nil {
		t.Fatal(err)
	}
	testmedia.Write(t, target, testmedia.MP3{Title: "Zanzibar Dreams", Artist: "Platypus", Album: "One", Year: "2019", Cover: cover, Frames: 90})
	touch(t, target, time.Hour)
	e.scan(Options{})
	if got := found(t, e, "cafe muller"); len(got) != 0 {
		t.Errorf("after changing: the old title is still found: %v", got)
	}
	if got := found(t, e, "quokka"); len(got) != 0 {
		t.Errorf("after changing: the old artist is still found: %v", got)
	}
	if got := found(t, e, "zanzibar"); !slices.Equal(got, []string{"Zanzibar Dreams"}) {
		t.Errorf("after changing: search zanzibar = %v", got)
	}
	if got := found(t, e, "platipus"); !slices.Equal(got, []string{"Zanzibar Dreams"}) {
		t.Errorf("after changing: a typo of the new artist finds %v", got)
	}
	if n := indexedCount(e); n != 2 {
		t.Errorf("%d tracks indexed after a change, want 2", n)
	}

	// Remove: the scan marks the track missing, and it leaves the index.
	if err := os.Remove(target); err != nil {
		t.Fatal(err)
	}
	e.scan(Options{})
	if got := found(t, e, "zanzibar"); len(got) != 0 {
		t.Errorf("after deleting: the track is still found: %v", got)
	}
	if got := found(t, e, "walrus"); !slices.Equal(got, []string{"Walrus Anthem"}) {
		t.Errorf("after deleting: the other track is found as %v", got)
	}
	if n := indexedCount(e); n != 1 {
		t.Errorf("%d tracks indexed after a delete, want 1", n)
	}

	// The file comes back as it was before the change, and is found again.
	if err := os.WriteFile(target, original, 0o644); err != nil {
		t.Fatal(err)
	}
	touch(t, target, 2*time.Hour)
	e.scan(Options{})
	if got := found(t, e, "cafe muller"); !slices.Equal(got, []string{"Café Müller"}) {
		t.Errorf("after the file returned: search \"cafe muller\" = %v", got)
	}
	if got := found(t, e, "zanzibar"); len(got) != 0 {
		t.Errorf("after the file returned: the tags of the deleted version are found: %v", got)
	}
	if n := indexedCount(e); n != 2 {
		t.Errorf("%d tracks indexed after the file returned, want 2", n)
	}
	if got := e.integrity(); got != "ok" {
		t.Errorf("integrity_check = %q", got)
	}
}

// A second scan that finds nothing new does not touch the index.
func TestRescanLeavesTheSearchIndexAlone(t *testing.T) {
	e := newEnv(t)
	for i, title := range []string{"Alpha Song", "Beta Song", "Gamma Song"} {
		p := e.file("A/One/0" + string(rune('1'+i)) + ".mp3")
		writeMP3(t, p, title, "Greek", "One", "2020")
		touch(t, p, 0)
	}
	e.scan(Options{})
	before := found(t, e, "song")
	e.scan(Options{})
	if after := found(t, e, "song"); !slices.Equal(before, after) || len(after) != 3 || indexedCount(e) != 3 {
		t.Errorf("results %v then %v, %d indexed; want the same three", before, after, indexedCount(e))
	}
}
