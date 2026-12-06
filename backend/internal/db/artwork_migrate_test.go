package db

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"log"
	"math/rand"
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// The fixture the assessment measured: 3,071 tracks, of which 3,022 had art,
// and only 51 distinct images among those.
const (
	fixtureTracks = 3071
	fixtureArt    = 3022
	fixtureImages = 51
)

// testImage returns a decodable image of the given type and size whose pixels
// depend on seed, padded with seed-dependent bytes after the end of the image
// data to about padTo bytes. Decoders ignore the padding, so the file still
// decodes, and two seeds never give the same bytes.
func testImage(tb testing.TB, format string, w, h, seed, padTo int) []byte {
	tb.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{R: byte(seed*37 + x), G: byte(seed*91 + y), B: byte(seed*53 + x*y), A: 255})
		}
	}
	var buf bytes.Buffer
	var err error
	switch format {
	case "png":
		err = png.Encode(&buf, img)
	default:
		err = jpeg.Encode(&buf, img, nil)
	}
	if err != nil {
		tb.Fatal(err)
	}
	if pad := padTo - buf.Len(); pad > 0 {
		filler := make([]byte, pad)
		rand.New(rand.NewSource(int64(seed))).Read(filler)
		buf.Write(filler)
	}
	return buf.Bytes()
}

func imageSize(tb testing.TB, data []byte) (int, int) {
	tb.Helper()
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		tb.Fatalf("not an image: %v", err)
	}
	return cfg.Width, cfg.Height
}

// oldArt is a row of the art table as migration 5 leaves it.
type oldArt struct {
	trackID    int64
	data, thmb []byte
}

// buildOldSchemaDB writes a database at schema version 5 (one art row per
// track, as every release before the deduplication stored them) with n
// tracks, and returns its path. Track ids are 1..n. art says which tracks
// have an art row and what it holds.
func buildOldSchemaDB(tb *testing.T, dir string, n int, art []oldArt) string {
	tb.Helper()
	return buildOldSchemaDBAt(tb, dir, 5, n, art)
}

// buildOldSchemaDBAt is buildOldSchemaDB at schema version v (5 or 6; both
// still keep a cover per track in the art table).
func buildOldSchemaDBAt(tb *testing.T, dir string, v, n int, art []oldArt) string {
	tb.Helper()
	path := buildFixture(tb, dir, v)
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		tb.Fatal(err)
	}
	defer conn.Close()
	// The fixture holds a few tracks and art rows of its own.
	for _, q := range []string{"DELETE FROM playlist_tracks", "DELETE FROM art", "DELETE FROM tracks"} {
		if _, err := conn.Exec(q); err != nil {
			tb.Fatal(err)
		}
	}
	tx, err := conn.Begin()
	if err != nil {
		tb.Fatal(err)
	}
	for i := 1; i <= n; i++ {
		if _, err := tx.Exec(`INSERT INTO tracks (id, title, artist, album, path, duration, size, mtime_ns, scanned_at) VALUES (?, ?, ?, ?, ?, 20, ?, ?, 1)`,
			i, fmt.Sprintf("Track %d", i), fmt.Sprintf("Artist %d", i/10), fmt.Sprintf("Album %d", i/10),
			fmt.Sprintf("/music/%d.mp3", i), 1000+i, 2000+i); err != nil {
			tb.Fatal(err)
		}
	}
	for _, a := range art {
		if _, err := tx.Exec("INSERT INTO art (track_id, data, thumbnail) VALUES (?, ?, ?)", a.trackID, a.data, a.thmb); err != nil {
			tb.Fatal(err)
		}
	}
	if err := tx.Commit(); err != nil {
		tb.Fatal(err)
	}
	return path
}

// buildArtFixture is the assessment fixture scaled to `rows` art rows over
// `images` distinct covers (full: 3,022 rows over 51 images), each cover about
// coverBytes bytes with a 2 KB thumbnail. It returns the path and each track's
// cover.
func buildArtFixture(tb *testing.T, dir string, tracks, rows, images, coverBytes int) (string, map[int64][]byte) {
	tb.Helper()
	covers := make([][]byte, images)
	thumbs := make([][]byte, images)
	for i := range covers {
		covers[i] = testImage(tb, "jpeg", 64, 64, i+1, coverBytes)
		thumbs[i] = testImage(tb, "jpeg", 16, 16, i+1, 2<<10)
	}
	want := map[int64][]byte{}
	var art []oldArt
	for id := 1; id <= rows; id++ {
		c := (id - 1) % images
		art = append(art, oldArt{int64(id), covers[c], thumbs[c]})
		want[int64(id)] = covers[c]
	}
	return buildOldSchemaDB(tb, dir, tracks, art), want
}

