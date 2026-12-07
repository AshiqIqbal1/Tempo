package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"image/color"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// The covers of these tests are one flat colour, as a PNG, so the accent the
// analyzer finds is the colour itself.
var (
	redCover  = testmedia.Solid(40, 40, color.RGBA{200, 30, 30, 255}, true)
	blueCover = testmedia.Solid(40, 40, color.RGBA{30, 60, 200, 255}, true)
	greyCover = testmedia.Solid(40, 40, color.RGBA{120, 120, 120, 255}, true)
)

const (
	redAccent  = "#C81E1E"
	blueAccent = "#1E3CC8"
)

// storedAccent reads the accent column of the image with this cover's hash,
// straight from the file. It reports whether the row exists and whether the
// column is NULL.
func storedAccent(t *testing.T, path string, cover []byte) (accent string, isNull, exists bool) {
	t.Helper()
	var v sql.NullString
	err := rawDB(t, path).QueryRow("SELECT accent FROM artwork WHERE hash = ?", artwork.Hash(cover)).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false, false
	}
	if err != nil {
		t.Fatal(err)
	}
	return v.String, !v.Valid, true
}

func albumTrack(path, album, artist string, cover []byte) NewTrack {
	nt := artTrack(path, cover, []byte("not a thumbnail"))
	nt.Album, nt.Artist = album, artist
	return nt
}

// A cover that is stored gets its accent in the same write, so a new library
// never has a cover whose accent is still to be found.
func TestStoredCoverGetsItsAccent(t *testing.T) {
	database, path := openTestDB(t)
	upsert(t, database,
		artTrack("/music/red.mp3", redCover, nil),
		artTrack("/music/blue.mp3", blueCover, []byte("junk")),
		artTrack("/music/grey.mp3", greyCover, nil),
		track("/music/none.mp3"),
	)
	for name, tc := range map[string]struct {
		cover []byte
		want  string
	}{
		"red":  {redCover, redAccent},
		"blue": {blueCover, blueAccent},
		// A cover with no colour is stored as empty, not NULL: NULL means
		// "not looked at yet", which the backfill would look at again.
		"grey": {greyCover, ""},
	} {
		got, isNull, exists := storedAccent(t, path, tc.cover)
		if !exists || isNull || got != tc.want {
			t.Errorf("%s cover: accent %q (null %v, stored %v), want %q", name, got, isNull, exists, tc.want)
		}
	}
	var withNull int
	if err := rawDB(t, path).QueryRow("SELECT COUNT(*) FROM artwork WHERE accent IS NULL").Scan(&withNull); err != nil || withNull != 0 {
		t.Errorf("%d stored images have a NULL accent, err %v, want 0", withNull, err)
	}
}

// The thumbnail is what is analysed when it decodes, because it is cheap to
// decode, and the result is what artwork.CoverAccent says for the same bytes.
func TestAccentIsWorkedOutFromTheThumbnail(t *testing.T) {
	database, path := openTestDB(t)
	// The cover is red and its "thumbnail" is blue. A real thumbnail is the
	// same picture, so this only shows which of the two is read.
	upsert(t, database, artTrack("/music/a.mp3", redCover, blueCover))
	got, _, _ := storedAccent(t, path, redCover)
	if got != blueAccent {
		t.Errorf("accent = %q, want %q from the thumbnail", got, blueAccent)
	}

	// A thumbnail the server made itself gives what CoverAccent says.
	cover := testmedia.Image(300, 300, 5, false)
	thumb, err := artwork.Thumbnail(cover)
	if err != nil {
		t.Fatal(err)
	}
	want, ok := artwork.CoverAccent(cover, thumb)
	if !ok {
		t.Fatal("the test cover has no accent")
	}
	upsert(t, database, artTrack("/music/b.mp3", cover, thumb))
	if got, _, _ := storedAccent(t, path, cover); got != want {
		t.Errorf("accent = %q, want %q", got, want)
	}
}

// A caller that has the accent already (the scanner works it out beside the
// thumbnail) hands it over, and the database stores it as it is.
func TestStoredCoverTakesTheAccentTheCallerComputed(t *testing.T) {
	database, path := openTestDB(t)
	nt := artTrack("/music/a.mp3", redCover, nil)
	nt.ArtAccent = "#123456"
	upsert(t, database, nt)
	if got, _, _ := storedAccent(t, path, redCover); got != "#123456" {
		t.Errorf("accent = %q, want the one the caller computed", got)
	}
}

