package scanner

import (
	"bytes"
	"database/sql"
	"fmt"
	"image"
	"image/color"
	_ "image/jpeg"
	_ "image/png"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// countThumbnails counts the covers a scan decodes and resizes.
func countThumbnails(t *testing.T) *atomic.Int64 {
	t.Helper()
	var n atomic.Int64
	old := thumbnailer
	thumbnailer = func(data []byte) ([]byte, error) {
		n.Add(1)
		return old(data)
	}
	t.Cleanup(func() { thumbnailer = old })
	return &n
}

func (e *env) writeCover(rel, title string, cover []byte) string {
	e.t.Helper()
	path := e.file(rel)
	testmedia.Write(e.t, path, testmedia.MP3{Title: title, Artist: "Artist", Album: "Album", Cover: cover})
	return path
}

func (e *env) artworkRows() int { return e.count("SELECT COUNT(*) FROM artwork") }

func (e *env) tracksWithArt() int {
	return e.count("SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL")
}

// A cold scan decodes and resizes each distinct cover once, however many
// tracks carry it and however many workers meet it at the same time, and
// stores it once.
func TestScanStoresAndResizesEachCoverOnce(t *testing.T) {
	e := newEnv(t)
	coverA, coverB := testmedia.Image(300, 300, 1, false), testmedia.Image(300, 300, 2, true)
	for i := 0; i < 10; i++ {
		e.writeCover(fmt.Sprintf("A/%02d.mp3", i), fmt.Sprintf("A%02d", i), coverA)
	}
	for i := 0; i < 5; i++ {
		e.writeCover(fmt.Sprintf("B/%02d.mp3", i), fmt.Sprintf("B%02d", i), coverB)
	}
	e.writeCover("C/none.mp3", "none", nil)
	resized := countThumbnails(t)

	sum := e.scan(Options{Workers: 8, BatchSize: 3})
	if sum.Added != 16 {
		t.Fatalf("summary = %+v, want 16 added", sum)
	}
	if got := e.artworkRows(); got != 2 {
		t.Errorf("%d stored images, want 2", got)
	}
	if got := e.tracksWithArt(); got != 15 {
		t.Errorf("%d tracks with art, want 15", got)
	}
	if got := resized.Load(); got != 2 {
		t.Errorf("%d covers were decoded and resized, want 2 (one per distinct cover)", got)
	}
	var full []byte
	if err := e.conn.QueryRow("SELECT full FROM artwork WHERE hash = ?", artwork.Hash(coverB)).Scan(&full); err != nil || !bytes.Equal(full, coverB) {
		t.Errorf("the PNG cover was not stored as it was in the file (err %v)", err)
	}
}

// Many workers meeting one new cover at the same moment still resize it once.
func TestOneCoverMetByManyWorkersIsResizedOnce(t *testing.T) {
	e := newEnv(t)
	cover := testmedia.Image(300, 300, 1, false)
	for i := 0; i < 60; i++ {
		e.writeCover(fmt.Sprintf("%02d.mp3", i), fmt.Sprintf("T%02d", i), cover)
	}
	resized := countThumbnails(t)
	e.scan(Options{Workers: 8, BatchSize: 1})
	if got := resized.Load(); got != 1 {
		t.Errorf("%d resizes for one cover, want 1", got)
	}
	if e.artworkRows() != 1 || e.tracksWithArt() != 60 {
		t.Errorf("%d images and %d tracks with art, want 1 and 60", e.artworkRows(), e.tracksWithArt())
	}
}

// A later scan reads a new file's cover but does not resize one that is
// already stored, and adds no second copy of it.
func TestRescanDoesNotResizeCoversAlreadyStored(t *testing.T) {
	e := newEnv(t)
	known, fresh := testmedia.Image(300, 300, 1, false), testmedia.Image(300, 300, 2, false)
	e.writeCover("A/one.mp3", "one", known)
	e.scan(Options{})

	resized := countThumbnails(t)
	e.writeCover("A/two.mp3", "two", known)
	e.writeCover("B/three.mp3", "three", fresh)
	e.writeCover("B/four.mp3", "four", fresh)
	e.scan(Options{})

	if got := resized.Load(); got != 1 {
		t.Errorf("%d covers resized by the second scan, want 1 (only the new one)", got)
	}
	if e.artworkRows() != 2 || e.tracksWithArt() != 4 {
		t.Errorf("%d images and %d tracks with art, want 2 and 4", e.artworkRows(), e.tracksWithArt())
	}
	var hash string
	if err := e.conn.QueryRow("SELECT art_hash FROM tracks WHERE title = 'two'").Scan(&hash); err != nil || hash != artwork.Hash(known) {
		t.Errorf("track two points at %q (err %v), want the stored cover %s", hash, err, artwork.Hash(known))
	}
}

// Changing the cover of a file stores the new image; the old one goes away
// once no track uses it, but not while another track still does.
func TestChangedCoverReplacesTheImageAndPrunesOrphans(t *testing.T) {
	e := newEnv(t)
	shared, alone := testmedia.Image(300, 300, 1, false), testmedia.Image(300, 300, 2, false)
	one := e.writeCover("A/one.mp3", "one", shared)
	e.writeCover("A/two.mp3", "two", shared)
	three := e.writeCover("A/three.mp3", "three", alone)
	touch(t, one, 0)
	touch(t, three, 0)
	e.scan(Options{})
	if e.artworkRows() != 2 {
		t.Fatalf("%d images after the first scan, want 2", e.artworkRows())
	}

	// "one" gets a new cover: the shared image stays for "two". "three" loses
	// its cover: its image is no longer used by anyone.
	renewed := testmedia.Image(300, 300, 3, false)
	e.writeCover("A/one.mp3", "one", renewed)
	touch(t, one, time.Hour)
	e.writeCover("A/three.mp3", "three", nil)
	touch(t, three, time.Hour)
	e.scan(Options{})

	have := map[string]bool{}
	rows, err := e.conn.Query("SELECT hash FROM artwork")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var h string
		if err := rows.Scan(&h); err != nil {
			t.Fatal(err)
		}
		have[h] = true
	}
	want := map[string]bool{artwork.Hash(shared): true, artwork.Hash(renewed): true}
	if fmt.Sprint(have) != fmt.Sprint(want) {
		t.Errorf("stored images = %v, want the shared cover and the renewed one", have)
	}
}