func fileSize(tb testing.TB, path string) int64 {
	tb.Helper()
	info, err := os.Stat(path)
	if err != nil {
		tb.Fatal(err)
	}
	return info.Size()
}

// captureLog collects what the standard logger writes until the test ends.
func captureLog(tb testing.TB) *bytes.Buffer {
	tb.Helper()
	var buf bytes.Buffer
	oldOut, oldFlags := log.Writer(), log.Flags()
	log.SetOutput(&buf)
	log.SetFlags(0)
	tb.Cleanup(func() {
		log.SetOutput(oldOut)
		log.SetFlags(oldFlags)
	})
	return &buf
}

// stubDiskFree makes migrations see free bytes of disk space.
func stubDiskFree(tb testing.TB, fn func(dir string) (uint64, error)) {
	tb.Helper()
	old := diskFree
	diskFree = fn
	tb.Cleanup(func() { diskFree = old })
}

// setJournalMode switches the database file to a journal mode and closes it.
// Releases since the concurrency fix leave their databases in WAL mode.
func setJournalMode(t *testing.T, path, mode string) {
	t.Helper()
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if got := pragmaString(t, conn, "journal_mode = "+mode); got != mode {
		t.Fatalf("journal_mode = %q, want %q", got, mode)
	}
}

// Criterion: given the fixture scanned with the old schema, when the migration
// runs, then the number of stored full images equals the number of distinct
// images (51), every track that had art still resolves to the same image
// bytes, and the database file after VACUUM is at most 10% of its previous size.
//
// It runs for a database in the rollback-journal mode of the first releases and
// in the WAL mode every release since the concurrency fix leaves behind.
func TestMigrationStoresEachDistinctCoverOnce(t *testing.T) {
	for _, mode := range []string{"delete", "wal"} {
		t.Run(mode, func(t *testing.T) {
			dir := t.TempDir()
			path, want := buildArtFixture(t, dir, fixtureTracks, fixtureArt, fixtureImages, 8<<10)
			setJournalMode(t, path, mode)
			before := fileSize(t, path)
			if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM art"); n != fixtureArt {
				t.Fatalf("fixture has %d art rows, want %d", n, fixtureArt)
			}

			database, err := New(path)
			if err != nil {
				t.Fatalf("New on the old schema: %v", err)
			}
			for id, cover := range want {
				art, err := database.GetTrackArtwork(id, models.ArtFull)
				if err != nil {
					t.Fatalf("track %d lost its art: %v", id, err)
				}
				if !bytes.Equal(art.Data, cover) {
					t.Fatalf("track %d resolves to different image bytes (%d bytes, want %d)", id, len(art.Data), len(cover))
				}
			}
			if err := database.Close(); err != nil {
				t.Fatal(err)
			}

			conn := rawDB(t, path)
			if n := countRows(t, conn, "SELECT COUNT(*) FROM artwork"); n != fixtureImages {
				t.Errorf("%d stored full images, want %d", n, fixtureImages)
			}
			if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL"); n != fixtureArt {
				t.Errorf("%d tracks have art, want %d", n, fixtureArt)
			}
			if n := countRows(t, conn, "SELECT COUNT(DISTINCT art_hash) FROM tracks"); n != fixtureImages {
				t.Errorf("tracks point at %d distinct images, want %d", n, fixtureImages)
			}
			if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE art_hash IS NULL"); n != fixtureTracks-fixtureArt {
				t.Errorf("%d tracks without art, want %d", n, fixtureTracks-fixtureArt)
			}
			if n := countRows(t, conn, "SELECT COUNT(*) FROM sqlite_master WHERE name = 'art'"); n != 0 {
				t.Errorf("the old art table is still there")
			}
			if got := pragmaString(t, conn, "integrity_check"); got != "ok" {
				t.Errorf("integrity_check = %q", got)
			}
			assertNoForeignKeyViolations(t, conn)

			after := fileSize(t, path)
			t.Logf("%s mode: database file %d bytes before, %d after (%.2f%%)", mode, before, after, 100*float64(after)/float64(before))
			if after*10 > before {
				t.Errorf("database is %d bytes after the migration and VACUUM, more than 10%% of the %d before", after, before)
			}
			if mode == "wal" {
				if wal, err := os.Stat(path + "-wal"); err == nil && wal.Size()*10 > before {
					t.Errorf("the write-ahead log is still %d bytes", wal.Size())
				}
			}

			// The backup is the database as the previous release left it.
			bak := rawDB(t, path+".pre-v6.bak")
			if n := countRows(t, bak, "SELECT COUNT(*) FROM art"); n != fixtureArt {
				t.Errorf("backup holds %d art rows, want the original %d", n, fixtureArt)
			}
		})
	}
}

