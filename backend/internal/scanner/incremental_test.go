package scanner

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// A2: a rescan with no file changes performs zero tag reads.
func TestUnchangedRescanReadsNoTags(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 8; i++ {
		writeMP3(t, e.file(fmt.Sprintf("Artist/Album/%02d.mp3", i)), fmt.Sprintf("Song %d", i), "Artist", "Album", "2019")
	}
	if err := os.WriteFile(e.file("Artist/Album/cover.jpg"), []byte("not audio"), 0o644); err != nil {
		t.Fatal(err)
	}
	reader := newCountingReader()

	cold := e.scan(Options{Reader: reader})
	if reader.reads() != 8 || cold.Added != 8 || cold.Seen != 8 {
		t.Fatalf("cold scan: %d reads, summary %+v, want 8 reads and 8 files added (non-audio files are ignored)", reader.reads(), cold)
	}

	reader.reset()
	warm := e.scan(Options{Reader: reader})
	if reader.reads() != 0 {
		t.Errorf("unchanged rescan read tags of %d files, want 0: %v", reader.reads(), reader.readPaths())
	}
	if warm.Unchanged != 8 || warm.Seen != 8 || warm.Added+warm.Updated+warm.Restored+warm.Missing+warm.Unreadable != 0 {
		t.Errorf("unchanged rescan summary = %+v, want 8 seen and 8 unchanged, nothing else", warm)
	}
}

// A2: a fully scanned library of about 3,000 files rescans in at most 2 s, with
// zero tag reads (the assessment fixture took 72 s).
func TestUnchangedRescanOfALargeLibraryIsFast(t *testing.T) {
	if testing.Short() {
		t.Skip("writes 3,000 files")
	}
	e := newEnv(t)
	for i := 0; i < 3000; i++ {
		testmedia.Write(t, e.file(fmt.Sprintf("Artist %02d/Album %03d/%02d.mp3", i/100, i/10, i%10)),
			testmedia.MP3{Title: fmt.Sprintf("Song %d", i), Artist: "A", Album: "B", Year: "2020", Cover: cover, Frames: 4})
	}
	reader := newCountingReader()
	e.scan(Options{Reader: reader})
	if reader.reads() != 3000 {
		t.Fatalf("cold scan read %d files, want 3000", reader.reads())
	}

	reader.reset()
	begin := time.Now()
	sum := e.scan(Options{Reader: reader})
	took := time.Since(begin)
	if reader.reads() != 0 {
		t.Errorf("unchanged rescan read %d files, want 0", reader.reads())
	}
	if sum.Unchanged != 3000 {
		t.Errorf("summary = %+v, want 3000 unchanged", sum)
	}
	if took > 2*time.Second {
		t.Errorf("unchanged rescan of 3000 files took %v, want at most 2s", took)
	}
	t.Logf("unchanged rescan of 3000 files: %v", took)
}

// A2: the scan never spawns ffprobe. Durations come from taglib.
func TestColdScanSpawnsNoFFprobe(t *testing.T) {
	logPath := fakeFFprobe(t)
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "One", "A", "One", "2020")
	testmedia.Write(t, e.file("A/One/02.mp3"), testmedia.MP3{Title: "Two", Artist: "A", Album: "One", Frames: 160, Cover: cover})

	e.scan(Options{})

	if b, err := os.ReadFile(logPath); err == nil {
		t.Errorf("ffprobe was run: %q", b)
	} else if !errors.Is(err, fs.ErrNotExist) {
		t.Fatal(err)
	}
	for title, want := range map[string]float64{"One": 1, "Two": 4} {
		var d float64
		if err := e.conn.QueryRow("SELECT duration FROM tracks WHERE title = ?", title).Scan(&d); err != nil {
			t.Fatal(err)
		}
		if d != want {
			t.Errorf("duration of %s = %v, want %v (taglib reports whole seconds, not ffprobe's 2.5)", title, d, want)
		}
	}
}

