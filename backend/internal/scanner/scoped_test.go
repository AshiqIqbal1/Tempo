package scanner

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// twoAlbums scans a library of two albums, four files each, and returns the
// environment. Albums live at A/One and B/Two.
func twoAlbums(t *testing.T) *env {
	t.Helper()
	e := newEnv(t)
	for i := 0; i < 4; i++ {
		writeMP3(t, e.file(fmt.Sprintf("A/One/%02d.mp3", i)), fmt.Sprintf("One %d", i), "A", "One", "2020")
		writeMP3(t, e.file(fmt.Sprintf("B/Two/%02d.mp3", i)), fmt.Sprintf("Two %d", i), "B", "Two", "2020")
	}
	e.scan(Options{})
	return e
}

func (e *env) missingCount() int {
	return e.count("SELECT COUNT(*) FROM tracks WHERE missing_since IS NOT NULL")
}

// C6: a scan given directories reads only those directories, so a new album
// shows up without walking the rest of the library.
func TestScopedScanTouchesOnlyTheNamedDirectories(t *testing.T) {
	e := twoAlbums(t)
	writeMP3(t, e.file("A/One/04.mp3"), "One 4", "A", "One", "2020")
	writeMP3(t, e.file("B/Two/04.mp3"), "Two 4", "B", "Two", "2020")
	reader := newCountingReader()

	sum := e.scan(Options{Reader: reader, Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})

	if sum.Seen != 5 || sum.Added != 1 || sum.Unchanged != 4 {
		t.Errorf("summary = %+v, want the 5 files of A/One seen, 1 added, 4 unchanged", sum)
	}
	if got := reader.readPaths(); len(got) != 1 || got[0] != e.file("A/One/04.mp3") {
		t.Errorf("read %v, want only the new file in A/One", got)
	}
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE path = ?", e.file("B/Two/04.mp3")); n != 0 {
		t.Errorf("a file outside the named directory was added")
	}
	if e.missingCount() != 0 {
		t.Errorf("%d tracks marked missing, want none", e.missingCount())
	}
}

func TestScopedScanWithoutRecursionStaysInTheDirectory(t *testing.T) {
	e := twoAlbums(t)
	writeMP3(t, e.file("A/One/04.mp3"), "One 4", "A", "One", "2020")
	writeMP3(t, e.file("A/One/Disc 2/01.mp3"), "Disc 2", "A", "One", "2020")

	flat := e.scan(Options{Dirs: []Dir{{Path: e.file("A/One")}}})
	if flat.Added != 1 || flat.Seen != 5 {
		t.Errorf("non-recursive scan = %+v, want the one new file next to the others and nothing from Disc 2", flat)
	}
	deep := e.scan(Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})
	if deep.Added != 1 || deep.Seen != 6 {
		t.Errorf("recursive scan = %+v, want the Disc 2 file picked up", deep)
	}
}

// A file that disappeared from a named directory goes missing; one that
// disappeared from a directory the scan was not asked about does not.
func TestScopedScanMarksOnlyItsOwnDirectoryMissing(t *testing.T) {
	e := twoAlbums(t)
	for _, p := range []string{"A/One/00.mp3", "B/Two/00.mp3"} {
		if err := os.Remove(e.file(p)); err != nil {
			t.Fatal(err)
		}
	}
	sum := e.scan(Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})
	if sum.Missing != 1 {
		t.Errorf("summary = %+v, want one missing track", sum)
	}
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE path = ? AND missing_since IS NOT NULL", e.file("A/One/00.mp3")); n != 1 {
		t.Errorf("the removed file in the named directory is not marked missing")
	}
	if n := e.count("SELECT COUNT(*) FROM tracks WHERE path = ? AND missing_since IS NOT NULL", e.file("B/Two/00.mp3")); n != 0 {
		t.Errorf("the removed file outside the named directory was marked missing")
	}
}

// A directory that was removed or renamed no longer exists; its tracks go
// missing and the rest of the library is left as it is.
func TestScopedScanOfAMissingDirectoryMarksItsTracksMissing(t *testing.T) {
	e := twoAlbums(t)
	if err := os.Rename(e.file("A/One"), e.file("A/Renamed")); err != nil {
		t.Fatal(err)
	}
	sum := e.scan(Options{Dirs: []Dir{
		{Path: e.file("A/One"), Recursive: true},
		{Path: e.file("A/Renamed"), Recursive: true},
	}})
	if sum.Missing != 4 || sum.Added != 4 {
		t.Errorf("summary = %+v, want the 4 old tracks missing and the 4 under the new name added", sum)
	}
	if e.missingCount() != 4 {
		t.Errorf("%d tracks missing, want only the 4 of the old name", e.missingCount())
	}
}

