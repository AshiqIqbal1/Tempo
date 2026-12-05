package db

import (
	"database/sql"
	"errors"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var playedAt = time.Date(2026, 12, 4, 10, 30, 0, 0, time.UTC)

func genreTrack(path, genre string) NewTrack {
	nt := track(path)
	nt.Genre = genre
	return nt
}

// SD1: a database from the release before this one (version 5) keeps every
// row, gains an empty genre on each track and an empty play_events table, and
// is backed up before the migration runs.
func TestMigrationV6KeepsAV5DatabaseAndAddsGenreAndPlayEvents(t *testing.T) {
	if latestVersion() < 6 {
		t.Fatalf("latestVersion() = %d, want at least 6", latestVersion())
	}
	dir := t.TempDir()
	path := buildFixture(t, dir, 5)
	conn := rawDB(t, path)
	if _, err := conn.Exec(`INSERT INTO users (username, password_hash, role, created_at) VALUES ('listener', 'hash', 'user', 1)`); err != nil {
		t.Fatal(err)
	}
	// These rows were scanned before the upgrade, so they have a real size and
	// modification time that a scan would match and skip.
	if _, err := conn.Exec("UPDATE tracks SET size = 4096, mtime_ns = 1700000000000000000"); err != nil {
		t.Fatal(err)
	}
	if got := pragmaString(t, conn, "user_version"); got != "5" {
		t.Fatalf("v5 fixture user_version = %q", got)
	}
	tracksBefore := countRows(t, conn, "SELECT COUNT(*) FROM tracks")
	entriesBefore := playlistRows(t, conn)
	titlesBefore := queryStrings(t, conn, "SELECT title FROM tracks ORDER BY id")
	if tracksBefore == 0 || len(entriesBefore) == 0 {
		t.Fatalf("the fixture has %d tracks and %d playlist entries, want some of each", tracksBefore, len(entriesBefore))
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("New on a v5 database: %v", err)
	}
	defer database.Close()

	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	bak := rawDB(t, path+".pre-v6.bak")
	if got := pragmaString(t, bak, "user_version"); got != "5" {
		t.Errorf("pre-v6 backup user_version = %q, want 5", got)
	}
	if n := countRows(t, bak, "SELECT COUNT(*) FROM tracks"); n != tracksBefore {
		t.Errorf("backup holds %d tracks, want %d", n, tracksBefore)
	}

	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks"); n != tracksBefore {
		t.Errorf("%d tracks after the migration, want %d", n, tracksBefore)
	}
	if got := queryStrings(t, conn, "SELECT title FROM tracks ORDER BY id"); !slices.Equal(got, titlesBefore) {
		t.Errorf("track titles changed:\n got %v\nwant %v", got, titlesBefore)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE genre = ''"); n != tracksBefore {
		t.Errorf("%d of %d tracks have an empty genre, want all of them", n, tracksBefore)
	}
	// The first scan after the upgrade must read every file again to learn its
	// genre, so no stored mtime may match a real file; the size is kept.
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE mtime_ns = 0 AND size = 4096"); n != tracksBefore {
		t.Errorf("%d of %d tracks are due for a re-read after the migration, want all of them", n, tracksBefore)
	}
	if after := playlistRows(t, conn); !slices.Equal(after, entriesBefore) {
		t.Errorf("playlist entries changed:\n got %v\nwant %v", after, entriesBefore)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM users"); n != 1 {
		t.Errorf("%d users after the migration, want 1", n)
	}
	if got := strings.Join(columnNames(t, conn, "play_events"), " "); got != "id user_id track_id started_at played_ms source" {
		t.Errorf("play_events columns = %q", got)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM play_events"); n != 0 {
		t.Errorf("%d play events after the migration, want none", n)
	}
	assertNoForeignKeyViolations(t, conn)

	// The migrated database takes a play.
	user, _, err := database.GetUserCredentials("listener")
	if err != nil {
		t.Fatal(err)
	}
	var trackID int64
	if err := conn.QueryRow("SELECT id FROM tracks ORDER BY id LIMIT 1").Scan(&trackID); err != nil {
		t.Fatal(err)
	}
	if _, err := database.RecordPlay(NewPlay{UserID: user.ID, TrackID: trackID, StartedAt: playedAt, PlayedMs: 31000}); err != nil {
		t.Fatalf("RecordPlay on a migrated database: %v", err)
	}
}