var neededRE = regexp.MustCompile(`needs_bytes=(\d+)`)

// Criterion: given the server has less free disk than the current database
// size, when the migration needs to VACUUM, then it skips the VACUUM, logs a
// warning with the required space, and the server still starts.
func TestMigrationSkipsVacuumWithoutEnoughDisk(t *testing.T) {
	dir := t.TempDir()
	path, want := buildArtFixture(t, dir, 300, 300, 10, 16<<10)
	before := fileSize(t, path)

	var sizeAtCheck int64
	var checkedDir string
	stubDiskFree(t, func(d string) (uint64, error) {
		checkedDir = d
		sizeAtCheck = fileSize(t, path)
		return uint64(sizeAtCheck) - 1, nil // one byte short
	})
	logs := captureLog(t)

	database, err := New(path)
	if err != nil {
		t.Fatalf("New must still succeed when VACUUM is skipped: %v", err)
	}
	for id, cover := range want {
		if art, err := database.GetTrackArtwork(id, models.ArtFull); err != nil || !bytes.Equal(art.Data, cover) {
			t.Fatalf("track %d art after the migration: err %v", id, err)
		}
	}
	database.Close()

	if sizeAtCheck == 0 {
		t.Fatal("the migration never checked the free disk space")
	}
	if checkedDir != dir {
		t.Errorf("free space checked in %q, want the database folder %q", checkedDir, dir)
	}
	out := logs.String()
	m := neededRE.FindStringSubmatch(out)
	if m == nil || !regexp.MustCompile(`(?i)skipping VACUUM`).MatchString(out) {
		t.Fatalf("no warning that names the VACUUM and the required space in the log:\n%s", out)
	}
	if !strings.Contains(out, "WARN") {
		t.Errorf("the message is not logged as a warning:\n%s", out)
	}
	if got, _ := strconv.ParseInt(m[1], 10, 64); got != sizeAtCheck {
		t.Errorf("warning says %d bytes are needed, want the database size %d", got, sizeAtCheck)
	}
	if after := fileSize(t, path); after < before {
		t.Errorf("database shrank from %d to %d bytes although VACUUM was skipped", before, after)
	}
	conn := rawDB(t, path)
	if n := countRows(t, conn, "SELECT COUNT(*) FROM artwork"); n != 10 {
		t.Errorf("%d stored images, want 10 (the migration itself must still run)", n)
	}
	if n := countRows(t, conn, "PRAGMA freelist_count"); n == 0 {
		t.Errorf("no free pages after the migration, so there was nothing for VACUUM to reclaim")
	}
	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
}

// The boundary: exactly as much free space as the database size is enough.
func TestMigrationVacuumsWhenFreeSpaceEqualsDatabaseSize(t *testing.T) {
	dir := t.TempDir()
	path, _ := buildArtFixture(t, dir, 300, 300, 10, 16<<10)
	before := fileSize(t, path)
	stubDiskFree(t, func(string) (uint64, error) { return uint64(fileSize(t, path)), nil })
	logs := captureLog(t)

	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	database.Close()
	if after := fileSize(t, path); after*5 > before {
		t.Errorf("database is %d bytes, want well under %d after VACUUM (log:\n%s)", after, before, logs)
	}
	if neededRE.MatchString(logs.String()) {
		t.Errorf("a warning was logged although there was enough space:\n%s", logs)
	}
}

// If the free space cannot be measured the migration does not guess: it
// warns and leaves the file as it is.
func TestMigrationSkipsVacuumWhenFreeSpaceIsUnknown(t *testing.T) {
	dir := t.TempDir()
	path, _ := buildArtFixture(t, dir, 300, 300, 10, 16<<10)
	before := fileSize(t, path)
	stubDiskFree(t, func(string) (uint64, error) { return 0, errors.New("statfs: not supported") })
	logs := captureLog(t)

	database, err := New(path)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	database.Close()
	if after := fileSize(t, path); after < before {
		t.Errorf("database shrank from %d to %d bytes without knowing there was room", before, after)
	}
	if !regexp.MustCompile(`(?i)skipping VACUUM`).MatchString(logs.String()) {
		t.Errorf("no warning in the log:\n%s", logs)
	}
}

