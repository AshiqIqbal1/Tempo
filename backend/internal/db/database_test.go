package db

import (
	"bytes"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// openTestDB opens a fresh database in a temporary directory.
func openTestDB(t testing.TB) (*DB, string) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "tempo.db")
	database, err := New(path)
	if err != nil {
		t.Fatalf("New(%q): %v", path, err)
	}
	t.Cleanup(func() { database.Close() })
	return database, path
}

// rawDB opens the file with no pragmas, the way an external tool would.
func rawDB(t *testing.T, path string) *sql.DB {
	t.Helper()
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatalf("open %q: %v", path, err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

func pragmaString(t *testing.T, conn *sql.DB, name string) string {
	t.Helper()
	var v string
	if err := conn.QueryRow("PRAGMA " + name).Scan(&v); err != nil {
		t.Fatalf("PRAGMA %s: %v", name, err)
	}
	return v
}

func track(path string) NewTrack {
	base := filepath.Base(path)
	return NewTrack{Track: models.Track{
		Title:    strings.TrimSuffix(base, filepath.Ext(base)),
		Artist:   "Artist",
		Album:    "Album",
		Path:     path,
		Year:     2024,
		Duration: 20,
	}}
}

func mustInsert(t *testing.T, database *DB, path string) int64 {
	t.Helper()
	id, _, err := database.InsertTrack(track(path))
	if err != nil {
		t.Fatalf("InsertTrack(%q): %v", path, err)
	}
	return id
}

func TestJournalModeIsWAL(t *testing.T) {
	database, path := openTestDB(t)
	if got := pragmaString(t, database.read, "journal_mode"); got != "wal" {
		t.Errorf("reader journal_mode = %q, want wal", got)
	}
	if got := pragmaString(t, rawDB(t, path), "journal_mode"); got != "wal" {
		t.Errorf("journal_mode seen by another connection = %q, want wal", got)
	}
}

func TestConnectionPragmas(t *testing.T) {
	database, _ := openTestDB(t)
	for _, c := range []struct {
		conn       *sql.DB
		name, want string
	}{
		{database.write, "foreign_keys", "1"},
		{database.write, "busy_timeout", "5000"},
		{database.write, "synchronous", "1"}, // NORMAL
		{database.read, "busy_timeout", "5000"},
		{database.read, "query_only", "1"},
	} {
		if got := pragmaString(t, c.conn, c.name); got != c.want {
			t.Errorf("PRAGMA %s = %q, want %q", c.name, got, c.want)
		}
	}
	if n := database.write.Stats().MaxOpenConnections; n != 1 {
		t.Errorf("writer MaxOpenConnections = %d, want 1", n)
	}
}

func TestInsertTrackReturnsOwnIDForExistingPath(t *testing.T) {
	database, _ := openTestDB(t)

	a, created, err := database.InsertTrack(track("/music/a.mp3"))
	if err != nil || !created {
		t.Fatalf("insert /a: id=%d created=%v err=%v", a, created, err)
	}
	b, created, err := database.InsertTrack(track("/music/b.mp3"))
	if err != nil || !created {
		t.Fatalf("insert /b: id=%d created=%v err=%v", b, created, err)
	}
	if a == b {
		t.Fatalf("two paths got the same id %d", a)
	}

	again, created, err := database.InsertTrack(track("/music/a.mp3"))
	if err != nil {
		t.Fatalf("re-insert /a: %v", err)
	}
	if again != a {
		t.Errorf("re-insert /a returned id %d, want its own id %d (id of /b is %d)", again, a, b)
	}
	if created {
		t.Errorf("re-insert /a reported created=true")
	}

	// Re-inserting must not burn AUTOINCREMENT ids (report finding S4).
	c := mustInsert(t, database, "/music/c.mp3")
	if c != b+1 {
		t.Errorf("next new track got id %d, want %d", c, b+1)
	}
}

func TestCreatePlaylistDuplicateIsConflict(t *testing.T) {
	database, _ := openTestDB(t)

	id, err := database.CreatePlaylist(testOwner(t, database), "X")
	if err != nil || id == 0 {
		t.Fatalf("create X: id=%d err=%v", id, err)
	}
	mustInsert(t, database, "/music/a.mp3") // moves last_insert_rowid elsewhere

	dup, err := database.CreatePlaylist(testOwner(t, database), "X")
	if !errors.Is(err, ErrPlaylistExists) {
		t.Fatalf("duplicate create: err=%v, want ErrPlaylistExists", err)
	}
	if dup != 0 {
		t.Errorf("duplicate create returned id %d, want 0", dup)
	}

	playlists, err := database.GetPlaylists(testOwner(t, database))
	if err != nil {
		t.Fatal(err)
	}
	if len(playlists) != 1 || playlists[0].ID != id {
		t.Errorf("playlists = %+v, want only id %d", playlists, id)
	}

	y, err := database.CreatePlaylist(testOwner(t, database), "Y")
	if err != nil || y == 0 || y == id {
		t.Errorf("create Y after duplicate: id=%d err=%v", y, err)
	}
}

func artOf(t *testing.T, conn *sql.DB, trackID int64) (data, thumb []byte) {
	t.Helper()
	err := conn.QueryRow("SELECT data, thumbnail FROM art WHERE track_id = ?", trackID).Scan(&data, &thumb)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		t.Fatal(err)
	}
	return data, thumb
}

func TestInsertTrackStoresArtAndPlaylists(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	// An auto playlist that an earlier scan already created.
	res, err := conn.Exec("INSERT INTO playlists (name, kind) VALUES ('Audiobooks', 'system')")
	if err != nil {
		t.Fatal(err)
	}
	existing, err := res.LastInsertId()
	if err != nil {
		t.Fatal(err)
	}

	nt := track("/music/a.mp3")
	nt.Art, nt.Thumbnail = []byte("cover"), []byte("thumb")
	nt.Playlists = []string{"2021-2026", "Audiobooks"}
	a, created, err := database.InsertTrack(nt)
	if err != nil || !created {
		t.Fatalf("insert /a: id=%d created=%v err=%v", a, created, err)
	}
	if data, thumb := artOf(t, conn, a); string(data) != "cover" || string(thumb) != "thumb" {
		t.Errorf("art of /a = %q, %q, want cover, thumb", data, thumb)
	}
	years, err := database.GetPlaylistByName("2021-2026")
	if err != nil || years.TrackCount != 1 {
		t.Fatalf("2021-2026 = %+v, err=%v, want a new playlist holding /a", years, err)
	}
	books, err := database.GetPlaylistByName("Audiobooks")
	if err != nil || books.ID != existing || books.TrackCount != 1 {
		t.Errorf("Audiobooks = %+v, err=%v, want the existing playlist %d holding /a", books, err, existing)
	}

	b := track("/music/b.mp3")
	b.Playlists = []string{"2021-2026"}
	bID, _, err := database.InsertTrack(b)
	if err != nil {
		t.Fatal(err)
	}
	got, err := database.GetPlaylistTracks(years.ID, 10, 0)
	if err != nil || len(got) != 2 || got[0].ID != a || got[1].ID != bID {
		t.Errorf("2021-2026 tracks = %+v, err=%v, want [%d %d]", got, err, a, bID)
	}
	if data, _ := artOf(t, conn, bID); data != nil {
		t.Errorf("/b has art %q but none was given", data)
	}

	// Re-inserting an existing path changes nothing.
	nt.Art = []byte("other")
	nt.Playlists = []string{"Other"}
	again, created, err := database.InsertTrack(nt)
	if err != nil || created || again != a {
		t.Errorf("re-insert /a: id=%d created=%v err=%v, want %d false nil", again, created, err, a)
	}
	if data, _ := artOf(t, conn, a); string(data) != "cover" {
		t.Errorf("re-insert replaced the art of /a with %q", data)
	}
	if _, err := database.GetPlaylistByName("Other"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("re-insert created playlist Other (err=%v)", err)
	}
}

func TestInsertTrackIsAtomic(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	if _, err := conn.Exec(`CREATE TRIGGER fail_entries BEFORE INSERT ON playlist_tracks
		BEGIN SELECT RAISE(ABORT, 'injected failure'); END`); err != nil {
		t.Fatal(err)
	}

	nt := track("/music/a.mp3")
	nt.Art, nt.Thumbnail = []byte("cover"), []byte("thumb")
	nt.Playlists = []string{"2021-2026"}
	if _, _, err := database.InsertTrack(nt); err == nil {
		t.Fatal("insert succeeded although its playlist entry failed")
	}
	for _, q := range []string{"SELECT COUNT(*) FROM tracks", "SELECT COUNT(*) FROM art", "SELECT COUNT(*) FROM playlists"} {
		var n int
		if err := conn.QueryRow(q).Scan(&n); err != nil {
			t.Fatal(err)
		}
		if n != 0 {
			t.Errorf("%s = %d after the failed insert, want 0", q, n)
		}
	}

	if _, err := conn.Exec("DROP TRIGGER fail_entries"); err != nil {
		t.Fatal(err)
	}
	id, created, err := database.InsertTrack(nt)
	if err != nil || !created {
		t.Fatalf("retry: id=%d created=%v err=%v, want the track stored", id, created, err)
	}
	if data, _ := artOf(t, conn, id); string(data) != "cover" {
		t.Errorf("art after retry = %q, want cover", data)
	}
	if p, err := database.GetPlaylistByName("2021-2026"); err != nil || p.TrackCount != 1 {
		t.Errorf("2021-2026 after retry = %+v, err=%v, want 1 track", p, err)
	}
}

func TestMissingRowsAreErrNoRows(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	if _, err := database.GetTrack(id + 1); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetTrack(missing) err = %v, want sql.ErrNoRows", err)
	}
	if _, err := database.GetArt(id); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetArt(track without art) err = %v, want sql.ErrNoRows", err)
	}
	if _, err := database.GetThumbnail(id); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetThumbnail(track without art) err = %v, want sql.ErrNoRows", err)
	}
	if _, err := database.GetTrack(id); err != nil {
		t.Errorf("GetTrack(existing) err = %v", err)
	}
}