func TestFreshDatabaseHasGenreAndPlayEvents(t *testing.T) {
	_, path := openTestDB(t)
	conn := rawDB(t, path)
	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	if !slices.Contains(columnNames(t, conn, "tracks"), "genre") {
		t.Errorf("tracks has no genre column; columns are %v", columnNames(t, conn, "tracks"))
	}
	if cols := columnNames(t, conn, "play_events"); len(cols) == 0 {
		t.Error("there is no play_events table")
	}
}

func queryStrings(t *testing.T, conn *sql.DB, query string) []string {
	t.Helper()
	rows, err := conn.Query(query)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var s string
		if err := rows.Scan(&s); err != nil {
			t.Fatal(err)
		}
		out = append(out, s)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

type playRow struct {
	userID, trackID, startedAt, playedMs int64
	source                               string
}

func playRows(t *testing.T, conn *sql.DB) []playRow {
	t.Helper()
	rows, err := conn.Query("SELECT user_id, track_id, started_at, played_ms, source FROM play_events ORDER BY id")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []playRow
	for rows.Next() {
		var r playRow
		if err := rows.Scan(&r.userID, &r.trackID, &r.startedAt, &r.playedMs, &r.source); err != nil {
			t.Fatal(err)
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

// SD1: a play is one row for the user who made it, with the time in Unix
// seconds and the time listened in milliseconds.
func TestRecordPlayStoresOneRowForTheUser(t *testing.T) {
	database, path := openTestDB(t)
	alice := mustUser(t, database, "alice", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	trackID, _, err := database.InsertTrack(track("/m/a.mp3"))
	if err != nil {
		t.Fatal(err)
	}

	id, err := database.RecordPlay(NewPlay{UserID: alice.ID, TrackID: trackID, StartedAt: playedAt, PlayedMs: 31500, Source: "album"})
	if err != nil || id == 0 {
		t.Fatalf("RecordPlay = %d, %v", id, err)
	}
	want := []playRow{{userID: alice.ID, trackID: trackID, startedAt: playedAt.Unix(), playedMs: 31500, source: "album"}}
	if got := playRows(t, rawDB(t, path)); !slices.Equal(got, want) {
		t.Errorf("play_events = %+v, want %+v", got, want)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM play_events WHERE user_id = ?", bob.ID); n != 0 {
		t.Errorf("%d plays stored for another user, want none", n)
	}

	// Every call stores its own row, with its own id.
	id2, err := database.RecordPlay(NewPlay{UserID: alice.ID, TrackID: trackID, StartedAt: playedAt, PlayedMs: 31500})
	if err != nil || id2 == id {
		t.Fatalf("second RecordPlay = %d, %v; want a new id", id2, err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM play_events"); n != 2 {
		t.Errorf("%d play events, want 2", n)
	}
}

// SD1: a track that does not exist, or that a scan marked missing, is
// rejected with sql.ErrNoRows and nothing is stored.
func TestRecordPlayRejectsATrackThatDoesNotExist(t *testing.T) {
	database, path := openTestDB(t)
	alice := mustUser(t, database, "alice", models.RoleUser)
	gone, _, err := database.InsertTrack(track("/m/gone.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if err := database.MarkMissing(t.Context(), []int64{gone}, playedAt); err != nil {
		t.Fatal(err)
	}

	for name, trackID := range map[string]int64{"unknown": 9999, "missing": gone, "zero": 0, "negative": -3} {
		_, err := database.RecordPlay(NewPlay{UserID: alice.ID, TrackID: trackID, StartedAt: playedAt})
		if !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("%s track: RecordPlay error = %v, want sql.ErrNoRows", name, err)
		}
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM play_events"); n != 0 {
		t.Errorf("%d play events stored for tracks that do not exist, want none", n)
	}
}

// A play never outlives the user or the track it belongs to.
func TestPlayEventsGoWithTheirUserAndTrack(t *testing.T) {
	database, path := openTestDB(t)
	alice := mustUser(t, database, "alice", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	first, _, _ := database.InsertTrack(track("/m/first.mp3"))
	second, _, _ := database.InsertTrack(track("/m/second.mp3"))
	for _, p := range []NewPlay{
		{UserID: alice.ID, TrackID: first, StartedAt: playedAt},
		{UserID: alice.ID, TrackID: second, StartedAt: playedAt},
		{UserID: bob.ID, TrackID: first, StartedAt: playedAt},
	} {
		if _, err := database.RecordPlay(p); err != nil {
			t.Fatal(err)
		}
	}
	conn := rawDB(t, path)

	if err := database.DeleteUser(alice.ID); err != nil {
		t.Fatal(err)
	}
	if got := playRows(t, conn); len(got) != 1 || got[0].userID != bob.ID {
		t.Errorf("after deleting alice, play_events = %+v, want only bob's play", got)
	}

	if _, err := database.write.Exec("DELETE FROM tracks WHERE id = ?", first); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM play_events"); n != 0 {
		t.Errorf("%d play events left after deleting their track, want none", n)
	}
}

// SD1: every query that returns tracks returns the genre with them.
func TestTrackQueriesReturnTheGenre(t *testing.T) {
	database, _ := openTestDB(t)
	owner := testOwner(t, database)
	first := genreTrack("/m/a/one.mp3", "Rock")
	first.Artist, first.Album = "Band", "Record"
	second := genreTrack("/m/a/two.mp3", "")
	second.Artist, second.Album = "Band", "Record"
	ids, err := database.UpsertTracks(t.Context(), []NewTrack{first, second}, scanTime)
	if err != nil {
		t.Fatal(err)
	}
	playlistID, err := database.CreatePlaylist(owner, "Mix")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range ids {
		if err := database.AddTrackToPlaylist(playlistID, id); err != nil {
			t.Fatal(err)
		}
	}
	wantGenres := map[int64]string{ids[0]: "Rock", ids[1]: ""}

	check := func(name string, tracks []models.Track, err error) {
		t.Helper()
		if err != nil {
			t.Errorf("%s: %v", name, err)
			return
		}
		if len(tracks) != 2 {
			t.Errorf("%s returned %d tracks, want 2", name, len(tracks))
			return
		}
		for _, tr := range tracks {
			if want, ok := wantGenres[tr.ID]; !ok || tr.Genre != want {
				t.Errorf("%s: track %d has genre %q, want %q", name, tr.ID, tr.Genre, want)
			}
		}
	}
	page := func(p models.Page[models.Track], err error) ([]models.Track, error) { return p.Items, err }

	tracks, err := database.GetTracks(10, 0)
	check("GetTracks", tracks, err)
	tracks, err = database.GetRandomTracks(10)
	check("GetRandomTracks", tracks, err)
	tracks, err = database.SearchTracks("one", 10)
	if err != nil || len(tracks) != 1 || tracks[0].Genre != "Rock" {
		t.Errorf("SearchTracks = %+v, %v; want the Rock track", tracks, err)
	}
	tracks, err = database.GetTracksByArtist("Band")
	check("GetTracksByArtist", tracks, err)
	tracks, err = database.GetTracksByAlbum("Record", "Band")
	check("GetTracksByAlbum", tracks, err)
	tracks, err = database.GetPlaylistTracks(playlistID, 10, 0)
	check("GetPlaylistTracks", tracks, err)
	tracks, err = page(database.ListTracks("", 10))
	check("ListTracks", tracks, err)
	tracks, err = page(database.ListArtistTracks("Band", "", 10))
	check("ListArtistTracks", tracks, err)
	tracks, err = page(database.ListAlbumTracks("Record", "Band", "", 10))
	check("ListAlbumTracks", tracks, err)
	tracks, err = page(database.ListPlaylistTracks(playlistID, "", 10))
	check("ListPlaylistTracks", tracks, err)

	one, err := database.GetTrack(ids[0])
	if err != nil || one.Genre != "Rock" {
		t.Errorf("GetTrack = %+v, %v; want genre Rock", one, err)
	}
}

// InsertTrack and UpsertTracks store the genre, and an upsert of a stored
// track replaces it, including with an empty one.
func TestStoredGenreFollowsTheLatestTags(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)

	id, _, err := database.InsertTrack(genreTrack("/m/inserted.mp3", "Pop"))
	if err != nil {
		t.Fatal(err)
	}
	genre := func(id int64) string {
		t.Helper()
		var g string
		if err := conn.QueryRow("SELECT genre FROM tracks WHERE id = ?", id).Scan(&g); err != nil {
			t.Fatal(err)
		}
		return g
	}
	if got := genre(id); got != "Pop" {
		t.Errorf("InsertTrack stored genre %q, want Pop", got)
	}

	for _, want := range []string{"Jazz", ""} {
		if _, err := database.UpsertTracks(t.Context(), []NewTrack{genreTrack("/m/inserted.mp3", want)}, scanTime); err != nil {
			t.Fatal(err)
		}
		if got := genre(id); got != want {
			t.Errorf("after an upsert with genre %q the stored genre is %q", want, got)
		}
	}
}
