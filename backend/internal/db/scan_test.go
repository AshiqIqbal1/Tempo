package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strconv"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var scanTime = time.Date(2026, 12, 4, 10, 0, 0, 0, time.UTC)

func scannedTrack(path string, size, mtime int64) NewTrack {
	nt := track(path)
	nt.Size, nt.MtimeNs = size, mtime
	return nt
}

func playlistEntryCount(t *testing.T, conn *sql.DB) int {
	t.Helper()
	return countRows(t, conn, "SELECT COUNT(*) FROM playlist_tracks")
}

// A2: the schema stores size, mtime and scanned_at per track, and a
// missing_since marker for soft deletion.
func TestMigrationAddsScanColumnsToAV0Database(t *testing.T) {
	path := buildV0Fixture(t, t.TempDir())
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	conn := rawDB(t, path)

	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) || latestVersion() < 2 {
		t.Errorf("user_version = %q, want %d (at least 2)", got, latestVersion())
	}
	cols := columnNames(t, conn, "tracks")
	for _, want := range []string{"size", "mtime_ns", "scanned_at", "missing_since"} {
		if !slices.Contains(cols, want) {
			t.Errorf("tracks has no %s column; columns are %v", want, cols)
		}
	}
	// Rows from before the migration have no known size or mtime, so the
	// first scan reads each of them once.
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE size = 0 AND mtime_ns = 0 AND missing_since IS NULL"); n != countRows(t, conn, "SELECT COUNT(*) FROM tracks") || n == 0 {
		t.Errorf("%d pre-migration tracks have the default scan columns, want all of them", n)
	}
}