// A second track with a cover that is stored changes nothing about it.
func TestSharedCoverIsAnalysedOnce(t *testing.T) {
	database, path := openTestDB(t)
	upsert(t, database, artTrack("/music/a.mp3", redCover, nil))
	nt := artTrack("/music/b.mp3", redCover, nil)
	nt.ArtAccent = "#999999"
	upsert(t, database, nt)
	if got, _, _ := storedAccent(t, path, redCover); got != redAccent {
		t.Errorf("accent = %q, want %q kept from the first track", got, redAccent)
	}
}

// Every query that returns tracks reports the accent, whatever it joins.
func TestEveryTrackListCarriesTheAccent(t *testing.T) {
	database, _ := openTestDB(t)
	nt := artTrack("/music/Artist/Album/1.mp3", redCover, nil)
	nt.Artist, nt.Album, nt.Title = "Artist", "Album", "Song"
	ids := upsert(t, database, nt)
	pid := testOwnerPlaylist(t, database, ids[0])
	owner := testOwner(t, database)

	lists := map[string]func() ([]models.Track, error){
		"GetTracks":         func() ([]models.Track, error) { return database.GetTracks(10, 0) },
		"GetRandomTracks":   func() ([]models.Track, error) { return database.GetRandomTracks(10) },
		"SearchTracks":      func() ([]models.Track, error) { return database.SearchTracks("Song", 10) },
		"GetTracksByArtist": func() ([]models.Track, error) { return database.GetTracksByArtist("Artist") },
		"GetTracksByAlbum":  func() ([]models.Track, error) { return database.GetTracksByAlbum("Album", "Artist") },
		"GetPlaylistTracks": func() ([]models.Track, error) { return database.GetPlaylistTracks(pid, 10, 0) },
		"GetTrack": func() ([]models.Track, error) {
			tr, err := database.GetTrack(ids[0])
			if err != nil {
				return nil, err
			}
			return []models.Track{*tr}, nil
		},
		"ListTracks": func() ([]models.Track, error) {
			p, err := database.ListTracks("", 10)
			return p.Items, err
		},
		"QueryTracks with a filter": func() ([]models.Track, error) {
			p, err := database.QueryTracks(Query{Artist: "Artist", Limit: 10})
			return p.Items, err
		},
		"QueryTracks with text": func() ([]models.Track, error) {
			p, err := database.QueryTracks(Query{Text: "Song", Limit: 10})
			return p.Items, err
		},
		"ListArtistTracks": func() ([]models.Track, error) {
			p, err := database.ListArtistTracks("Artist", "", 10)
			return p.Items, err
		},
		"ListAlbumTracks": func() ([]models.Track, error) {
			p, err := database.ListAlbumTracks("Album", "Artist", "", 10)
			return p.Items, err
		},
		"ListPlaylistTracks": func() ([]models.Track, error) {
			p, err := database.ListPlaylistTracks(pid, "", 10)
			return p.Items, err
		},
		"SmartTracks": func() ([]models.Track, error) {
			p, err := database.SmartTracks(SmartQuery{Rules: models.SmartRules{Artist: "Artist"}, UserID: owner, Now: time.Now(), Limit: 10})
			return p.Items, err
		},
	}
	for name, list := range lists {
		got, err := list()
		if err != nil || len(got) != 1 {
			t.Errorf("%s: %d tracks, err %v", name, len(got), err)
			continue
		}
		if got[0].Accent != redAccent {
			t.Errorf("%s: Accent = %q, want %q", name, got[0].Accent, redAccent)
		}
		if got[0].ArtHash == "" {
			t.Errorf("%s: ArtHash is empty, so the accent columns are out of step with the others", name)
		}
	}
}