// A2: reading is spread over a pool of workers (a cold scan is dominated by
// decoding covers), while one goroutine writes.
func TestColdScanReadsFilesInParallel(t *testing.T) {
	e := newEnv(t)
	const files = 160
	for i := 0; i < files; i++ {
		writeMP3(t, e.file(fmt.Sprintf("A/B/%03d.mp3", i)), fmt.Sprintf("S%d", i), "A", "B", "2020")
	}
	// Each read sleeps, so the reads overlap whenever the scanner runs them in
	// parallel. Counting the reads in flight checks that without a wall-clock
	// threshold, which is too noisy on a shared CI runner.
	reader := newCountingReader()
	var inFlight, peak atomic.Int32
	reader.before = func(string) {
		n := inFlight.Add(1)
		defer inFlight.Add(-1)
		for {
			p := peak.Load()
			if n <= p || peak.CompareAndSwap(p, n) {
				break
			}
		}
		time.Sleep(25 * time.Millisecond)
	}

	e.scan(Options{Reader: reader, Workers: 8})

	// A single worker never has more than one read in flight.
	if got := peak.Load(); got < 4 {
		t.Errorf("at most %d of %d slow files were read at once with 8 workers, want at least 4 in parallel", got, files)
	}
	if n := e.count("SELECT COUNT(*) FROM tracks"); n != files {
		t.Errorf("%d tracks stored, want %d", n, files)
	}
}

// A2: edited tags reach the database. The track keeps its id.
func TestEditedFileIsUpdatedInPlace(t *testing.T) {
	for _, tc := range []struct {
		name string
		edit func(t *testing.T, path string)
	}{
		{"size changes", func(t *testing.T, path string) {
			testmedia.Write(t, path, testmedia.MP3{Title: "A much longer new title", Artist: "New Artist", Album: "New Album", Year: "2022", Cover: testmedia.Cover(1), Frames: 120})
			touch(t, path, time.Hour)
		}},
		{"only mtime changes", func(t *testing.T, path string) {
			// Same length of every tag and of the audio, so the size is unchanged.
			testmedia.Write(t, path, testmedia.MP3{Title: "New title", Artist: "New Artist", Album: "New Album", Year: "2022", Cover: testmedia.Cover(0), Frames: 40})
			touch(t, path, time.Hour)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			target := e.file("A/One/01.mp3")
			other := e.file("A/One/02.mp3")
			testmedia.Write(t, target, testmedia.MP3{Title: "Old title", Artist: "Old Artist", Album: "Old Album", Year: "2019", Cover: testmedia.Cover(0), Frames: 40})
			writeMP3(t, other, "Other", "A", "One", "2019")
			touch(t, target, 0)
			touch(t, other, 0)
			e.scan(Options{})
			ids := e.trackIDs()
			var sizeBefore int64
			if err := e.conn.QueryRow("SELECT size FROM tracks WHERE path = ?", target).Scan(&sizeBefore); err != nil {
				t.Fatal(err)
			}

			tc.edit(t, target)
			if st, err := os.Stat(target); err != nil {
				t.Fatal(err)
			} else if tc.name == "only mtime changes" && st.Size() != sizeBefore {
				t.Fatalf("test setup: size changed from %d to %d", sizeBefore, st.Size())
			}
			reader := newCountingReader()
			sum := e.scan(Options{Reader: reader})

			if got := reader.readPaths(); len(got) != 1 || got[0] != target {
				t.Errorf("rescan read %v, want only the edited file", got)
			}
			if sum.Updated != 1 || sum.Unchanged != 1 || sum.Added != 0 {
				t.Errorf("summary = %+v, want 1 updated and 1 unchanged", sum)
			}
			if after := e.trackIDs(); after[target] != ids[target] || len(after) != 2 {
				t.Errorf("ids after the edit = %v, want the same two as %v", after, ids)
			}
			var title, artist, album string
			var year int
			var duration float64
			if err := e.conn.QueryRow("SELECT title, artist, album, year, duration FROM tracks WHERE id = ?", ids[target]).Scan(&title, &artist, &album, &year, &duration); err != nil {
				t.Fatal(err)
			}
			wantTitle := "New title"
			wantDuration := 1.0
			if tc.name == "size changes" {
				wantTitle, wantDuration = "A much longer new title", 3
			}
			if title != wantTitle || artist != "New Artist" || album != "New Album" || year != 2022 || duration != wantDuration {
				t.Errorf("track = %q / %q / %q / %d / %v, want %q / New Artist / New Album / 2022 / %v", title, artist, album, year, duration, wantTitle, wantDuration)
			}
			// The year moved into the auto playlist range, but only a newly added
			// track joins an auto playlist, so an edit leaves the playlist alone.
			if got := playlistTitles(t, e.conn, "2021-2026"); len(got) != 0 {
				t.Errorf("2021-2026 = %v, want no entry: an edit does not join an auto playlist", got)
			}
			if tc.name == "size changes" {
				var data []byte
				if err := e.conn.QueryRow("SELECT a.full FROM tracks t JOIN artwork a ON a.hash = t.art_hash WHERE t.id = ?", ids[target]).Scan(&data); err != nil {
					t.Fatal(err)
				}
				if string(data) != string(testmedia.Cover(1)) {
					t.Error("the cover was not replaced by the one now in the file")
				}
			}
		})
	}
}