// A VACUUM that fails after the migration committed (a full temp folder, say)
// must not stop the server: the new schema is already in place.
func TestMigrationSurvivesAFailingVacuum(t *testing.T) {
	dir := t.TempDir()
	path, want := buildArtFixture(t, dir, 300, 300, 10, 16<<10)
	stubDiskFree(t, func(string) (uint64, error) { return 1 << 40, nil })
	old := vacuum
	vacuum = func(context.Context, *sql.Conn) error { return errors.New("database or disk is full") }
	t.Cleanup(func() { vacuum = old })
	logs := captureLog(t)

	database, err := New(path)
	if err != nil {
		t.Fatalf("New must not fail because VACUUM did: %v", err)
	}
	defer database.Close()
	for id, cover := range want {
		if art, err := database.GetTrackArtwork(id, models.ArtFull); err != nil || !bytes.Equal(art.Data, cover) {
			t.Fatalf("track %d art: err %v", id, err)
		}
	}
	if !regexp.MustCompile(`(?i)VACUUM failed`).MatchString(logs.String()) {
		t.Errorf("no warning about the failed VACUUM:\n%s", logs)
	}
}

// A database with nothing to reclaim is not vacuumed: a new database, and the
// small ones in the other migration tests, would otherwise pay for it.
func TestMigrationOnlyVacuumsWhenThereIsSomethingToReclaim(t *testing.T) {
	calls := 0
	old := vacuum
	vacuum = func(ctx context.Context, conn *sql.Conn) error { calls++; return old(ctx, conn) }
	t.Cleanup(func() { vacuum = old })

	openTestDB(t)
	path := buildV0Fixture(t, t.TempDir())
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	database.Close()
	if calls != 0 {
		t.Errorf("VACUUM ran %d times for databases with almost no art", calls)
	}
}

// A second start finds the schema current and does no work.
func TestMigrationDoesNotVacuumAgainOnRestart(t *testing.T) {
	path, _ := buildArtFixture(t, t.TempDir(), 300, 300, 10, 16<<10)
	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	database.Close()

	calls := 0
	old := vacuum
	vacuum = func(ctx context.Context, conn *sql.Conn) error { calls++; return old(ctx, conn) }
	t.Cleanup(func() { vacuum = old })
	database, err = New(path)
	if err != nil {
		t.Fatal(err)
	}
	database.Close()
	if calls != 0 {
		t.Errorf("VACUUM ran on a database that was already migrated")
	}
}

// The migration keeps what cannot be told to be wrong and repairs what is: a
// thumbnail the size the generator would make is kept byte for byte, a
// squashed one (the old code forced 256x256) is made again from the cover,
// and a cover that does not decode keeps whatever thumbnail it had.
func TestMigrationFixesDistortedThumbnails(t *testing.T) {
	wide := testImage(t, "jpeg", 1200, 600, 1, 0)
	squashed := testImage(t, "jpeg", 256, 256, 1, 0) // what the old code stored for the wide cover
	square := testImage(t, "png", 600, 600, 2, 0)
	squareThumb := testImage(t, "jpeg", 256, 256, 2, 0)
	broken := []byte("this is not an image")
	brokenThumb := []byte("neither is this")
	path := buildOldSchemaDB(t, t.TempDir(), 5, []oldArt{
		{1, wide, squashed},
		{2, square, squareThumb},
		{3, broken, brokenThumb},
		{4, wide, nil}, // same cover as track 1, no thumbnail of its own
	})

	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()

	thumb := func(id int64) models.Artwork {
		t.Helper()
		a, err := database.GetTrackArtwork(id, models.ArtThumb)
		if err != nil {
			t.Fatalf("thumbnail of track %d: %v", id, err)
		}
		return a
	}
	if w, h := imageSize(t, thumb(1).Data); w != 256 || h != 128 {
		t.Errorf("thumbnail of the 1200x600 cover is %dx%d, want 256x128", w, h)
	}
	if w, h := imageSize(t, thumb(4).Data); w != 256 || h != 128 {
		t.Errorf("track 4 (same cover) thumbnail is %dx%d, want 256x128", w, h)
	}
	if got := thumb(2).Data; !bytes.Equal(got, squareThumb) {
		t.Errorf("the thumbnail of a square cover was rewritten")
	}
	if got := thumb(3).Data; !bytes.Equal(got, brokenThumb) {
		t.Errorf("a cover that does not decode lost its thumbnail")
	}

	full, err := database.GetTrackArtwork(2, models.ArtFull)
	if err != nil || full.MIME != "image/png" || full.Width != 600 || full.Height != 600 {
		t.Errorf("square cover = %s %dx%d, err %v; want image/png 600x600", full.MIME, full.Width, full.Height, err)
	}
	if full, err := database.GetTrackArtwork(1, models.ArtFull); err != nil || full.MIME != "image/jpeg" || full.Width != 1200 || full.Height != 600 {
		t.Errorf("wide cover = %s %dx%d, err %v; want image/jpeg 1200x600", full.MIME, full.Width, full.Height, err)
	}
	conn := rawDB(t, path)
	if n := countRows(t, conn, "SELECT COUNT(*) FROM artwork"); n != 3 {
		t.Errorf("%d stored images, want 3 (wide, square, broken)", n)
	}
}