// Criterion: a PNG cover keeps its type, and a 1200x600 cover keeps its shape
// in the thumbnail, all the way from the file in the library.
func TestScanRecordsCoverTypeSizeAndAspectCorrectThumbnail(t *testing.T) {
	e := newEnv(t)
	wide := testmedia.Image(1200, 600, 1, true)
	e.writeCover("A/wide.mp3", "wide", wide)
	e.scan(Options{})

	var mime string
	var w, h int
	var thumb []byte
	if err := e.conn.QueryRow("SELECT mime, width, height, thumb FROM artwork WHERE hash = ?", artwork.Hash(wide)).Scan(&mime, &w, &h, &thumb); err != nil {
		t.Fatal(err)
	}
	if mime != "image/png" || w != 1200 || h != 600 {
		t.Errorf("stored %s %dx%d, want image/png 1200x600", mime, w, h)
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(thumb))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Width != 2*cfg.Height || cfg.Width > 256 {
		t.Errorf("thumbnail is %dx%d, want 2:1 and at most 256 wide", cfg.Width, cfg.Height)
	}
}

// A cover that is not an image still stores its track, without art, as before.
func TestCoverThatDoesNotDecodeStoresTheTrackWithoutArt(t *testing.T) {
	e := newEnv(t)
	e.writeCover("A/broken.mp3", "broken", []byte("\xff\xd8\xff\xe0 this is not a picture"))
	e.writeCover("A/fine.mp3", "fine", testmedia.Image(64, 64, 1, false))
	sum := e.scan(Options{})
	if sum.Added != 2 || sum.Unreadable != 0 {
		t.Errorf("summary = %+v, want both tracks added", sum)
	}
	if e.tracksWithArt() != 1 || e.artworkRows() != 1 {
		t.Errorf("%d tracks with art and %d images, want 1 and 1", e.tracksWithArt(), e.artworkRows())
	}
}

