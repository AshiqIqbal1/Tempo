package db

import (
	"bufio"
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

type playlistRow struct{ playlistID, trackID, position int64 }

// validV0Rows are the fixture's playlist_tracks rows whose playlist and track
// both exist. The migration must keep every one of them unchanged.
var validV0Rows = []playlistRow{
	{1, 1, 0}, {1, 2, 1}, {1, 3, 2},
	{2, 4, 0},
	{3, 1, 1}, {3, 5, 0},
	{4, 2, 0},
	{5, 3, 7},
}

// buildV0Fixture writes a database exactly as the pre-migration release left
// it, including orphan playlist rows, and returns its path.
func buildV0Fixture(t *testing.T, dir string) string {
	t.Helper()
	script, err := os.ReadFile(filepath.Join("testdata", "v0_fixture.sql"))
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "tempo.db")
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.Exec(string(script)); err != nil {
		t.Fatalf("building v0 fixture: %v", err)
	}
	if got := pragmaString(t, conn, "journal_mode"); got != "delete" {
		t.Fatalf("fixture journal_mode = %q, want delete (the v0 default)", got)
	}
	if got := pragmaString(t, conn, "user_version"); got != "0" {
		t.Fatalf("fixture user_version = %q, want 0", got)
	}
	return path
}

func fileSHA256(t *testing.T, path string) string {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		t.Fatal(err)
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

func playlistRows(t *testing.T, conn *sql.DB) []playlistRow {
	t.Helper()
	rows, err := conn.Query("SELECT playlist_id, track_id, position FROM playlist_tracks ORDER BY playlist_id, track_id")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []playlistRow
	for rows.Next() {
		var r playlistRow
		if err := rows.Scan(&r.playlistID, &r.trackID, &r.position); err != nil {
			t.Fatal(err)
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

func countRows(t *testing.T, conn *sql.DB, query string) int {
	t.Helper()
	var n int
	if err := conn.QueryRow(query).Scan(&n); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return n
}

func TestMigrateV0FixtureWithOrphans(t *testing.T) {
	dir := t.TempDir()
	path := buildV0Fixture(t, dir)
	before := playlistRows(t, rawDB(t, path))
	if len(before) != len(validV0Rows)+4 {
		t.Fatalf("fixture has %d playlist rows, want %d", len(before), len(validV0Rows)+4)
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("New on v0 database: %v", err)
	}
	defer database.Close()

	// The backup is the untouched v0 database.
	backup := filepath.Join(dir, "tempo.db.pre-v1.bak")
	if _, err := os.Stat(backup); err != nil {
		t.Fatalf("backup missing: %v", err)
	}
	bak := rawDB(t, backup)
	if got := pragmaString(t, bak, "user_version"); got != "0" {
		t.Errorf("backup user_version = %q, want 0", got)
	}
	if got := len(playlistRows(t, bak)); got != len(before) {
		t.Errorf("backup has %d playlist rows, want %d", got, len(before))
	}
	if got := pragmaString(t, bak, "integrity_check"); got != "ok" {
		t.Errorf("backup integrity_check = %q", got)
	}
	if _, err := os.Stat(backup + ".tmp"); !os.IsNotExist(err) {
		t.Errorf("temporary backup file left behind: %v", err)
	}

	conn := rawDB(t, path)
	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	if got := pragmaString(t, conn, "journal_mode"); got != "wal" {
		t.Errorf("journal_mode = %q, want wal", got)
	}
	assertNoForeignKeyViolations(t, conn)

	after := playlistRows(t, conn)
	if fmt.Sprint(after) != fmt.Sprint(validV0Rows) {
		t.Errorf("playlist rows after migration:\n got %v\nwant %v", after, validV0Rows)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM playlists"); n != 5 {
		t.Errorf("%d playlists after migration, want 5", n)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM playlists WHERE name IN ('Mix', 'mix')"); n != 2 {
		t.Errorf("case-variant playlists Mix and mix: %d kept, want 2", n)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks"); n != 6 {
		t.Errorf("%d tracks after migration, want 6", n)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM art"); n != 2 {
		t.Errorf("%d art rows after migration, want 2", n)
	}

	// The migrated database behaves like a new one.
	if _, err := database.CreatePlaylist("Favourites"); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("creating an existing playlist after migration: err=%v, want ErrPlaylistExists", err)
	}
	id, created, err := database.InsertTrack(track("/music/Artist 0/Album 0/02 - Track 2.mp3"))
	if err != nil || created || id != 2 {
		t.Errorf("re-insert existing path: id=%d created=%v err=%v, want 2 false nil", id, created, err)
	}
	if err := database.AddTrackToPlaylist(9216, 1); err == nil {
		t.Errorf("adding to the former orphan playlist id 9216 succeeded")
	}
}

func TestMigrateFreshDatabaseTakesNoBackup(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	matches, err := filepath.Glob(path + ".pre-v*")
	if err != nil {
		t.Fatal(err)
	}
	if len(matches) > 0 {
		t.Errorf("fresh database was backed up: %v", matches)
	}
	if _, err := database.CreatePlaylist("first"); err != nil {
		t.Fatal(err)
	}
}

func TestReopenIsANoOp(t *testing.T) {
	dir := t.TempDir()
	path := buildV0Fixture(t, dir)
	first, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	first.Close()
	backup := path + ".pre-v1.bak"
	sum := fileSHA256(t, backup)

	second, err := New(path)
	if err != nil {
		t.Fatalf("second open: %v", err)
	}
	defer second.Close()
	if got := fileSHA256(t, backup); got != sum {
		t.Errorf("backup rewritten on a second start with nothing to migrate")
	}
	if got := len(playlistRows(t, rawDB(t, path))); got != len(validV0Rows) {
		t.Errorf("%d playlist rows after reopening, want %d", got, len(validV0Rows))
	}
}

func TestRefusesNewerSchema(t *testing.T) {
	dir := t.TempDir()
	path := buildV0Fixture(t, dir)
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Exec("PRAGMA user_version = 99"); err != nil {
		t.Fatal(err)
	}
	conn.Close()
	sum := fileSHA256(t, path)

	database, err := New(path)
	if err == nil {
		database.Close()
		t.Fatal("New accepted a database from a newer release")
	}
	if !strings.Contains(err.Error(), "99") {
		t.Errorf("error does not name the database version: %v", err)
	}
	if got := fileSHA256(t, path); got != sum {
		t.Errorf("database file changed")
	}
}

// TestFailedBackupLeavesDatabaseUntouched covers a backup that cannot be
// written (for example a full disk): the migration must not run.
func TestFailedBackupLeavesDatabaseUntouched(t *testing.T) {
	dir := t.TempDir()
	path := buildV0Fixture(t, dir)
	sum := fileSHA256(t, path)

	// A non-empty directory where the backup must go makes the final rename fail.
	blocker := path + ".pre-v1.bak"
	if err := os.MkdirAll(filepath.Join(blocker, "keep"), 0o755); err != nil {
		t.Fatal(err)
	}

	database, err := New(path)
	if err == nil {
		database.Close()
		t.Fatal("New succeeded although the backup could not be written")
	}
	if !strings.Contains(err.Error(), "backup") {
		t.Errorf("error does not mention the backup: %v", err)
	}
	if got := fileSHA256(t, path); got != sum {
		t.Errorf("database file changed after a failed backup")
	}
	if _, err := os.Stat(blocker + ".tmp"); !os.IsNotExist(err) {
		t.Errorf("temporary backup file left behind: %v", err)
	}
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		if _, err := os.Stat(path + suffix); !os.IsNotExist(err) {
			t.Errorf("%s left behind: %v", path+suffix, err)
		}
	}
}

// TestDiskFullDuringMigrationRollsBack runs the real migrations on a
// connection whose database cannot grow, which fails with SQLITE_FULL exactly
// as a full disk does.
func TestDiskFullDuringMigrationRollsBack(t *testing.T) {
	dir := t.TempDir()
	path := buildV0Fixture(t, dir)
	sum := fileSHA256(t, path)

	ctx := context.Background()
	pool, err := sql.Open("sqlite", writerDSN(path))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	conn, err := pool.Conn(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	var pages int
	if err := conn.QueryRowContext(ctx, "PRAGMA page_count").Scan(&pages); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.ExecContext(ctx, fmt.Sprintf("PRAGMA max_page_count = %d", pages)); err != nil {
		t.Fatal(err)
	}

	err = migrate(ctx, conn, path, migrations)
	if err == nil {
		t.Fatal("migration succeeded on a full database")
	}
	if !strings.Contains(err.Error(), "full") || !strings.Contains(err.Error(), "migration 1") {
		t.Errorf("error does not say which migration failed and why: %v", err)
	}
	conn.Close()
	pool.Close()

	if got := fileSHA256(t, path); got != sum {
		t.Errorf("database file changed after a failed migration")
	}
	if got := len(playlistRows(t, rawDB(t, path))); got != len(validV0Rows)+4 {
		t.Errorf("rows changed after a failed migration")
	}
	if _, err := os.Stat(path + ".pre-v1.bak"); err != nil {
		t.Errorf("backup should have been taken before the failed migration: %v", err)
	}

	// With space available again, the next start completes the upgrade.
	database, err := New(path)
	if err != nil {
		t.Fatalf("retry after freeing space: %v", err)
	}
	defer database.Close()
	if got := pragmaString(t, rawDB(t, path), "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version after retry = %q, want %d", got, latestVersion())
	}
}

const crashChildEnv = "TEMPO_DB_CRASH_CHILD"

// runCrashChild is the body of the child process in the crash test: it
// writes scan-like data until it is killed, printing the number of committed
// tracks after each commit.
func runCrashChild(path string) int {
	database, err := New(path)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	art := make([]byte, 128<<10)
	for i := 0; ; i++ {
		nt := track(fmt.Sprintf("/music/crash/%06d.mp3", i))
		nt.Art, nt.Thumbnail = art, art[:4096]
		nt.Playlists = []string{"crash"}
		if _, _, err := database.InsertTrack(nt); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		fmt.Println(i + 1)
	}
}

func TestCrashMidWriteKeepsIntegrity(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGKILL} {
		t.Run(sig.String(), func(t *testing.T) {
			path := buildV0Fixture(t, t.TempDir())
			cmd := exec.Command(os.Args[0], "-test.run=^$")
			cmd.Env = append(os.Environ(), crashChildEnv+"="+path)
			stdout, err := cmd.StdoutPipe()
			if err != nil {
				t.Fatal(err)
			}
			var stderr strings.Builder
			cmd.Stderr = &stderr
			if err := cmd.Start(); err != nil {
				t.Fatal(err)
			}

			committed := 0
			lines := bufio.NewScanner(stdout)
			deadline := time.Now().Add(30 * time.Second)
			for committed < 300 && lines.Scan() {
				committed, _ = strconv.Atoi(lines.Text())
				if time.Now().After(deadline) {
					break
				}
			}
			if committed == 0 {
				cmd.Process.Kill()
				cmd.Wait()
				t.Fatalf("child wrote nothing: %s", stderr.String())
			}
			// Keep the child writing, then interrupt it mid-transaction.
			go io.Copy(io.Discard, stdout)
			time.Sleep(20 * time.Millisecond)
			if err := cmd.Process.Signal(sig); err != nil {
				t.Fatal(err)
			}
			cmd.Wait()

			database, err := New(path)
			if err != nil {
				t.Fatalf("reopen after %s: %v", sig, err)
			}
			defer database.Close()
			conn := rawDB(t, path)
			if got := pragmaString(t, conn, "integrity_check"); got != "ok" {
				t.Errorf("integrity_check after %s = %q", sig, got)
			}
			assertNoForeignKeyViolations(t, conn)
			n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE path LIKE '/music/crash/%'")
			if n < committed {
				t.Errorf("%d tracks survived, but the child had committed %d", n, committed)
			}
		})
	}
}

// indexColumns lists the key columns of an index as "name COLLATION", or nil
// when the index does not exist.
func indexColumns(t *testing.T, conn *sql.DB, index string) []string {
	t.Helper()
	rows, err := conn.Query(fmt.Sprintf("PRAGMA index_xinfo(%q)", index))
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var cols []string
	for rows.Next() {
		var seqno, cid, desc, key int
		var name, coll sql.NullString
		if err := rows.Scan(&seqno, &cid, &name, &desc, &coll, &key); err != nil {
			t.Fatal(err)
		}
		if key == 1 {
			cols = append(cols, name.String+" "+coll.String)
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return cols
}

func assertListIndexes(t *testing.T, conn *sql.DB) {
	t.Helper()
	for index, want := range map[string]string{
		"idx_tracks_artist":            "artist BINARY,album BINARY,title BINARY",
		"idx_tracks_album_artist":      "album BINARY,artist BINARY",
		"idx_playlist_tracks_position": "playlist_id BINARY,position BINARY,track_id BINARY",
	} {
		if got := strings.Join(indexColumns(t, conn, index), ","); got != want {
			t.Errorf("index %s has key columns %q, want %q", index, got, want)
		}
	}
	// The NOCASE index on album could not serve the queries, which compare
	// with the default collation, so it is gone. The title index is unrelated.
	if cols := indexColumns(t, conn, "idx_tracks_album"); cols != nil {
		t.Errorf("idx_tracks_album still exists with columns %v", cols)
	}
	if cols := indexColumns(t, conn, "idx_tracks_title"); cols == nil {
		t.Errorf("idx_tracks_title was dropped")
	}
}

func TestFreshDatabaseHasTheListIndexes(t *testing.T) {
	_, path := openTestDB(t)
	assertListIndexes(t, rawDB(t, path))
}

// A database that the previous release created (schema version 1) gets the
// new indexes, and every row survives. The upgrade takes a backup first.
func TestMigrateV1DatabaseAddsTheListIndexes(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "tempo.db")
	ctx := context.Background()

	pool, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	conn, err := pool.Conn(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := migrate(ctx, conn, path, migrations[:1]); err != nil {
		t.Fatalf("building a version 1 database: %v", err)
	}
	for _, stmt := range []string{
		`INSERT INTO tracks (title, artist, album, path) VALUES ('One', 'A', 'X', '/m/1.mp3'), ('Two', 'B', 'Y', '/m/2.mp3')`,
		`INSERT INTO playlists (name) VALUES ('P')`,
		`INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES (1, 2, 0), (1, 1, 1)`,
	} {
		if _, err := conn.ExecContext(ctx, stmt); err != nil {
			t.Fatal(err)
		}
	}
	conn.Close()
	pool.Close()
	if got := pragmaString(t, rawDB(t, path), "user_version"); got != "1" {
		t.Fatalf("setup: user_version = %q, want 1", got)
	}
	if cols := indexColumns(t, rawDB(t, path), "idx_tracks_artist"); strings.Join(cols, ",") != "artist NOCASE" {
		t.Fatalf("setup: version 1 idx_tracks_artist has columns %v", cols)
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("upgrading a version 1 database: %v", err)
	}
	defer database.Close()

	raw := rawDB(t, path)
	if got := pragmaString(t, raw, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	assertListIndexes(t, raw)
	if _, err := os.Stat(path + ".pre-v2.bak"); err != nil {
		t.Errorf("no backup before the upgrade: %v", err)
	}
	if n := countRows(t, raw, "SELECT COUNT(*) FROM tracks"); n != 2 {
		t.Errorf("%d tracks after the upgrade, want 2", n)
	}
	tracks, err := database.GetPlaylistTracks(1, 10, 0)
	if err != nil || len(tracks) != 2 || tracks[0].Title != "Two" || tracks[1].Title != "One" {
		t.Errorf("playlist tracks after the upgrade = %+v, err %v; want Two then One", tracks, err)
	}
}