// The protection that keeps an unmounted music folder from wiping the library
// holds for a scan of a few directories as well.
func TestScopedScanKeepsTheLibraryWhenTheMusicFolderIsUnavailable(t *testing.T) {
	scoped := func(e *env) Options {
		return Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}, {Path: e.file("B/Two"), Recursive: true}}}
	}
	t.Run("the folder is gone", func(t *testing.T) {
		e := twoAlbums(t)
		if err := os.RemoveAll(e.music); err != nil {
			t.Fatal(err)
		}
		_, err := Scan(context.Background(), e.music, e.db, scoped(e))
		if err == nil || !strings.Contains(err.Error(), e.music) {
			t.Fatalf("scan = %v, want an error naming the folder", err)
		}
		assertNothingMissing(t, e, 8)
	})
	t.Run("an empty folder is left where a drive was mounted", func(t *testing.T) {
		e := twoAlbums(t)
		if err := os.RemoveAll(e.music); err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(e.music, 0o755); err != nil {
			t.Fatal(err)
		}
		_, err := Scan(context.Background(), e.music, e.db, Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})
		if err == nil || !strings.Contains(err.Error(), "lists 8 tracks") {
			t.Fatalf("scan = %v, want a refusal that says the library lists 8 tracks", err)
		}
		assertNothingMissing(t, e, 8)
	})
	t.Run("every audio file in the library was removed", func(t *testing.T) {
		e := twoAlbums(t)
		for _, d := range []string{"A/One", "B/Two"} {
			if err := os.RemoveAll(e.file(d)); err != nil {
				t.Fatal(err)
			}
		}
		_, err := Scan(context.Background(), e.music, e.db, scoped(e))
		if err == nil || !strings.Contains(err.Error(), "no audio files") {
			t.Fatalf("scan = %v, want a refusal because no audio file is left", err)
		}
		assertNothingMissing(t, e, 8)
	})
	t.Run("one album removed is fine", func(t *testing.T) {
		e := twoAlbums(t)
		if err := os.RemoveAll(e.file("A/One")); err != nil {
			t.Fatal(err)
		}
		sum, err := Scan(context.Background(), e.music, e.db, Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})
		if err != nil || sum.Missing != 4 {
			t.Errorf("scan = %+v, %v, want the album's 4 tracks marked missing", sum, err)
		}
	})
}

// Directories outside the music folder are ignored, and overlapping ones are
// read once.
func TestScopedScanIgnoresStrangersAndOverlaps(t *testing.T) {
	e := twoAlbums(t)
	outside := t.TempDir()
	writeMP3(t, filepath.Join(outside, "x.mp3"), "X", "X", "X", "2020")
	writeMP3(t, e.file("A/One/04.mp3"), "One 4", "A", "One", "2020")
	reader := newCountingReader()

	sum := e.scan(Options{Reader: reader, Dirs: []Dir{
		{Path: outside, Recursive: true},
		{Path: e.file("A"), Recursive: true},
		{Path: e.file("A/One"), Recursive: true},
		{Path: e.file("A/One"), Recursive: false},
		{Path: e.file("A/../A/One"), Recursive: true},
	}})
	if sum.Seen != 5 || sum.Added != 1 {
		t.Errorf("summary = %+v, want the 5 files under A counted once and nothing from outside the music folder", sum)
	}
	if reader.reads() != 1 {
		t.Errorf("%d files read, want 1", reader.reads())
	}
}

// A music folder mounted read-only is scanned like any other: the scan never
// writes to it.
func TestScopedScanWorksOnAReadOnlyMusicFolder(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("directory permissions work differently")
	}
	e := twoAlbums(t)
	writeMP3(t, e.file("A/One/04.mp3"), "One 4", "A", "One", "2020")
	readOnly(t, e.music)

	sum := e.scan(Options{Dirs: []Dir{{Path: e.file("A/One"), Recursive: true}}})
	if sum.Added != 1 {
		t.Errorf("summary = %+v, want the new file added", sum)
	}
	full := e.scan(Options{})
	if full.Seen != 9 || full.Unchanged != 9 {
		t.Errorf("full scan of the read-only folder = %+v", full)
	}
}

// readOnly removes write permission from every directory under root, and
// restores it when the test ends so the temporary folder can be removed.
func readOnly(t *testing.T, root string) {
	t.Helper()
	var dirs []string
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err == nil && d.IsDir() {
			dirs = append(dirs, path)
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	for i := len(dirs) - 1; i >= 0; i-- {
		if err := os.Chmod(dirs[i], 0o555); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		for _, d := range dirs {
			os.Chmod(d, 0o755)
		}
	})
}