// A2: a database at schema version 1 keeps every track and playlist entry,
// and is backed up before the new migration runs.
func TestMigrationV2KeepsAV1DatabaseAndBacksItUp(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tempo.db")
	pool := rawDB(t, path)
	ctx := context.Background()
	conn, err := pool.Conn(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := migrate(ctx, conn, path, migrations[:1]); err != nil {
		t.Fatal(err)
	}
	conn.Close()
	for i := 0; i < 5; i++ {
		if _, err := pool.Exec("INSERT INTO tracks (title, artist, album, path, year, duration) VALUES (?, 'A', 'B', ?, 2020, 30)", fmt.Sprintf("t%d", i), fmt.Sprintf("/m/%d.mp3", i)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := pool.Exec("INSERT INTO playlists (name) VALUES ('P')"); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec("INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES (1, 2, 0), (1, 4, 1)"); err != nil {
		t.Fatal(err)
	}
	if got := pragmaString(t, pool, "user_version"); got != "1" {
		t.Fatalf("setup left user_version %q, want 1", got)
	}

	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()

	check := rawDB(t, path)
	if got := pragmaString(t, check, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	if n := countRows(t, check, "SELECT COUNT(*) FROM tracks"); n != 5 {
		t.Errorf("%d tracks after the migration, want 5", n)
	}
	if n := playlistEntryCount(t, check); n != 2 {
		t.Errorf("%d playlist entries after the migration, want 2", n)
	}
	assertNoForeignKeyViolations(t, check)
	bak := rawDB(t, path+".pre-v2.bak")
	if got := pragmaString(t, bak, "user_version"); got != "1" {
		t.Errorf("backup user_version = %q, want 1", got)
	}
	if n := countRows(t, bak, "SELECT COUNT(*) FROM tracks"); n != 5 {
		t.Errorf("backup holds %d tracks, want 5", n)
	}
}

func TestUpsertTracksStoresNewTracksWithScanFields(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	nt := scannedTrack("/music/a.mp3", 1234, 5678)
	nt.Art, nt.Thumbnail = []byte("cover"), []byte("thumb")
	nt.Playlists = []string{"2021-2026"}

	ids, err := database.UpsertTracks(context.Background(), []NewTrack{nt, scannedTrack("/music/b.mp3", 10, 20)}, scanTime)
	if err != nil || len(ids) != 2 || ids[0] == ids[1] || ids[0] == 0 {
		t.Fatalf("UpsertTracks ids=%v err=%v", ids, err)
	}
	var size, mtime, scannedAt int64
	var missing sql.NullInt64
	if err := conn.QueryRow("SELECT size, mtime_ns, scanned_at, missing_since FROM tracks WHERE id = ?", ids[0]).Scan(&size, &mtime, &scannedAt, &missing); err != nil {
		t.Fatal(err)
	}
	if size != 1234 || mtime != 5678 || scannedAt != scanTime.Unix() || missing.Valid {
		t.Errorf("stored size=%d mtime=%d scanned_at=%d missing=%v", size, mtime, scannedAt, missing)
	}
	if data, thumb := artOf(t, conn, ids[0]); string(data) != "cover" || string(thumb) != "thumb" {
		t.Errorf("art = %q, %q", data, thumb)
	}
	if p, err := database.GetPlaylistByName("2021-2026"); err != nil || p.TrackCount != 1 {
		t.Errorf("playlist = %+v, err=%v, want one track", p, err)
	}
}

// Report S4 and Q1: an upsert keeps the row's id, never reports another
// row's id, and does not burn ids from the AUTOINCREMENT sequence.
func TestUpsertTracksUpdatesInPlaceWithoutBurningIDs(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	ctx := context.Background()
	first, err := database.UpsertTracks(ctx, []NewTrack{scannedTrack("/music/a.mp3", 1, 1), scannedTrack("/music/b.mp3", 2, 2)}, scanTime)
	if err != nil {
		t.Fatal(err)
	}

	edited := scannedTrack("/music/a.mp3", 99, 77)
	edited.Title, edited.Artist, edited.Album, edited.Year, edited.Duration = "New title", "New artist", "New album", 2001, 321
	later := scanTime.Add(time.Hour)
	for i := 0; i < 3; i++ {
		again, err := database.UpsertTracks(ctx, []NewTrack{edited}, later)
		if err != nil || len(again) != 1 || again[0] != first[0] {
			t.Fatalf("upsert %d returned ids=%v err=%v, want [%d]", i, again, err, first[0])
		}
	}

	got, err := database.GetTrack(first[0])
	if err != nil {
		t.Fatal(err)
	}
	want := models.Track{ID: first[0], Title: "New title", Artist: "New artist", Album: "New album", Path: "/music/a.mp3", Year: 2001, Duration: 321}
	if *got != want {
		t.Errorf("track = %+v, want %+v", *got, want)
	}
	var size, mtime, scannedAt int64
	if err := conn.QueryRow("SELECT size, mtime_ns, scanned_at FROM tracks WHERE id = ?", first[0]).Scan(&size, &mtime, &scannedAt); err != nil {
		t.Fatal(err)
	}
	if size != 99 || mtime != 77 || scannedAt != later.Unix() {
		t.Errorf("size=%d mtime=%d scanned_at=%d, want 99 77 %d", size, mtime, scannedAt, later.Unix())
	}
	if other, err := database.GetTrack(first[1]); err != nil || other.Title != "b" {
		t.Errorf("the other track = %+v, err=%v, want it unchanged", other, err)
	}
	var seq int64
	if err := conn.QueryRow("SELECT seq FROM sqlite_sequence WHERE name = 'tracks'").Scan(&seq); err != nil || seq != 2 {
		t.Errorf("tracks id sequence = %d (err=%v), want 2: updates must not burn ids", seq, err)
	}
}

func TestUpsertTracksReplacesAndRemovesCovers(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	ctx := context.Background()
	nt := scannedTrack("/music/a.mp3", 1, 1)
	nt.Art, nt.Thumbnail = []byte("old"), []byte("old-thumb")
	ids, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime)
	if err != nil {
		t.Fatal(err)
	}

	nt.Art, nt.Thumbnail = []byte("new"), []byte("new-thumb")
	if _, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime); err != nil {
		t.Fatal(err)
	}
	if data, thumb := artOf(t, conn, ids[0]); string(data) != "new" || string(thumb) != "new-thumb" {
		t.Errorf("art after replacement = %q, %q, want new, new-thumb", data, thumb)
	}

	nt.Art, nt.Thumbnail = nil, nil
	if _, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM art WHERE track_id = ?", ids[0]); n != 0 {
		t.Errorf("%d art rows remain after the cover was removed from the file", n)
	}
}

// A new track joins its auto playlists. A stored track keeps the playlists it
// is in and never rejoins one: a user who removed it from an auto playlist must
// not see it come back when its file is rescanned after an edit, a restore, or
// the upgrade that forces every file to be read again.
func TestUpsertTracksJoinsAutoPlaylistsOnlyWhenTheTrackIsNew(t *testing.T) {
	database, _ := openTestDB(t)
	ctx := context.Background()
	nt := scannedTrack("/music/a.mp3", 1, 1)
	nt.Playlists = []string{"Audiobooks", "2021-2026"}
	ids, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	count := func(name string) int {
		t.Helper()
		p, err := database.GetPlaylistByName(name)
		if err != nil || p == nil {
			t.Fatalf("playlist %s = %+v, err=%v", name, p, err)
		}
		return p.TrackCount
	}
	if count("Audiobooks") != 1 || count("2021-2026") != 1 {
		t.Fatalf("a new track did not join its auto playlists")
	}
	custom, err := database.CreatePlaylist(testOwner(t, database), "Mine")
	if err != nil {
		t.Fatal(err)
	}
	if err := database.AddTrackToPlaylist(custom, ids[0]); err != nil {
		t.Fatal(err)
	}
	years, _ := database.GetPlaylistByName("2021-2026")
	if err := database.RemoveTrackFromPlaylist(years.ID, ids[0]); err != nil {
		t.Fatal(err)
	}

	nt.Size, nt.MtimeNs = 2, 2 // the tags were edited
	if _, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime); err != nil {
		t.Fatal(err)
	}
	if err := database.MarkMissing(ctx, ids, scanTime); err != nil {
		t.Fatal(err)
	}
	nt.Size, nt.MtimeNs = 3, 3 // the file came back changed
	if _, err := database.UpsertTracks(ctx, []NewTrack{nt}, scanTime); err != nil {
		t.Fatal(err)
	}
	for name, want := range map[string]int{"Audiobooks": 1, "2021-2026": 0} {
		if got := count(name); got != want {
			t.Errorf("%s has %d tracks after the update and restore, want %d", name, got, want)
		}
	}
	if got, _ := database.GetPlaylistTracks(custom, 100, 0); len(got) != 1 {
		t.Errorf("Mine has %d tracks after the update and restore, want 1", len(got))
	}
}

