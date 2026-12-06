package scanner

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
	_ "modernc.org/sqlite"
)

// cover is the front cover embedded in every file writeMP3 writes.
var cover = testmedia.Cover(0)

// writeMP3 writes a short MP3 with the given tags and the default cover.
func writeMP3(t testing.TB, path, title, artist, album, year string) {
	t.Helper()
	testmedia.Write(t, path, testmedia.MP3{Title: title, Artist: artist, Album: album, Year: year, Cover: cover})
}

// touch sets the modification time of path to a fixed base plus offset, so a
// test controls mtime exactly instead of relying on the clock.
func touch(t testing.TB, path string, offset time.Duration) {
	t.Helper()
	mt := time.Date(2025, 1, 1, 12, 0, 0, 0, time.UTC).Add(offset)
	if err := os.Chtimes(path, mt, mt); err != nil {
		t.Fatal(err)
	}
}

// countingReader counts the tag reads a scan makes, and can run a hook before
// each one.
type countingReader struct {
	inner  Reader
	before func(path string)
	n      atomic.Int64
	mu     sync.Mutex
	paths  []string
}

func newCountingReader() *countingReader { return &countingReader{inner: TagReader{}} }

func (c *countingReader) Read(path string) (Meta, error) {
	c.n.Add(1)
	c.mu.Lock()
	c.paths = append(c.paths, path)
	c.mu.Unlock()
	if c.before != nil {
		c.before(path)
	}
	return c.inner.Read(path)
}

func (c *countingReader) reads() int { return int(c.n.Load()) }

func (c *countingReader) readPaths() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := append([]string(nil), c.paths...)
	sort.Strings(out)
	return out
}

func (c *countingReader) reset() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.n.Store(0)
	c.paths = nil
}

// env is a music folder, a database and a raw connection to it.
type env struct {
	t     testing.TB
	music string
	path  string
	db    *db.DB
	conn  *sql.DB
}