func TestRemovingTheCoverFromAFileRemovesItFromTheDatabase(t *testing.T) {
	e := newEnv(t)
	target := e.file("A/One/01.mp3")
	writeMP3(t, target, "One", "A", "One", "2019")
	touch(t, target, 0)
	e.scan(Options{})
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL"); n != 1 {
		t.Fatalf("%d covers after the first scan, want 1", n)
	}

	testmedia.Write(t, target, testmedia.MP3{Title: "One", Artist: "A", Album: "One", Year: "2019"})
	touch(t, target, time.Hour)
	e.scan(Options{})
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL"); n != 0 {
		t.Errorf("%d tracks still have a cover after it was removed from the file", n)
	}
	if n := e.count("SELECT COUNT(*) FROM artwork"); n != 0 {
		t.Errorf("%d stored images remain although no track uses them", n)
	}
}

// A2 with OQ9: a deleted file's track is marked missing, hidden from lists and
// search, and keeps its playlist entries. When the file returns to the same
// path the track is restored with the same id.
func TestDeletedFileIsMarkedMissingAndRestored(t *testing.T) {
	e := newEnv(t)
	gone := e.file("A/One/01.mp3")
	stay := e.file("A/One/02.mp3")
	writeMP3(t, gone, "Gone Song", "A", "One", "2022")
	writeMP3(t, stay, "Stay Song", "A", "One", "2022")
	e.scan(Options{})
	ids := e.trackIDs()
	entries := e.count("SELECT COUNT(*) FROM playlist_tracks")
	if entries != 2 {
		t.Fatalf("%d playlist entries after the first scan, want 2", entries)
	}
	original, err := os.ReadFile(gone)
	if err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(gone)
	if err != nil {
		t.Fatal(err)
	}

	if err := os.Remove(gone); err != nil {
		t.Fatal(err)
	}
	reader := newCountingReader()
	sum := e.scan(Options{Reader: reader})
	if sum.Missing != 1 || sum.Unchanged != 1 || reader.reads() != 0 {
		t.Errorf("summary = %+v with %d reads, want 1 missing, 1 unchanged and no reads", sum, reader.reads())
	}
	if tracks, _ := e.db.GetTracks(100, 0); len(tracks) != 1 || tracks[0].Title != "Stay Song" {
		t.Errorf("tracks after the delete = %+v, want only Stay Song", tracks)
	}
	if found, _ := e.db.SearchTracks("Gone", 10); len(found) != 0 {
		t.Errorf("search found the deleted track: %+v", found)
	}
	if n := e.count("SELECT COUNT(*) FROM playlist_tracks"); n != entries {
		t.Errorf("%d playlist entries after the delete, want all %d kept", n, entries)
	}
	if after := e.trackIDs(); after[gone] != ids[gone] {
		t.Errorf("the missing track's row changed id from %d to %d", ids[gone], after[gone])
	}
	// A second scan does not report the same track as newly missing.
	if again := e.scan(Options{Reader: reader}); again.Missing != 0 {
		t.Errorf("second scan summary = %+v, want no newly missing tracks", again)
	}

	// The file comes back with a new modification time: it is read again.
	writeMP3(t, gone, "Gone Song", "A", "One", "2022")
	touch(t, gone, 2*time.Hour)
	reader.reset()
	sum = e.scan(Options{Reader: reader})
	if sum.Restored != 1 || reader.reads() != 1 {
		t.Errorf("summary = %+v with %d reads, want 1 restored via 1 read", sum, reader.reads())
	}
	if after := e.trackIDs(); after[gone] != ids[gone] || len(after) != 2 {
		t.Errorf("ids after the file returned = %v, want %v", after, ids)
	}
	if tracks, _ := e.db.GetTracks(100, 0); len(tracks) != 2 {
		t.Errorf("%d tracks listed after the file returned, want 2", len(tracks))
	}
	if got := playlistTitles(t, e.conn, "2021-2026"); !equal(got, []string{"Gone Song", "Stay Song"}) {
		t.Errorf("2021-2026 after the file returned = %v, want both tracks", got)
	}

	// Gone again, then restored byte for byte with its old mtime: no read needed.
	if err := os.Remove(gone); err != nil {
		t.Fatal(err)
	}
	e.scan(Options{Reader: reader})
	if err := os.WriteFile(gone, original, 0o644); err != nil {
		t.Fatal(err)
	}
	touch(t, gone, 2*time.Hour)
	if st2, _ := os.Stat(gone); st2.Size() != st.Size() {
		t.Fatalf("test setup: restored file has size %d, want %d", st2.Size(), st.Size())
	}
	reader.reset()
	sum = e.scan(Options{Reader: reader})
	if sum.Restored != 1 || reader.reads() != 0 {
		t.Errorf("summary = %+v with %d reads, want 1 restored without reading the file", sum, reader.reads())
	}
	if tracks, _ := e.db.GetTracks(100, 0); len(tracks) != 2 {
		t.Errorf("%d tracks listed after the file returned unchanged, want 2", len(tracks))
	}
}