func TestForeignKeysEnforced(t *testing.T) {
	database, path := openTestDB(t)
	trackID := mustInsert(t, database, "/music/a.mp3")
	playlistID, err := database.CreatePlaylist(testOwner(t, database), "P")
	if err != nil {
		t.Fatal(err)
	}

	if err := database.AddTrackToPlaylist(playlistID+100, trackID); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("adding to a missing playlist: err=%v, want sql.ErrNoRows", err)
	}
	if err := database.AddTrackToPlaylist(playlistID, trackID+100); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("adding a missing track: err=%v, want sql.ErrNoRows", err)
	}
	if err := database.AddTrackToPlaylist(playlistID, trackID); err != nil {
		t.Fatalf("valid add: %v", err)
	}

	// Deleting the playlist removes its entries.
	if err := database.DeletePlaylist(playlistID); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := rawDB(t, path).QueryRow("SELECT COUNT(*) FROM playlist_tracks").Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Errorf("%d playlist_tracks rows left after deleting the playlist", n)
	}
	assertNoForeignKeyViolations(t, rawDB(t, path))
}

func TestAddTrackToPlaylistIsIdempotentAndOrdered(t *testing.T) {
	database, _ := openTestDB(t)
	playlistID, err := database.CreatePlaylist(testOwner(t, database), "P")
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for i := 0; i < 3; i++ {
		ids = append(ids, mustInsert(t, database, fmt.Sprintf("/music/%d.mp3", i)))
	}
	for _, id := range append(ids, ids[0]) {
		if err := database.AddTrackToPlaylist(playlistID, id); err != nil {
			t.Fatal(err)
		}
	}
	got, err := database.GetPlaylistTracks(playlistID, 10, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 3 {
		t.Fatalf("playlist has %d tracks, want 3", len(got))
	}
	for i, tr := range got {
		if tr.ID != ids[i] {
			t.Errorf("position %d holds track %d, want %d", i, tr.ID, ids[i])
		}
	}
}

// simulateScan writes the way the scanner does, one track and its art per
// file, until n files are written or stop is closed.
func simulateScan(t *testing.T, database *DB, prefix string, n int, stop <-chan struct{}) <-chan error {
	t.Helper()
	art := make([]byte, 16<<10)
	thumb := make([]byte, 4<<10)
	done := make(chan error, 1)
	go func() {
		defer close(done)
		for i := 0; i < n; i++ {
			select {
			case <-stop:
				return
			default:
			}
			nt := track(fmt.Sprintf("%s/%05d - Track %d.mp3", prefix, i, i))
			nt.Art, nt.Thumbnail = art, thumb
			if _, _, err := database.InsertTrack(nt); err != nil {
				done <- fmt.Errorf("scan insert %d: %w", i, err)
				return
			}
		}
	}()
	return done
}

func TestConcurrentReadsDuringWrites(t *testing.T) {
	database, _ := openTestDB(t)
	seed := mustInsert(t, database, "/music/seed.mp3")
	if _, err := database.CreatePlaylist(testOwner(t, database), "P"); err != nil {
		t.Fatal(err)
	}

	stop := make(chan struct{})
	scanDone := simulateScan(t, database, "/music/scan", 100000, stop)

	reads := map[string]func() error{
		"GetTracks":   func() error { _, err := database.GetTracks(20, 0); return err },
		"Search":      func() error { _, err := database.SearchTracks("Track", 30); return err },
		"GetAlbums":   func() error { _, err := database.GetAlbums(); return err },
		"GetArtists":  func() error { _, err := database.GetArtists(); return err },
		"GetPlaylist": func() error { _, err := database.GetPlaylists(testOwner(t, database)); return err },
		"GetTrack":    func() error { _, err := database.GetTrack(seed); return err },
		"GetRandom":   func() error { _, err := database.GetRandomTracks(50); return err },
	}

	var failures atomic.Int64
	var wg sync.WaitGroup
	var mu sync.Mutex
	var firstErr error
	for name, read := range reads {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 50; i++ {
				if err := read(); err != nil {
					failures.Add(1)
					mu.Lock()
					if firstErr == nil {
						firstErr = fmt.Errorf("%s: %w", name, err)
					}
					mu.Unlock()
				}
			}
		}()
	}
	wg.Wait()
	written, err := database.GetTracks(2, 0)
	close(stop)
	if err := <-scanDone; err != nil {
		t.Errorf("writer failed: %v", err)
	}
	if n := failures.Load(); n > 0 {
		t.Errorf("%d of %d reads failed during writes; first: %v", n, 50*len(reads), firstErr)
	}
	if err != nil || len(written) < 2 {
		t.Errorf("writer stored nothing while the reads ran (err=%v); the test did not overlap writes", err)
	}
}