// The assistant's rows carry the accent too, so the cards it sends do.
func TestLibraryTracksCarryTheAccent(t *testing.T) {
	database, _ := openTestDB(t)
	nt := artTrack("/music/Artist/Album/1.mp3", blueCover, nil)
	nt.Artist, nt.Album, nt.Title = "Artist", "Album", "Song"
	ids := upsert(t, database, nt)
	owner := testOwner(t, database)
	if _, err := database.RecordPlay(NewPlay{UserID: owner, TrackID: ids[0], StartedAt: time.Now(), PlayedMs: 1000}); err != nil {
		t.Fatal(err)
	}

	check := func(name string, got []models.LibraryTrack, err error) {
		t.Helper()
		if err != nil || len(got) != 1 {
			t.Errorf("%s: %d tracks, err %v", name, len(got), err)
			return
		}
		if got[0].Accent != blueAccent {
			t.Errorf("%s: Accent = %q, want %q", name, got[0].Accent, blueAccent)
		}
	}
	found, _, err := database.FindTracks(TrackFilter{Words: []string{"Song"}})
	check("FindTracks with words", found, err)
	found, _, err = database.FindTracks(TrackFilter{Artist: "Artist", Sort: "title"})
	check("FindTracks with a filter", found, err)
	byID, err := database.TracksByIDs(ids)
	check("TracksByIDs", byID, err)
	album, err := database.AlbumTracks(ids[0], 10)
	check("AlbumTracks", album, err)
	for _, by := range []string{"tracks", "recent"} {
		rows, err := database.ListeningHistory(owner, by, time.Time{}, 10)
		if err != nil || len(rows) != 1 || rows[0].Track == nil {
			t.Errorf("history by %s: %d rows, err %v", by, len(rows), err)
			continue
		}
		check("ListeningHistory by "+by, []models.LibraryTrack{*rows[0].Track}, nil)
	}
}

// A track without a cover, or with a cover that has no colour, has no accent.
func TestTrackWithoutAnAccentReportsNone(t *testing.T) {
	database, _ := openTestDB(t)
	ids := upsert(t, database, track("/music/none.mp3"), artTrack("/music/grey.mp3", greyCover, nil))
	for i, name := range []string{"no cover", "grey cover"} {
		tr, err := database.GetTrack(ids[i])
		if err != nil || tr.Accent != "" {
			t.Errorf("%s: Accent = %q, err %v, want empty", name, tr.Accent, err)
		}
	}
}

// An album's accent is the accent of the cover of its first track, which is
// the one with the lowest id, and an album whose first track has no cover has
// none even if a later track does.
func TestAlbumsCarryTheAccentOfTheirFirstTrack(t *testing.T) {
	database, _ := openTestDB(t)
	upsert(t, database,
		albumTrack("/music/a1.mp3", "Alpha", "Artist", redCover),
		albumTrack("/music/a2.mp3", "Alpha", "Artist", blueCover), // a later track with another cover
		albumTrack("/music/b1.mp3", "Bravo", "Artist", blueCover),
		albumTrack("/music/c1.mp3", "Charlie", "Artist", greyCover),
	)
	// Delta's first track has no cover; its second has one.
	d1 := track("/music/d1.mp3")
	d1.Album = "Delta"
	d2 := albumTrack("/music/d2.mp3", "Delta", "Artist", redCover)
	d2.Album = "Delta"
	upsert(t, database, d1, d2)

	want := map[string]string{"Alpha": redAccent, "Bravo": blueAccent, "Charlie": "", "Delta": ""}
	check := func(name string, albums []models.AlbumGroup) {
		t.Helper()
		got := map[string]string{}
		for _, a := range albums {
			got[a.Album] = a.Accent
		}
		for album, accent := range want {
			if g, ok := got[album]; !ok || g != accent {
				t.Errorf("%s: album %s has accent %q (listed %v), want %q", name, album, g, ok, accent)
			}
		}
	}
	all, err := database.GetAlbums()
	if err != nil {
		t.Fatal(err)
	}
	check("GetAlbums", all)

	var paged []models.AlbumGroup
	after := ""
	for {
		page, err := database.ListAlbums(after, 2)
		if err != nil {
			t.Fatal(err)
		}
		paged = append(paged, page.Items...)
		if page.Next == nil {
			break
		}
		after = *page.Next
	}
	check("ListAlbums", paged)
	if len(paged) != len(all) {
		t.Errorf("ListAlbums gave %d albums, GetAlbums %d", len(paged), len(all))
	}
}