// Rows that hold no image, and rows of tracks that no longer exist, add nothing.
func TestMigrationIgnoresEmptyAndOrphanedArtRows(t *testing.T) {
	cover := testImage(t, "jpeg", 64, 64, 7, 0)
	path := buildOldSchemaDB(t, t.TempDir(), 4, []oldArt{
		{1, cover, nil}, // a decodable cover and no thumbnail: one is made
		{2, nil, []byte("thumb only")},
		{3, []byte{}, []byte{}},
		{99, cover, cover}, // the track is gone
	})

	database, err := New(path)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	defer database.Close()

	if _, err := database.GetTrackArtwork(1, models.ArtThumb); err != nil {
		t.Errorf("a thumbnail should have been made for track 1: %v", err)
	}
	for _, id := range []int64{2, 3, 4} {
		if _, err := database.GetTrackArtwork(id, models.ArtFull); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("track %d: err %v, want sql.ErrNoRows (it had no image)", id, err)
		}
	}
	conn := rawDB(t, path)
	if n := countRows(t, conn, "SELECT COUNT(*) FROM artwork"); n != 1 {
		t.Errorf("%d stored images, want 1", n)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL"); n != 1 {
		t.Errorf("%d tracks with art, want 1", n)
	}
	assertNoForeignKeyViolations(t, conn)
}

// The scanner before this release could not decode PNG or GIF covers, and
// stored such a track without one. The first scan after the upgrade reads
// every track that has no cover again, so those covers are found; a track that
// has a cover is not read again. Size is kept, as migration 6 keeps it: a zero
// mtime is enough to make a scan read the file.
func TestMigrationMarksTracksWithoutACoverForRescan(t *testing.T) {
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	path := buildOldSchemaDBAt(t, t.TempDir(), 6, 3, []oldArt{{1, cover, nil}})

	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()

	index, err := database.ScanIndex(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if e := index["/music/1.mp3"]; e.Size != 1001 || e.MtimeNs != 2001 {
		t.Errorf("the track with a cover has size %d and mtime %d, want them kept (1001, 2001)", e.Size, e.MtimeNs)
	}
	for _, p := range []string{"/music/2.mp3", "/music/3.mp3"} {
		if e := index[p]; e.Size == 0 || e.MtimeNs != 0 {
			t.Errorf("%s has size %d and mtime %d, want its size kept and mtime 0 so the next scan reads it", p, e.Size, e.MtimeNs)
		}
	}
}

// A database that is still at version 5 goes through migration 6 first, which
// marks every track for a re-read; the cover migration after it must still
// leave each track with the cover it had.
func TestMigrationFromVersion5KeepsEveryCoverAndMarksTheRest(t *testing.T) {
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	path := buildOldSchemaDB(t, t.TempDir(), 3, []oldArt{{1, cover, nil}, {3, cover, nil}})

	database, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()

	for _, id := range []int64{1, 3} {
		art, err := database.GetTrackArtwork(id, models.ArtFull)
		if err != nil || !bytes.Equal(art.Data, cover) {
			t.Errorf("track %d: cover = %d bytes, err %v, want the cover it had", id, len(art.Data), err)
		}
	}
	if _, err := database.GetTrackArtwork(2, models.ArtFull); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("track 2 has no cover; GetTrackArtwork err = %v, want sql.ErrNoRows", err)
	}
	index, err := database.ScanIndex(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if e := index["/music/2.mp3"]; e.MtimeNs != 0 {
		t.Errorf("the track without a cover has mtime %d, want 0 so the next scan reads it", e.MtimeNs)
	}
}