func TestUpsertTracksIsAtomic(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	if _, err := conn.Exec(`CREATE TRIGGER fail_entries BEFORE INSERT ON playlist_tracks
		BEGIN SELECT RAISE(ABORT, 'injected failure'); END`); err != nil {
		t.Fatal(err)
	}
	good := scannedTrack("/music/a.mp3", 1, 1)
	bad := scannedTrack("/music/b.mp3", 1, 1)
	bad.Art, bad.Thumbnail = []byte("cover"), []byte("thumb")
	bad.Playlists = []string{"2021-2026"}

	if _, err := database.UpsertTracks(context.Background(), []NewTrack{good, bad}, scanTime); err == nil {
		t.Fatal("UpsertTracks succeeded although a playlist entry failed")
	}
	for _, q := range []string{"SELECT COUNT(*) FROM tracks", "SELECT COUNT(*) FROM art", "SELECT COUNT(*) FROM playlists"} {
		if n := countRows(t, conn, q); n != 0 {
			t.Errorf("%s = %d after the failed batch, want 0: the whole batch is one transaction", q, n)
		}
	}
}

func TestUpsertTracksStopsOnACanceledContext(t *testing.T) {
	database, path := openTestDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := database.UpsertTracks(ctx, []NewTrack{scannedTrack("/music/a.mp3", 1, 1)}, scanTime); !errors.Is(err, context.Canceled) {
		t.Errorf("err = %v, want context.Canceled", err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM tracks"); n != 0 {
		t.Errorf("%d tracks stored under a canceled context", n)
	}
}

func TestScanIndexListsEveryTrackWithItsScanFields(t *testing.T) {
	database, _ := openTestDB(t)
	ctx := context.Background()
	ids, err := database.UpsertTracks(ctx, []NewTrack{scannedTrack("/music/a.mp3", 11, 22), scannedTrack("/music/b.mp3", 33, 44)}, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	if err := database.MarkMissing(ctx, ids[1:], scanTime); err != nil {
		t.Fatal(err)
	}

	index, err := database.ScanIndex(ctx)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]ScanEntry{
		"/music/a.mp3": {ID: ids[0], Size: 11, MtimeNs: 22},
		"/music/b.mp3": {ID: ids[1], Size: 33, MtimeNs: 44, Missing: true},
	}
	if len(index) != len(want) || index["/music/a.mp3"] != want["/music/a.mp3"] || index["/music/b.mp3"] != want["/music/b.mp3"] {
		t.Errorf("index = %+v, want %+v", index, want)
	}
}

// A2: a missing track is not shown in lists or search, but its playlist
// entries are kept, and it comes back with the same id when its file does.
func TestMissingTracksAreHiddenButKeepTheirPlaylistEntries(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	ctx := context.Background()
	var batch []NewTrack
	for i := 0; i < 6; i++ { // six tracks, so the artist passes the 5-track rule
		nt := scannedTrack(fmt.Sprintf("/music/Gone Artist/Gone Album/%d.mp3", i), 1, 1)
		nt.Title, nt.Artist, nt.Album = fmt.Sprintf("Gone %d", i), "Gone Artist", "Gone Album"
		nt.Art, nt.Thumbnail = []byte("cover"), []byte("thumb")
		batch = append(batch, nt)
	}
	stay := scannedTrack("/music/Stay/Stay/1.mp3", 1, 1)
	stay.Title, stay.Artist, stay.Album = "Stay", "Stay Artist", "Stay Album"
	batch = append(batch, stay)
	ids, err := database.UpsertTracks(ctx, batch, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	playlist, err := database.CreatePlaylist(testOwner(t, database), "Road trip")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range ids {
		if err := database.AddTrackToPlaylist(playlist, id); err != nil {
			t.Fatal(err)
		}
	}
	entries := playlistEntryCount(t, conn)

	gone := ids[:6]
	if err := database.MarkMissing(ctx, gone, scanTime.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}

	if got, _ := database.GetTracks(100, 0); len(got) != 1 || got[0].Title != "Stay" {
		t.Errorf("GetTracks = %+v, want only Stay", got)
	}
	if got, _ := database.GetRandomTracks(100); len(got) != 1 || got[0].Title != "Stay" {
		t.Errorf("GetRandomTracks = %+v, want only Stay", got)
	}
	if got, _ := database.SearchTracks("Gone", 100); len(got) != 0 {
		t.Errorf("SearchTracks(Gone) = %+v, want none", got)
	}
	if _, err := database.GetTrack(gone[0]); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetTrack(missing) err = %v, want sql.ErrNoRows", err)
	}
	if ok, _ := database.TrackExists(gone[0]); ok {
		t.Error("TrackExists(missing) = true")
	}
	if artists, _ := database.GetArtists(); len(artists) != 0 {
		t.Errorf("GetArtists = %+v, want none (Stay Artist has one track)", artists)
	}
	if albums, _ := database.GetAlbums(); len(albums) != 1 || albums[0].Album != "Stay Album" {
		t.Errorf("GetAlbums = %+v, want only Stay Album", albums)
	}
	if got, _ := database.GetTracksByArtist("Gone Artist"); len(got) != 0 {
		t.Errorf("GetTracksByArtist = %+v, want none", got)
	}
	if got, _ := database.GetTracksByAlbum("Gone Album", "Gone Artist"); len(got) != 0 {
		t.Errorf("GetTracksByAlbum = %+v, want none", got)
	}
	if _, err := database.GetArt(gone[0]); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetArt(missing) err = %v, want sql.ErrNoRows", err)
	}
	if _, err := database.GetThumbnail(gone[0]); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetThumbnail(missing) err = %v, want sql.ErrNoRows", err)
	}
	if got, _ := database.GetPlaylistTracks(playlist, 100, 0); len(got) != 1 || got[0].Title != "Stay" {
		t.Errorf("GetPlaylistTracks = %+v, want only Stay", got)
	}
	if lists, _ := database.GetPlaylists(testOwner(t, database)); len(lists) != 1 || lists[0].TrackCount != 1 {
		t.Errorf("GetPlaylists = %+v, want one playlist counting 1 track", lists)
	}
	if n := playlistEntryCount(t, conn); n != entries {
		t.Errorf("%d playlist entries after marking tracks missing, want all %d kept", n, entries)
	}

	// The files return at the same paths: same ids, and the entries are back.
	var again []NewTrack
	for _, nt := range batch[:6] {
		nt.Size, nt.MtimeNs = 2, 2
		again = append(again, nt)
	}
	restored, err := database.UpsertTracks(ctx, again, scanTime.Add(2*time.Hour))
	if err != nil || !slices.Equal(restored, gone) {
		t.Fatalf("restored ids = %v err=%v, want %v", restored, err, gone)
	}
	if got, _ := database.GetPlaylistTracks(playlist, 100, 0); len(got) != 7 {
		t.Errorf("GetPlaylistTracks after the files returned = %d tracks, want 7", len(got))
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE missing_since IS NOT NULL"); n != 0 {
		t.Errorf("%d tracks still marked missing", n)
	}
}