// A page of albums asks for the accents of its albums in one query, not one
// per album, and a library with more albums than one statement can hold still
// gets them all.
func TestManyAlbumsAllGetTheirAccent(t *testing.T) {
	database, _ := openTestDB(t)
	var tracks []NewTrack
	n := idsPerStatement*2 + 17
	for i := 0; i < n; i++ {
		c := testmedia.Solid(8, 8, color.RGBA{uint8(60 + i%150), uint8(20 + i%7), uint8(200 - i%100), 255}, true)
		tracks = append(tracks, albumTrack(fmt.Sprintf("/music/%04d.mp3", i), fmt.Sprintf("Album %04d", i), "Artist", c))
	}
	upsert(t, database, tracks...)
	albums, err := database.GetAlbums()
	if err != nil || len(albums) != n {
		t.Fatalf("%d albums, err %v, want %d", len(albums), err, n)
	}
	for _, a := range albums {
		if !strings.HasPrefix(a.Accent, "#") || len(a.Accent) != 7 {
			t.Fatalf("album %q has accent %q", a.Album, a.Accent)
		}
	}
}

// The accent of a cover is read from an index that holds both the hash and the
// accent, so a list never reads the cover's row, whose blobs are large and
// come before the accent in the record.
func TestAccentLookupReadsOnlyTheIndex(t *testing.T) {
	database, _ := openTestDB(t)
	upsert(t, database, artTrack("/music/a.mp3", redCover, nil))
	for name, q := range map[string]struct {
		sql  string
		args []any
	}{
		"track lists": {"SELECT " + trackColumns + " FROM tracks WHERE " + notMissing, nil},
		"search":      {"SELECT " + qualifiedTrackColumns("t") + " FROM tracks t WHERE t." + notMissing, nil},
		"playlists":   {"SELECT " + trackColumnsOf("t") + " FROM tracks t WHERE t." + notMissing, nil},
		"library":     {"SELECT " + libraryColumns + " FROM tracks t WHERE t." + notMissing, nil},
		"albums":      {albumAccentsSQL(1), []any{1}},
	} {
		rows, err := database.read.Query("EXPLAIN QUERY PLAN "+q.sql, q.args...)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		plan, err := collect(rows, func(r *sql.Rows) (string, error) {
			var id, parent, unused int
			var detail string
			return detail, r.Scan(&id, &parent, &unused, &detail)
		})
		if err != nil {
			t.Fatal(err)
		}
		joined := strings.Join(plan, "\n")
		if !strings.Contains(joined, "COVERING INDEX idx_artwork_accent") {
			t.Errorf("%s: the accent is not read from the covering index:\n%s", name, joined)
		}
	}
}

// ---- the migration and the backfill ----

// buildV11WithCovers returns the path of a database as the release before
// accents left it (schema version 11) with these covers stored, one track
// each. A cover's thumbnail is the entry of thumbs with the same index, and
// may be nil. Tracks are named "Track <n>" and numbered from 1.
func buildV11WithCovers(t *testing.T, covers, thumbs [][]byte) string {
	t.Helper()
	path := buildFixture(t, t.TempDir(), 11)
	conn := rawDB(t, path)
	for _, q := range []string{"DELETE FROM playlist_tracks", "DELETE FROM play_events", "DELETE FROM tracks", "DELETE FROM artwork",
		"DELETE FROM sqlite_sequence WHERE name = 'tracks'"} {
		if _, err := conn.Exec(q); err != nil {
			t.Fatal(err)
		}
	}
	if cols := strings.Join(columnNames(t, conn, "artwork"), " "); cols != "hash mime width height full thumb" {
		t.Fatalf("the v11 fixture's artwork columns are %q", cols)
	}
	for i, cover := range covers {
		info := artwork.Describe(cover)
		hash := artwork.Hash(cover)
		if _, err := conn.Exec(`INSERT INTO artwork (hash, mime, width, height, full, thumb) VALUES (?, ?, ?, ?, ?, ?)`,
			hash, info.MIME, info.Width, info.Height, cover, append([]byte{}, thumbs[i]...)); err != nil {
			t.Fatal(err)
		}
		if _, err := conn.Exec(`INSERT INTO tracks (title, artist, album, path, duration, art_hash, scanned_at, mtime_ns, size) VALUES (?, 'Artist', ?, ?, 20, ?, 1, 1, 1)`,
			fmt.Sprintf("Track %d", i+1), fmt.Sprintf("Album %d", i+1), fmt.Sprintf("/music/%d.mp3", i+1), hash); err != nil {
			t.Fatal(err)
		}
	}
	return path
}