func newEnv(t testing.TB) *env {
	t.Helper()
	dir := t.TempDir()
	e := &env{t: t, music: filepath.Join(dir, "music"), path: filepath.Join(dir, "tempo.db")}
	if err := os.MkdirAll(e.music, 0o755); err != nil {
		t.Fatal(err)
	}
	database, err := db.New(e.path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	e.db = database
	conn, err := sql.Open("sqlite", e.path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	e.conn = conn
	return e
}

func (e *env) file(rel string) string { return filepath.Join(e.music, filepath.FromSlash(rel)) }

// scan runs a scan that must succeed and returns its summary.
func (e *env) scan(opts Options) Summary {
	e.t.Helper()
	sum, err := Scan(context.Background(), e.music, e.db, opts)
	if err != nil {
		e.t.Fatalf("scan: %v", err)
	}
	return sum
}

func (e *env) count(query string, args ...any) int {
	e.t.Helper()
	return countRows(e.t, e.conn, query, args...)
}

func (e *env) trackIDs() map[string]int64 { return trackIDs(e.t, e.conn) }

func (e *env) integrity() string {
	e.t.Helper()
	var s string
	if err := e.conn.QueryRow("PRAGMA integrity_check").Scan(&s); err != nil {
		e.t.Fatal(err)
	}
	return s
}

func trackIDs(t testing.TB, conn *sql.DB) map[string]int64 {
	t.Helper()
	rows, err := conn.Query("SELECT path, id FROM tracks")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	ids := map[string]int64{}
	for rows.Next() {
		var p string
		var id int64
		if err := rows.Scan(&p, &id); err != nil {
			t.Fatal(err)
		}
		ids[p] = id
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return ids
}

func playlistTitles(t testing.TB, conn *sql.DB, name string) []string {
	t.Helper()
	rows, err := conn.Query(`
		SELECT t.title FROM playlist_tracks pt
		JOIN playlists p ON p.id = pt.playlist_id
		JOIN tracks t ON t.id = pt.track_id
		WHERE p.name = ?`, name)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var titles []string
	for rows.Next() {
		var s string
		if err := rows.Scan(&s); err != nil {
			t.Fatal(err)
		}
		titles = append(titles, s)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	sort.Strings(titles)
	return titles
}

func countRows(t testing.TB, conn *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	if err := conn.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return n
}

func equal(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// TestRescanAfterAddingFiles reproduces report section 13.5: after new files
// are added, a rescan must leave existing tracks alone, put the new tracks in
// the existing auto playlists, and write no rows under missing playlist ids.
func TestRescanAfterAddingFiles(t *testing.T) {
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "Old 2022 a", "A", "One", "2022")
	writeMP3(t, e.file("A/One/02.mp3"), "Old 2022 b", "A", "One", "2022")
	writeMP3(t, e.file("B/Two/01.mp3"), "Old 1999", "B", "Two", "1999")
	writeMP3(t, e.file("Piranesi/part1.mp3"), "Piranesi 1", "Susanna Clarke", "Piranesi", "2020")

	e.scan(Options{})
	before := e.trackIDs()
	if len(before) != 4 {
		t.Fatalf("first scan stored %d tracks, want 4", len(before))
	}
	if got := playlistTitles(t, e.conn, "2021-2026"); len(got) != 2 {
		t.Fatalf("2021-2026 after first scan = %v, want the two 2022 tracks", got)
	}

	// New files sort first, so every existing file is visited after them.
	writeMP3(t, e.file("AAA/New/01.mp3"), "New 2023", "AAA", "New", "2023")
	writeMP3(t, e.file("AAA/New/02.mp3"), "New 1990", "AAA", "New", "1990")
	writeMP3(t, e.file("Piranesi/part2.mp3"), "Piranesi 2", "Susanna Clarke", "Piranesi", "2020")
	sum := e.scan(Options{})

	after := e.trackIDs()
	if len(after) != 7 {
		t.Errorf("rescan stored %d tracks, want 7", len(after))
	}
	for path, id := range before {
		if after[path] != id {
			t.Errorf("%s changed id from %d to %d", path, id, after[path])
		}
	}
	if sum.Added != 3 || sum.Unchanged != 4 || sum.Seen != 7 {
		t.Errorf("summary = %+v, want 7 seen, 3 added, 4 unchanged", sum)
	}
	want := []string{"New 2023", "Old 2022 a", "Old 2022 b"}
	if got := playlistTitles(t, e.conn, "2021-2026"); !equal(got, want) {
		t.Errorf("2021-2026 after rescan = %v, want %v", got, want)
	}
	if got := playlistTitles(t, e.conn, "Audiobooks"); !equal(got, []string{"Piranesi 1", "Piranesi 2"}) {
		t.Errorf("Audiobooks after rescan = %v", got)
	}
	if n := e.count(`SELECT COUNT(*) FROM playlist_tracks
		WHERE playlist_id NOT IN (SELECT id FROM playlists)
		   OR track_id NOT IN (SELECT id FROM tracks)`); n != 0 {
		t.Errorf("%d playlist rows point at missing playlists or tracks", n)
	}
	if n := e.count("SELECT COUNT(*) FROM playlists"); n != 2 {
		t.Errorf("%d playlists, want 2", n)
	}
	var seq int
	if err := e.conn.QueryRow("SELECT seq FROM sqlite_sequence WHERE name = 'tracks'").Scan(&seq); err != nil || seq != 7 {
		t.Errorf("tracks id sequence = %d (err=%v), want 7: a rescan must not burn ids", seq, err)
	}
}

const (
	childMusicEnv = "TEMPO_SCAN_CHILD_MUSIC"
	childDBEnv    = "TEMPO_SCAN_CHILD_DB"
	childKillEnv  = "TEMPO_SCAN_CHILD_KILL"
)

// killReader kills its own process when asked to read killOn, the way a
// container restart interrupts a scan. It first waits until the scan has
// committed a track, so the kill always lands after some work is stored.
type killReader struct {
	Reader
	killOn string
	db     *db.DB
}

func (k killReader) Read(path string) (Meta, error) {
	if path == k.killOn {
		for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(time.Millisecond) {
			if tracks, _ := k.db.GetTracks(1, 0); len(tracks) > 0 {
				break
			}
		}
		_ = syscall.Kill(os.Getpid(), syscall.SIGKILL)
		select {} // wait for the signal
	}
	return k.Reader.Read(path)
}

func TestMain(m *testing.M) {
	if music := os.Getenv(childMusicEnv); music != "" {
		database, err := db.New(os.Getenv(childDBEnv))
		if err == nil {
			_, err = Scan(context.Background(), music, database, Options{
				Reader:    killReader{TagReader{}, os.Getenv(childKillEnv), database},
				Workers:   1,
				BatchSize: 1,
			})
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// fakeFFprobe puts an ffprobe on PATH that logs every call. The scanner must
// never call it.
func fakeFFprobe(t *testing.T) (logPath string) {
	t.Helper()
	bin := t.TempDir()
	logPath = filepath.Join(bin, "probed.log")
	script := "#!/bin/sh\necho \"$@\" >> \"$TEMPO_FFPROBE_LOG\"\necho 2.5\n"
	if err := os.WriteFile(filepath.Join(bin, "ffprobe"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("TEMPO_FFPROBE_LOG", logPath)
	return logPath
}

// TestInterruptedScanKeepsArtAndPlaylists kills a scan between two files and
// checks that every track it stored already has its cover and auto playlist
// entries, and that the next scan adds the rest, reading only the files that
// were not stored.
func TestInterruptedScanKeepsArtAndPlaylists(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs signals")
	}
	e := newEnv(t)
	// The scan visits these in this order.
	early := []string{
		e.file("A/One/01.mp3"),
		e.file("A/One/02.mp3"),
		e.file("Piranesi/part1.mp3"),
	}
	late := []string{
		e.file("Zed/Last/01.mp3"),
		e.file("Zed/Last/02.mp3"),
	}
	writeMP3(t, early[0], "A 2022 1", "A", "One", "2022")
	writeMP3(t, early[1], "A 2022 2", "A", "One", "2022")
	writeMP3(t, early[2], "Piranesi 1", "Susanna Clarke", "Piranesi", "2020")
	writeMP3(t, late[0], "Zed 2024 1", "Zed", "Last", "2024")
	writeMP3(t, late[1], "Zed 2024 2", "Zed", "Last", "2024")

	cmd := exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), childMusicEnv+"="+e.music, childDBEnv+"="+e.path, childKillEnv+"="+late[0])
	var stderr strings.Builder
	cmd.Stderr = &stderr
	err := cmd.Run()
	if ws, ok := cmd.ProcessState.Sys().(syscall.WaitStatus); !ok || !ws.Signaled() || ws.Signal() != syscall.SIGKILL {
		t.Fatalf("scan was not killed: %v\n%s", err, stderr.String())
	}

	ids := e.trackIDs()
	if len(ids) == 0 {
		t.Fatalf("the scan was killed before it stored any track, so there is nothing to check\n%s", stderr.String())
	}
	for path := range ids {
		if path == late[0] || path == late[1] {
			t.Errorf("the interrupted scan stored %s, which it never finished reading", path)
		}
	}
	// Whatever was committed is complete: its cover and its auto playlists.
	if n := e.count("SELECT COUNT(*) FROM tracks t JOIN artwork a ON a.hash = t.art_hash WHERE a.full = ?", cover); n != len(ids) {
		t.Errorf("interrupted scan stored %d covers for %d tracks", n, len(ids))
	}
	inPlaylist := func(name, title string) bool {
		for _, s := range playlistTitles(t, e.conn, name) {
			if s == title {
				return true
			}
		}
		return false
	}
	for path := range ids {
		switch path {
		case early[0], early[1]:
			title := map[string]string{early[0]: "A 2022 1", early[1]: "A 2022 2"}[path]
			if !inPlaylist("2021-2026", title) {
				t.Errorf("%s was stored without its 2021-2026 entry", title)
			}
		case early[2]:
			if !inPlaylist("Audiobooks", "Piranesi 1") {
				t.Error("Piranesi 1 was stored without its Audiobooks entry")
			}
		}
	}
	if got := e.integrity(); got != "ok" {
		t.Errorf("integrity_check after the kill = %q", got)
	}

	reader := newCountingReader()
	e.scan(Options{Reader: reader})
	all := append(append([]string(nil), early...), late...)
	if got, want := reader.reads(), len(all)-len(ids); got != want {
		t.Errorf("rescan read %d files, want %d: only the files not yet stored (%v)", got, want, reader.readPaths())
	}
	after := e.trackIDs()
	if len(after) != len(all) {
		t.Errorf("rescan left %d tracks, want %d", len(after), len(all))
	}
	for path, id := range ids {
		if after[path] != id {
			t.Errorf("%s changed id from %d to %d", path, id, after[path])
		}
	}
	if n := e.count("SELECT COUNT(*) FROM tracks t JOIN artwork a ON a.hash = t.art_hash WHERE a.full = ? AND length(a.thumb) > 0", cover); n != len(after) {
		t.Errorf("%d of %d tracks have their cover after the rescan", n, len(after))
	}
	if got, want := playlistTitles(t, e.conn, "2021-2026"), []string{"A 2022 1", "A 2022 2", "Zed 2024 1", "Zed 2024 2"}; !equal(got, want) {
		t.Errorf("2021-2026 after the rescan = %v, want %v", got, want)
	}
	if got, want := playlistTitles(t, e.conn, "Audiobooks"), []string{"Piranesi 1"}; !equal(got, want) {
		t.Errorf("Audiobooks after the rescan = %v, want %v", got, want)
	}
}