func TestRestoreTracksClearsTheMissingMark(t *testing.T) {
	database, _ := openTestDB(t)
	ctx := context.Background()
	ids, err := database.UpsertTracks(ctx, []NewTrack{scannedTrack("/music/a.mp3", 1, 1)}, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	if err := database.MarkMissing(ctx, ids, scanTime); err != nil {
		t.Fatal(err)
	}
	if err := database.RestoreTracks(ctx, ids); err != nil {
		t.Fatal(err)
	}
	if got, _ := database.GetTracks(10, 0); len(got) != 1 || got[0].ID != ids[0] {
		t.Errorf("GetTracks after RestoreTracks = %+v, want track %d", got, ids[0])
	}
}

func TestMarkMissingHandlesLargeIDLists(t *testing.T) {
	database, path := openTestDB(t)
	ctx := context.Background()
	var batch []NewTrack
	for i := 0; i < 2500; i++ { // more than SQLite's variable limit in one statement
		batch = append(batch, scannedTrack(fmt.Sprintf("/music/%05d.mp3", i), 1, 1))
	}
	ids, err := database.UpsertTracks(ctx, batch, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	if err := database.MarkMissing(ctx, ids, scanTime); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM tracks WHERE missing_since IS NOT NULL"); n != len(ids) {
		t.Errorf("%d of %d tracks marked missing", n, len(ids))
	}
	if err := database.RestoreTracks(ctx, ids); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM tracks WHERE missing_since IS NOT NULL"); n != 0 {
		t.Errorf("%d tracks still marked missing after RestoreTracks", n)
	}
}

// A large batch is stored in one call, with one id per row. Its speed is
// measured by the scan benchmark rather than asserted here, because a
// wall-clock limit is too noisy on a loaded CI runner.
func TestUpsertTracksStoresALargeBatch(t *testing.T) {
	database, path := openTestDB(t)
	var batch []NewTrack
	for i := 0; i < 500; i++ {
		batch = append(batch, scannedTrack(fmt.Sprintf("/music/%05d.mp3", i), 1, 1))
	}
	ids, err := database.UpsertTracks(context.Background(), batch, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	if len(ids) != len(batch) {
		t.Errorf("got %d ids for %d rows, want one id per row", len(ids), len(batch))
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM tracks"); n != len(batch) {
		t.Errorf("%d tracks stored, want %d", n, len(batch))
	}
}