func TestMigrationTwelveAddsTheAccentColumnAndItsIndex(t *testing.T) {
	if latestVersion() < 12 {
		t.Fatalf("latestVersion = %d, want at least 12", latestVersion())
	}
	path := buildV11WithCovers(t, [][]byte{redCover, greyCover}, [][]byte{nil, nil})
	database, err := New(path)
	if err != nil {
		t.Fatalf("New on a v11 database: %v", err)
	}
	defer database.Close()
	conn := rawDB(t, path)

	if got := pragmaString(t, rawDB(t, path+".pre-v12.bak"), "user_version"); got != "11" {
		t.Errorf("pre-v12 backup user_version = %q, want 11", got)
	}
	var typ string
	var notNull int
	if err := conn.QueryRow("SELECT type, \"notnull\" FROM pragma_table_info('artwork') WHERE name = 'accent'").Scan(&typ, &notNull); err != nil {
		t.Fatalf("the artwork table has no accent column: %v", err)
	}
	if typ != "TEXT" || notNull != 0 {
		t.Errorf("accent is %s, not-null %d, want a nullable TEXT column", typ, notNull)
	}
	if got := strings.Join(indexColumns(t, conn, "idx_artwork_accent"), " "); got != "hash BINARY accent BINARY" {
		t.Errorf("idx_artwork_accent covers %q, want hash then accent", got)
	}
	assertNoForeignKeyViolations(t, conn)

	// The migration itself does no analysis, so it stays as fast as an
	// ALTER TABLE however many covers there are: they wait for the backfill.
	if n := countRows(t, conn, "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); n != 2 {
		t.Errorf("%d covers have no accent yet, want both", n)
	}
	// Until then a track simply has none.
	tr, err := database.GetTrack(1)
	if err != nil || tr.Accent != "" || tr.ArtHash == "" {
		t.Errorf("track 1 = %+v, err %v, want its hash and no accent yet", tr, err)
	}
}

func TestFreshDatabaseHasTheAccentColumn(t *testing.T) {
	_, path := openTestDB(t)
	conn := rawDB(t, path)
	if got := strings.Join(columnNames(t, conn, "artwork"), " "); got != "hash mime width height full thumb accent" {
		t.Errorf("artwork columns = %q", got)
	}
	if got := strings.Join(indexColumns(t, conn, "idx_artwork_accent"), " "); got != "hash BINARY accent BINARY" {
		t.Errorf("idx_artwork_accent covers %q, want hash then accent", got)
	}
}

// Covers stored before accents existed get theirs from the backfill: from the
// thumbnail when it decodes, from the cover when there is none, and covers that
// cannot be analysed end up empty and are not looked at again.
func TestBackfillGivesStoredCoversTheirAccent(t *testing.T) {
	thumbOfRed := testmedia.Solid(10, 10, color.RGBA{200, 30, 30, 255}, true)
	junk := []byte("this is not an image")
	covers := [][]byte{
		redCover,    // 1: a thumbnail that decodes
		blueCover,   // 2: no thumbnail, so the cover is read
		greyCover,   // 3: no colour
		junk,        // 4: not an image at all
		[]byte("x"), // 5: not an image either, with a thumbnail that is
	}
	thumbs := [][]byte{thumbOfRed, nil, nil, nil, testmedia.Solid(10, 10, color.RGBA{30, 60, 200, 255}, true)}
	path := buildV11WithCovers(t, covers, thumbs)
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	conn := rawDB(t, path)

	n, err := database.BackfillAccents(context.Background())
	if err != nil || n != 5 {
		t.Fatalf("BackfillAccents = %d, %v, want 5 covers looked at", n, err)
	}
	if left := countRows(t, conn, "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); left != 0 {
		t.Errorf("%d covers still have a NULL accent", left)
	}
	for i, want := range []string{redAccent, blueAccent, "", "", blueAccent} {
		tr, err := database.GetTrack(int64(i + 1))
		if err != nil || tr.Accent != want {
			t.Errorf("track %d: Accent = %q, err %v, want %q", i+1, tr.Accent, err, want)
		}
	}

	// Done is done: nothing is found to do the second time.
	if n, err := database.BackfillAccents(context.Background()); err != nil || n != 0 {
		t.Errorf("second BackfillAccents = %d, %v, want 0", n, err)
	}
}