// OQ9: files that move are not matched. The old path goes missing and keeps its
// playlist entries (hidden); the new path is a new track.
func TestMovedFileIsANewTrackAndLeavesTheOldEntryHidden(t *testing.T) {
	e := newEnv(t)
	old := e.file("A/One/01.mp3")
	writeMP3(t, old, "Moving Song", "A", "One", "2022")
	e.scan(Options{})
	ids := e.trackIDs()
	if err := os.MkdirAll(e.file("B"), 0o755); err != nil {
		t.Fatal(err)
	}
	moved := e.file("B/01.mp3")
	if err := os.Rename(old, moved); err != nil {
		t.Fatal(err)
	}

	sum := e.scan(Options{})
	if sum.Added != 1 || sum.Missing != 1 {
		t.Errorf("summary = %+v, want 1 added and 1 missing", sum)
	}
	after := e.trackIDs()
	if after[old] != ids[old] || after[moved] == 0 || after[moved] == ids[old] {
		t.Errorf("ids = %v, want the old path kept as %d and the new path a new id", after, ids[old])
	}
	if tracks, _ := e.db.GetTracks(10, 0); len(tracks) != 1 || tracks[0].Path != moved {
		t.Errorf("visible tracks = %+v, want only the moved file", tracks)
	}
}

func assertNothingMissing(t *testing.T, e *env, want int) {
	t.Helper()
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE missing_since IS NOT NULL"); n != 0 {
		t.Errorf("%d tracks were marked missing, want none", n)
	}
	if tracks, _ := e.db.GetTracks(1000, 0); len(tracks) != want {
		t.Errorf("%d tracks visible, want %d", len(tracks), want)
	}
}