// The scan does not hold on to the cover bytes of every track of an album:
// once an image is stored, the next track with it carries only the hash. The
// observable result is the same rows, so this checks the rows after a
// scan split over many small batches.
func TestScanInManySmallBatchesStoresEachCoverOnce(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 30; i++ {
		e.writeCover(fmt.Sprintf("%02d.mp3", i), fmt.Sprintf("T%02d", i), testmedia.Image(64, 64, i%3, false))
	}
	e.scan(Options{Workers: 4, BatchSize: 2})
	if e.artworkRows() != 3 || e.tracksWithArt() != 30 {
		t.Errorf("%d images, %d tracks with art, want 3 and 30", e.artworkRows(), e.tracksWithArt())
	}
	if got := e.integrity(); got != "ok" {
		t.Errorf("integrity_check = %q", got)
	}
}

// countAccents counts the covers a scan analyses for their accent.
func countAccents(t *testing.T) *atomic.Int64 {
	t.Helper()
	var n atomic.Int64
	old := accenter
	accenter = func(full, thumb []byte) (string, bool) {
		n.Add(1)
		return old(full, thumb)
	}
	t.Cleanup(func() { accenter = old })
	return &n
}

// storedAccent is the accent column of a cover, and whether it is NULL.
func (e *env) storedAccent(cover []byte) (accent string, isNull bool) {
	e.t.Helper()
	var v sql.NullString
	if err := e.conn.QueryRow("SELECT accent FROM artwork WHERE hash = ?", artwork.Hash(cover)).Scan(&v); err != nil {
		e.t.Fatalf("no stored cover: %v", err)
	}
	return v.String, !v.Valid
}

// A scan stores each cover with its accent, worked out the way
// artwork.CoverAccent says, and a cover with no colour with an empty one, so no
// cover a scan stores is left for the backfill.
func TestScanStoresTheAccentOfEachCover(t *testing.T) {
	e := newEnv(t)
	red := testmedia.Solid(300, 300, color.RGBA{200, 30, 30, 255}, false)
	grey := testmedia.Solid(300, 300, color.RGBA{120, 120, 120, 255}, true)
	e.writeCover("A/one.mp3", "one", red)
	e.writeCover("B/two.mp3", "two", grey)
	e.writeCover("C/three.mp3", "three", nil)
	e.scan(Options{})

	thumb, err := artwork.Thumbnail(red)
	if err != nil {
		t.Fatal(err)
	}
	want, ok := artwork.CoverAccent(red, thumb)
	if !ok {
		t.Fatal("the red cover has no accent")
	}
	if got, isNull := e.storedAccent(red); isNull || got != want {
		t.Errorf("red cover: accent %q (null %v), want %q", got, isNull, want)
	}
	if got, isNull := e.storedAccent(grey); isNull || got != "" {
		t.Errorf("grey cover: accent %q (null %v), want an empty one that is not NULL", got, isNull)
	}
	tracks, err := e.db.GetTracks(10, 0)
	if err != nil {
		t.Fatal(err)
	}
	byTitle := map[string]string{}
	for _, tr := range tracks {
		byTitle[tr.Title] = tr.Accent
	}
	if byTitle["one"] != want || byTitle["two"] != "" || byTitle["three"] != "" {
		t.Errorf("track accents = %v, want one: %q and none for the others", byTitle, want)
	}
}

// Each distinct cover is analysed once, however many tracks carry it and
// however many workers meet it at the same moment, and a later scan does not
// analyse a cover that is stored.
func TestScanAnalysesEachCoverOnce(t *testing.T) {
	e := newEnv(t)
	coverA, coverB := testmedia.Image(300, 300, 1, false), testmedia.Image(300, 300, 2, true)
	for i := 0; i < 30; i++ {
		e.writeCover(fmt.Sprintf("A/%02d.mp3", i), fmt.Sprintf("A%02d", i), coverA)
	}
	for i := 0; i < 10; i++ {
		e.writeCover(fmt.Sprintf("B/%02d.mp3", i), fmt.Sprintf("B%02d", i), coverB)
	}
	analysed := countAccents(t)
	e.scan(Options{Workers: 8, BatchSize: 1})
	if got := analysed.Load(); got != 2 {
		t.Errorf("%d covers analysed, want 2 (one per distinct cover)", got)
	}

	analysed.Store(0)
	e.writeCover("A/more.mp3", "more", coverA)
	e.scan(Options{})
	if got := analysed.Load(); got != 0 {
		t.Errorf("%d covers analysed by a scan that found only a stored cover, want 0", got)
	}
}