// What the backfill stores for a cover is what a scan stores for the same one.
func TestBackfillAgreesWithANewCover(t *testing.T) {
	cover := testmedia.Image(400, 300, 3, false)
	thumb, err := artwork.Thumbnail(cover)
	if err != nil {
		t.Fatal(err)
	}
	path := buildV11WithCovers(t, [][]byte{cover}, [][]byte{thumb})
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	if _, err := database.BackfillAccents(context.Background()); err != nil {
		t.Fatal(err)
	}
	backfilled, _, _ := storedAccent(t, path, cover)

	other, otherPath := openTestDB(t)
	upsert(t, other, artTrack("/music/a.mp3", cover, thumb))
	stored, _, _ := storedAccent(t, otherPath, cover)
	if backfilled == "" || backfilled != stored {
		t.Errorf("backfilled accent %q, new cover accent %q, want the same", backfilled, stored)
	}
}

// The backfill works in small batches, so it can be stopped between two of
// them and a later run takes up where it left off.
func TestBackfillWorksInBatchesAndResumes(t *testing.T) {
	const covers = 25
	var all, thumbs [][]byte
	for i := 0; i < covers; i++ {
		all = append(all, testmedia.Solid(8, 8, color.RGBA{uint8(80 + i*5), 40, uint8(220 - i*5), 255}, true))
		thumbs = append(thumbs, nil)
	}
	path := buildV11WithCovers(t, all, thumbs)
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	conn := rawDB(t, path)

	// Stop after the first two batches of 4.
	ctx, cancel := context.WithCancel(context.Background())
	batches := 0
	n, err := database.backfillAccents(ctx, 4, func() {
		if batches++; batches == 2 {
			cancel()
		}
	})
	if !errors.Is(err, context.Canceled) || n != 8 {
		t.Fatalf("first run = %d, %v, want 8 covers and context.Canceled", n, err)
	}
	if left := countRows(t, conn, "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); left != covers-8 {
		t.Errorf("%d covers left after the interrupted run, want %d", left, covers-8)
	}

	n, err = database.backfillAccents(context.Background(), 4, nil)
	if err != nil || n != covers-8 {
		t.Fatalf("second run = %d, %v, want %d", n, err, covers-8)
	}
	if left := countRows(t, conn, "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); left != 0 {
		t.Errorf("%d covers left after the second run", left)
	}
}

func TestBackfillOnACanceledContextDoesNothing(t *testing.T) {
	path := buildV11WithCovers(t, [][]byte{redCover}, [][]byte{nil})
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if n, err := database.BackfillAccents(ctx); !errors.Is(err, context.Canceled) || n != 0 {
		t.Errorf("BackfillAccents = %d, %v, want 0 and context.Canceled", n, err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); n != 1 {
		t.Errorf("%d covers without an accent, want 1 untouched", n)
	}
}

// Writes by a scan are not held up behind the backfill: it never keeps the
// write connection between two covers.
func TestBackfillDoesNotBlockScans(t *testing.T) {
	const covers = 60
	var all, thumbs [][]byte
	for i := 0; i < covers; i++ {
		all = append(all, testmedia.Solid(8, 8, color.RGBA{uint8(80 + i*2), 40, uint8(220 - i*2), 255}, true))
		thumbs = append(thumbs, nil)
	}
	path := buildV11WithCovers(t, all, thumbs)
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()

	done := make(chan error, 1)
	go func() { _, err := database.BackfillAccents(context.Background()); done <- err }()
	// While it runs, a scan's write goes through.
	upsert(t, database, artTrack("/music/new.mp3", testmedia.Solid(8, 8, color.RGBA{0, 200, 0, 255}, true), nil))
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("the backfill did not finish")
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM artwork WHERE accent IS NULL"); n != 0 {
		t.Errorf("%d covers without an accent after the backfill and a scan", n)
	}
}

// A cover that no track uses is looked at like any other, and pruned after.
func TestBackfillOfALibraryWithAnUnusedCover(t *testing.T) {
	path := buildV11WithCovers(t, [][]byte{redCover, blueCover}, [][]byte{nil, nil})
	if _, err := rawDB(t, path).Exec("UPDATE tracks SET art_hash = NULL WHERE id = 2"); err != nil {
		t.Fatal(err)
	}
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	if n, err := database.BackfillAccents(context.Background()); err != nil || n != 2 {
		t.Fatalf("BackfillAccents = %d, %v, want both covers, used or not", n, err)
	}
	if n, err := database.PruneArtwork(context.Background()); err != nil || n != 1 {
		t.Errorf("PruneArtwork = %d, %v, want the unused cover removed", n, err)
	}
}