func TestAddToPlaylistDuringScan(t *testing.T) {
	database, path := openTestDB(t)
	playlistID, err := database.CreatePlaylist(testOwner(t, database), "During scan")
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for i := 0; i < 100; i++ {
		ids = append(ids, mustInsert(t, database, fmt.Sprintf("/music/fav/%03d.mp3", i)))
	}

	stop := make(chan struct{})
	scanDone := simulateScan(t, database, "/music/scan", 100000, stop)

	var failed []error
	for _, id := range ids {
		if err := database.AddTrackToPlaylist(playlistID, id); err != nil {
			failed = append(failed, err)
		}
	}
	close(stop)
	if err := <-scanDone; err != nil {
		t.Errorf("writer failed: %v", err)
	}
	if len(failed) > 0 {
		t.Fatalf("%d of 100 adds failed during the scan; first: %v", len(failed), failed[0])
	}

	rows, err := rawDB(t, path).Query("SELECT track_id, position FROM playlist_tracks WHERE playlist_id = ? ORDER BY position", playlistID)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	i := 0
	for rows.Next() {
		var trackID, pos int64
		if err := rows.Scan(&trackID, &pos); err != nil {
			t.Fatal(err)
		}
		if i < len(ids) && (trackID != ids[i] || pos != int64(i)) {
			t.Errorf("row %d = (track %d, position %d), want (track %d, position %d)", i, trackID, pos, ids[i], i)
		}
		i++
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if i != len(ids) {
		t.Errorf("playlist has %d rows, want %d", i, len(ids))
	}
}

// corruptLastLeaf overwrites the right-most leaf page of table, so a scan
// fails with SQLITE_CORRUPT after it has already returned the earlier rows.
func corruptLastLeaf(t *testing.T, path, table string) {
	t.Helper()
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	var pgno, pageSize int64
	err = conn.QueryRow("SELECT pageno FROM dbstat WHERE name = ? AND pagetype = 'leaf' ORDER BY path DESC LIMIT 1", table).Scan(&pgno)
	if err == nil {
		err = conn.QueryRow("PRAGMA page_size").Scan(&pageSize)
	}
	conn.Close()
	if err != nil {
		t.Fatalf("locating last leaf of %s: %v", table, err)
	}
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteAt(bytes.Repeat([]byte{0xFF}, int(pageSize)), (pgno-1)*pageSize); err != nil {
		t.Fatal(err)
	}
}

// TestListReadsReportErrorsMidIteration checks that a failure partway through
// a result set is returned as an error. database/sql reports it only through
// rows.Err(), so a loop that skips that check returns the rows read so far as
// if the list were complete.
func TestListReadsReportErrorsMidIteration(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tempo.db")
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2000; i++ {
		nt := track(fmt.Sprintf("/music/Artist/Album/%04d - Track %d.mp3", i, i))
		nt.Playlists = []string{"All"} // a system playlist, as scans create them
		if _, _, err := database.InsertTrack(nt); err != nil {
			t.Fatal(err)
		}
	}
	all, err := database.GetPlaylistByName("All")
	if err != nil {
		t.Fatal(err)
	}
	playlistID := all.ID
	if err := database.Close(); err != nil { // checkpoints the WAL into the file
		t.Fatal(err)
	}
	corruptLastLeaf(t, path, "tracks")
	corruptLastLeaf(t, path, "idx_tracks_artist") // GetArtists reads only this index
	corruptLastLeaf(t, path, "playlist_tracks")
	corruptLastLeaf(t, path, "sqlite_autoindex_playlist_tracks_1") // GetPlaylists counts through this index

	database, err = New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	reads := map[string]func() (int, error){
		"GetTracks":         func() (int, error) { r, err := database.GetTracks(5000, 0); return len(r), err },
		"GetRandomTracks":   func() (int, error) { r, err := database.GetRandomTracks(5000); return len(r), err },
		"SearchTracks":      func() (int, error) { r, err := database.SearchTracks("Track", 5000); return len(r), err },
		"GetArtists":        func() (int, error) { r, err := database.GetArtists(); return len(r), err },
		"GetAlbums":         func() (int, error) { r, err := database.GetAlbums(); return len(r), err },
		"GetTracksByArtist": func() (int, error) { r, err := database.GetTracksByArtist("Artist"); return len(r), err },
		"GetTracksByAlbum":  func() (int, error) { r, err := database.GetTracksByAlbum("Album", "Artist"); return len(r), err },
		"GetPlaylists":      func() (int, error) { r, err := database.GetPlaylists(testOwner(t, database)); return len(r), err },
		"GetPlaylistTracks": func() (int, error) { r, err := database.GetPlaylistTracks(playlistID, 5000, 0); return len(r), err },
	}
	for name, read := range reads {
		if n, err := read(); err == nil {
			t.Errorf("%s returned %d rows and no error from a table that fails mid-scan", name, n)
		}
	}
}

func assertNoForeignKeyViolations(t *testing.T, conn *sql.DB) {
	t.Helper()
	rows, err := conn.Query("PRAGMA foreign_key_check")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	n := 0
	for rows.Next() {
		n++
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Errorf("PRAGMA foreign_key_check returned %d rows, want 0", n)
	}
}

func TestMain(m *testing.M) {
	if path := os.Getenv(crashChildEnv); path != "" {
		os.Exit(runCrashChild(path))
	}
	os.Exit(m.Run())
}