// A2 safety guards: when the music folder does not exist, cannot be read, or
// has no audio while the library has tracks, nothing is marked missing, the scan
// fails, and the error names the path and the operating system error.
func TestUnavailableMusicFolderMarksNothingMissing(t *testing.T) {
	setup := func(t *testing.T) *env {
		e := newEnv(t)
		for i := 0; i < 4; i++ {
			writeMP3(t, e.file(fmt.Sprintf("A/One/%02d.mp3", i)), fmt.Sprintf("S%d", i), "A", "One", "2020")
		}
		e.scan(Options{})
		return e
	}
	run := func(t *testing.T, e *env) error {
		t.Helper()
		sum, err := Scan(context.Background(), e.music, e.db, Options{})
		if err == nil {
			t.Fatalf("scan succeeded (%+v), want an error", sum)
		}
		if sum.Missing != 0 {
			t.Errorf("summary = %+v, want no missing tracks", sum)
		}
		if !strings.Contains(err.Error(), e.music) {
			t.Errorf("error %q does not name the folder %s", err, e.music)
		}
		return err
	}

	t.Run("does not exist", func(t *testing.T) {
		e := setup(t)
		if err := os.RemoveAll(e.music); err != nil {
			t.Fatal(err)
		}
		err := run(t, e)
		if !errors.Is(err, fs.ErrNotExist) || !strings.Contains(err.Error(), "no such file or directory") {
			t.Errorf("error %q does not carry the operating system error", err)
		}
		assertNothingMissing(t, e, 4)
	})
	t.Run("is not a directory", func(t *testing.T) {
		e := setup(t)
		if err := os.RemoveAll(e.music); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(e.music, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		run(t, e)
		assertNothingMissing(t, e, 4)
	})
	t.Run("cannot be read", func(t *testing.T) {
		if runtime.GOOS == "windows" || os.Getuid() == 0 {
			t.Skip("needs permissions that bind the current user")
		}
		e := setup(t)
		if err := os.Chmod(e.music, 0); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(e.music, 0o755)
		err := run(t, e)
		if !errors.Is(err, fs.ErrPermission) || !strings.Contains(err.Error(), "permission denied") {
			t.Errorf("error %q does not carry the operating system error", err)
		}
		os.Chmod(e.music, 0o755)
		assertNothingMissing(t, e, 4)
	})
	t.Run("has no audio files", func(t *testing.T) {
		e := setup(t)
		if err := os.RemoveAll(e.music); err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(e.file("Empty/Album"), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(e.file("notes.txt"), []byte("hi"), 0o644); err != nil {
			t.Fatal(err)
		}
		err := run(t, e)
		if !strings.Contains(err.Error(), "no audio files") || !strings.Contains(err.Error(), "lists 4 tracks") {
			t.Errorf("error %q should say the folder has no audio files while the library lists 4 tracks", err)
		}
		assertNothingMissing(t, e, 4)
	})
	t.Run("an empty folder is fine for an empty library", func(t *testing.T) {
		e := newEnv(t)
		sum, err := Scan(context.Background(), e.music, e.db, Options{})
		if err != nil || sum.Seen != 0 {
			t.Errorf("scan of an empty folder and library = %+v, %v, want success", sum, err)
		}
	})
	t.Run("every audio file was removed", func(t *testing.T) {
		e := setup(t)
		for i := 0; i < 4; i++ {
			if err := os.Remove(e.file(fmt.Sprintf("A/One/%02d.mp3", i))); err != nil {
				t.Fatal(err)
			}
		}
		run(t, e)
		assertNothingMissing(t, e, 4)
	})
}

// A2: tracks under a folder the scan could not read are not marked missing,
// while deletions elsewhere are still detected.
func TestUnreadableSubfolderKeepsItsTracks(t *testing.T) {
	if runtime.GOOS == "windows" || os.Getuid() == 0 {
		t.Skip("needs permissions that bind the current user")
	}
	e := newEnv(t)
	writeMP3(t, e.file("Locked/One/01.mp3"), "Locked 1", "L", "One", "2020")
	writeMP3(t, e.file("Open/Two/01.mp3"), "Open 1", "O", "Two", "2020")
	writeMP3(t, e.file("Open/Two/02.mp3"), "Open 2", "O", "Two", "2020")
	e.scan(Options{})

	if err := os.Chmod(e.file("Locked"), 0); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(e.file("Locked"), 0o755)
	if err := os.Remove(e.file("Open/Two/02.mp3")); err != nil {
		t.Fatal(err)
	}
	sum, err := Scan(context.Background(), e.music, e.db, Options{})
	if err != nil {
		t.Fatalf("scan: %v", err)
	}
	if sum.Missing != 1 {
		t.Errorf("summary = %+v, want exactly the deleted file missing", sum)
	}
	titles := map[string]bool{}
	tracks, _ := e.db.GetTracks(100, 0)
	for _, tr := range tracks {
		titles[tr.Title] = true
	}
	if !titles["Locked 1"] || !titles["Open 1"] || titles["Open 2"] {
		t.Errorf("visible tracks = %v, want Locked 1 and Open 1", titles)
	}
}

// A2: garbage and zero-length files with audio extensions are not stored and
// are counted as unreadable.
func TestGarbageAndEmptyFilesAreCountedAsUnreadable(t *testing.T) {
	e := newEnv(t)
	writeMP3(t, e.file("Good/Album/01.mp3"), "Good", "G", "Album", "2020")
	garbage := make([]byte, 5000)
	for i := range garbage {
		garbage[i] = byte(i*131 + 7)
	}
	if err := os.MkdirAll(e.file("Bad"), 0o755); err != nil {
		t.Fatal(err)
	}
	bad := []string{"a.mp3", "b.flac", "c.m4a", "d.m4b", "e.ogg", "f.opus", "g.MP3"}
	for _, name := range bad {
		if err := os.WriteFile(e.file("Bad/"+name), garbage, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"empty.mp3", "empty.flac", "empty.m4a", "empty.ogg"} {
		if err := os.WriteFile(e.file("Bad/"+name), nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want := len(bad) + 4

	sum := e.scan(Options{})
	if sum.Unreadable != want || sum.Added != 1 || sum.Seen != want+1 {
		t.Errorf("summary = %+v, want %d unreadable, 1 added, %d seen", sum, want, want+1)
	}
	if ids := e.trackIDs(); len(ids) != 1 {
		t.Errorf("stored %v, want only the good file", ids)
	}
	if n := e.count("SELECT COUNT(*) FROM artwork"); n != 1 {
		t.Errorf("%d covers stored, want only the good file's", n)
	}

	// They are retried on the next scan, and still counted.
	sum = e.scan(Options{})
	if sum.Unreadable != want || sum.Unchanged != 1 {
		t.Errorf("rescan summary = %+v, want %d unreadable and 1 unchanged", sum, want)
	}
}

// A2: a stored track whose file becomes unreadable keeps its row, and is
// retried by the next scan.
func TestAStoredFileThatTurnsUnreadableKeepsItsTrack(t *testing.T) {
	e := newEnv(t)
	target := e.file("A/One/01.mp3")
	writeMP3(t, target, "Fine", "A", "One", "2020")
	touch(t, target, 0)
	e.scan(Options{})
	ids := e.trackIDs()

	if err := os.WriteFile(target, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	touch(t, target, time.Hour)
	sum := e.scan(Options{})
	if sum.Unreadable != 1 || sum.Missing != 0 {
		t.Errorf("summary = %+v, want 1 unreadable and nothing missing", sum)
	}
	if after := e.trackIDs(); after[target] != ids[target] {
		t.Errorf("ids = %v, want the track kept as %v", after, ids)
	}
	assertNothingMissing(t, e, 1)

	writeMP3(t, target, "Fixed", "A", "One", "2020")
	touch(t, target, 2*time.Hour)
	sum = e.scan(Options{})
	if sum.Updated != 1 || sum.Unreadable != 0 {
		t.Errorf("summary after the repair = %+v, want 1 updated", sum)
	}
	if tracks, _ := e.db.GetTracks(10, 0); len(tracks) != 1 || tracks[0].Title != "Fixed" {
		t.Errorf("tracks = %+v, want the repaired title", tracks)
	}
}

func TestSymlinkedAudioFilesAreFollowed(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs symlinks")
	}
	e := newEnv(t)
	outside := filepath.Join(t.TempDir(), "real.mp3")
	writeMP3(t, outside, "Linked", "A", "One", "2020")
	touch(t, outside, 0)
	if err := os.MkdirAll(e.file("A"), 0o755); err != nil {
		t.Fatal(err)
	}
	link := e.file("A/linked.mp3")
	if err := os.Symlink(outside, link); err != nil {
		t.Fatal(err)
	}
	e.scan(Options{})
	if tracks, _ := e.db.GetTracks(10, 0); len(tracks) != 1 || tracks[0].Title != "Linked" {
		t.Fatalf("tracks = %+v, want the linked file stored", tracks)
	}

	// An edit to the target is noticed through the link.
	writeMP3(t, outside, "Linked and edited", "A", "One", "2020")
	touch(t, outside, time.Hour)
	e.scan(Options{})
	if tracks, _ := e.db.GetTracks(10, 0); len(tracks) != 1 || tracks[0].Title != "Linked and edited" {
		t.Errorf("tracks = %+v, want the edit to the link target picked up", tracks)
	}
}

// A symlink whose target vanished looks the same as a link into an unmounted
// drive, so its track is kept: counted as unreadable, not marked missing.
func TestDanglingSymlinkIsUnreadableAndNotMarkedMissing(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs symlinks")
	}
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "Regular", "A", "One", "2020")
	outside := filepath.Join(t.TempDir(), "real.mp3")
	writeMP3(t, outside, "Linked", "A", "One", "2020")
	if err := os.Symlink(outside, e.file("A/One/02.mp3")); err != nil {
		t.Fatal(err)
	}
	e.scan(Options{})
	assertNothingMissing(t, e, 2)

	if err := os.Remove(outside); err != nil {
		t.Fatal(err)
	}
	sum := e.scan(Options{})
	if sum.Unreadable != 1 || sum.Missing != 0 {
		t.Errorf("summary = %+v, want the dangling link counted as unreadable and nothing missing", sum)
	}
	assertNothingMissing(t, e, 2)
}

// A2: cancellation stops the scan between transactions. What was committed is
// complete, the database is intact, nothing is marked missing by a scan that did
// not finish its walk, and the next scan completes the remaining files and
// covers without rereading the committed ones.
func TestCanceledScanStopsCleanlyAndTheNextScanFinishesTheJob(t *testing.T) {
	e := newEnv(t)
	old := e.file("Old/Album/01.mp3")
	writeMP3(t, old, "Old", "O", "Album", "2020")
	touch(t, old, 0)
	writeMP3(t, e.file("Old/Album/02.mp3"), "Old 2", "O", "Album", "2020")
	e.scan(Options{})
	if err := os.Remove(old); err != nil {
		t.Fatal(err)
	}
	const files = 30
	for i := 0; i < files; i++ {
		writeMP3(t, e.file(fmt.Sprintf("New/Album/%02d.mp3", i)), fmt.Sprintf("New %d", i), "N", "Album", "2021")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	progress := &Progress{}
	reader := newCountingReader()
	reader.before = func(string) {
		if reader.reads() != 12 {
			return
		}
		// Let the writer commit a first batch, then cancel in the middle of the walk.
		deadline := time.Now().Add(5 * time.Second)
		for progress.Snapshot().Added < 4 && time.Now().Before(deadline) {
			time.Sleep(time.Millisecond)
		}
		cancel()
	}

	begin := time.Now()
	sum, err := Scan(ctx, e.music, e.db, Options{Reader: reader, Workers: 1, BatchSize: 4, Progress: progress})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("scan error = %v, want context.Canceled", err)
	}
	if took := time.Since(begin); took > 3*time.Second {
		t.Errorf("a canceled scan took %v to stop", took)
	}
	if sum.Missing != 0 {
		t.Errorf("a canceled scan marked %d tracks missing", sum.Missing)
	}
	if got := e.integrity(); got != "ok" {
		t.Errorf("integrity_check = %q", got)
	}
	stored := e.trackIDs()
	committed := len(stored) - 2 // Old and Old 2 were stored by the first scan
	if committed < 4 || committed >= files {
		t.Fatalf("%d new tracks committed before cancellation, want between 4 and %d", committed, files-1)
	}
	assertNothingMissing(t, e, len(stored)) // the deleted file is still listed: no missing pass ran
	if n := e.count("SELECT COUNT(*) FROM tracks t JOIN artwork a ON a.hash = t.art_hash WHERE a.full = ?", cover); n != len(stored) {
		t.Errorf("%d of %d stored tracks have their cover", n, len(stored))
	}

	reader.before = nil
	reader.reset()
	sum2 := e.scan(Options{Reader: reader})
	if got, want := reader.reads(), files-committed; got != want {
		t.Errorf("the next scan read %d files, want %d (only the ones not committed)", got, want)
	}
	if sum2.Missing != 1 || sum2.Added != files-committed {
		t.Errorf("next scan summary = %+v, want %d added and the deleted file marked missing", sum2, files-committed)
	}
	if n := e.count("SELECT COUNT(*) FROM tracks t JOIN artwork a ON a.hash = t.art_hash WHERE t.missing_since IS NULL AND a.full = ?", cover); n != files+1 {
		t.Errorf("%d visible tracks have covers after the next scan, want %d", n, files+1)
	}
	for path, id := range stored {
		if after := e.trackIDs(); after[path] != id {
			t.Errorf("%s changed id from %d to %d", path, id, after[path])
		}
	}
}

// A scan reports what it has done so far while it is still running.
func TestScanProgressIsVisibleWhileRunning(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 10; i++ {
		writeMP3(t, e.file(fmt.Sprintf("A/B/%02d.mp3", i)), fmt.Sprintf("S%d", i), "A", "B", "2020")
	}
	progress := &Progress{}
	reached := make(chan Summary, 1)
	release := make(chan struct{})
	reader := newCountingReader()
	reader.before = func(string) {
		if reader.reads() == 7 {
			deadline := time.Now().Add(5 * time.Second)
			for progress.Snapshot().Added < 3 && time.Now().Before(deadline) {
				time.Sleep(time.Millisecond)
			}
			reached <- progress.Snapshot()
			<-release
		}
	}
	done := make(chan Summary, 1)
	go func() {
		sum, err := Scan(context.Background(), e.music, e.db, Options{Reader: reader, Workers: 1, BatchSize: 3, Progress: progress})
		if err != nil {
			t.Errorf("scan: %v", err)
		}
		done <- sum
	}()

	mid := <-reached
	if mid.Seen == 0 || mid.Added < 3 {
		t.Errorf("progress mid-scan = %+v, want files seen and at least 3 added", mid)
	}
	close(release)
	final := <-done
	if final.Added != 10 || progress.Snapshot() != final {
		t.Errorf("final summary = %+v, progress = %+v, want both to show 10 added", final, progress.Snapshot())
	}
}

// Batches are written in one transaction each, so a cold scan does not pay a
// commit per file (report 13.4: 1.37 ms autocommit against 0.011 ms batched).
func TestScanWritesInBatches(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 40; i++ {
		writeMP3(t, e.file(fmt.Sprintf("A/B/%02d.mp3", i)), fmt.Sprintf("S%d", i), "A", "B", "2020")
	}
	// data_version changes once per commit made by another connection.
	observer, err := e.conn.Conn(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	defer observer.Close()
	version := func() int {
		var v int
		if err := observer.QueryRowContext(context.Background(), "PRAGMA data_version").Scan(&v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	before := version()
	e.scan(Options{BatchSize: 10, Workers: 2})
	if commits := version() - before; commits < 1 || commits > 6 {
		t.Errorf("40 files with a batch size of 10 took %d commits, want about 4 (and certainly not 40)", commits)
	}
}

// A music folder that is itself a symbolic link (a common way to mount a
// library) is scanned, and tracks keep the path as configured.
func TestSymlinkedMusicFolderIsScanned(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs symlinks")
	}
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "One", "A", "One", "2020")
	link := filepath.Join(t.TempDir(), "music-link")
	if err := os.Symlink(e.music, link); err != nil {
		t.Fatal(err)
	}

	sum, err := Scan(context.Background(), link, e.db, Options{})
	if err != nil || sum.Added != 1 {
		t.Fatalf("scan through the link = %+v, %v, want 1 track added", sum, err)
	}
	tracks, _ := e.db.GetTracks(10, 0)
	if len(tracks) != 1 || !strings.HasPrefix(tracks[0].Path, link+string(filepath.Separator)) {
		t.Errorf("tracks = %+v, want the path to start with the configured folder %s", tracks, link)
	}
}

// A2: a shutdown that interrupts a database call is reported as a cancellation,
// whatever error the database returns for the interrupted call, so the manager
// records the scan as canceled rather than failed.
func TestCanceledScanReportsCancellationWhenTheDatabaseCallFails(t *testing.T) {
	e := newEnv(t)
	writeMP3(t, e.file("A/Album/01.mp3"), "One", "A", "Album", "2020")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := e.db.Close(); err != nil {
		t.Fatal(err)
	}
	_, err := Scan(ctx, e.music, e.db, Options{})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("scan error = %v, want context.Canceled", err)
	}
}
