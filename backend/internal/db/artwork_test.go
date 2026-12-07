package db

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func artTrack(path string, art, thumb []byte) NewTrack {
	nt := track(path)
	nt.Art, nt.Thumbnail = art, thumb
	return nt
}

func upsert(t *testing.T, database *DB, tracks ...NewTrack) []int64 {
	t.Helper()
	ids, err := database.UpsertTracks(context.Background(), tracks, time.Now())
	if err != nil {
		t.Fatalf("UpsertTracks: %v", err)
	}
	return ids
}

func countArtwork(t *testing.T, path string) int {
	t.Helper()
	return countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM artwork")
}

// Ten tracks of one album carry the same cover: it is stored once, and every
// track resolves to it.
func TestTracksWithTheSameCoverShareOneStoredImage(t *testing.T) {
	database, path := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 4<<10)
	thumb := testImage(t, "jpeg", 16, 16, 1, 0)
	var tracks []NewTrack
	for i := 0; i < 10; i++ {
		tracks = append(tracks, artTrack(fmt.Sprintf("/music/%d.mp3", i), cover, thumb))
	}
	ids := upsert(t, database, tracks...)

	if n := countArtwork(t, path); n != 1 {
		t.Errorf("%d stored images for 10 tracks with one cover, want 1", n)
	}
	hash := artwork.Hash(cover)
	for _, id := range ids {
		full, err := database.GetTrackArtwork(id, models.ArtFull)
		if err != nil || !bytes.Equal(full.Data, cover) || full.Hash != hash {
			t.Fatalf("track %d: hash %q, err %v; want the cover under hash %s", id, full.Hash, err, hash)
		}
		small, err := database.GetTrackArtwork(id, models.ArtThumb)
		if err != nil || !bytes.Equal(small.Data, thumb) || small.Hash != hash {
			t.Fatalf("track %d thumbnail: hash %q, err %v", id, small.Hash, err)
		}
	}
	// The same through InsertTrack.
	id, _, err := database.InsertTrack(artTrack("/music/other.mp3", cover, thumb))
	if err != nil {
		t.Fatal(err)
	}
	if a, err := database.GetTrackArtwork(id, models.ArtFull); err != nil || a.Hash != hash {
		t.Errorf("InsertTrack art hash = %q, err %v, want %s", a.Hash, err, hash)
	}
	if n := countArtwork(t, path); n != 1 {
		t.Errorf("%d stored images after InsertTrack, want 1", n)
	}
}

func TestArtworkRecordsTypeAndSize(t *testing.T) {
	database, _ := openTestDB(t)
	pngCover := testImage(t, "png", 600, 300, 1, 0)
	ids := upsert(t, database, artTrack("/music/a.mp3", pngCover, []byte("thumb")))
	art, err := database.GetArtwork(artwork.Hash(pngCover), models.ArtFull)
	if err != nil {
		t.Fatal(err)
	}
	if art.MIME != "image/png" || art.Width != 600 || art.Height != 300 || !bytes.Equal(art.Data, pngCover) {
		t.Errorf("artwork = %s %dx%d (%d bytes), want image/png 600x300", art.MIME, art.Width, art.Height, len(art.Data))
	}
	byTrack, err := database.GetTrackArtwork(ids[0], models.ArtFull)
	if err != nil || byTrack.MIME != "image/png" {
		t.Errorf("by track: %s, err %v", byTrack.MIME, err)
	}
}

func TestGetArtworkByHash(t *testing.T) {
	database, _ := openTestDB(t)
	cover, thumb := testImage(t, "jpeg", 64, 64, 1, 0), testImage(t, "jpeg", 16, 16, 1, 0)
	upsert(t, database, artTrack("/music/a.mp3", cover, thumb))
	hash := artwork.Hash(cover)

	if a, err := database.GetArtwork(hash, models.ArtFull); err != nil || !bytes.Equal(a.Data, cover) || a.Hash != hash {
		t.Errorf("full: err %v", err)
	}
	if a, err := database.GetArtwork(hash, models.ArtThumb); err != nil || !bytes.Equal(a.Data, thumb) {
		t.Errorf("thumb: err %v", err)
	}
	if _, err := database.GetArtwork(artwork.Hash([]byte("nothing")), models.ArtFull); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("unknown hash: err %v, want sql.ErrNoRows", err)
	}
}

// A thumbnail that could not be made is stored empty and reads as missing, so
// a client is never sent zero bytes as an image.
func TestEmptyThumbnailReadsAsMissing(t *testing.T) {
	database, _ := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	ids := upsert(t, database, artTrack("/music/a.mp3", cover, nil))
	if _, err := database.GetTrackArtwork(ids[0], models.ArtFull); err != nil {
		t.Fatalf("full: %v", err)
	}
	if _, err := database.GetTrackArtwork(ids[0], models.ArtThumb); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("thumb: err %v, want sql.ErrNoRows", err)
	}
}

func TestChangingOneTracksCoverLeavesTheOthers(t *testing.T) {
	database, path := openTestDB(t)
	a, b := testImage(t, "jpeg", 64, 64, 1, 0), testImage(t, "jpeg", 64, 64, 2, 0)
	ids := upsert(t, database,
		artTrack("/music/1.mp3", a, []byte("ta")),
		artTrack("/music/2.mp3", a, []byte("ta")),
		artTrack("/music/3.mp3", a, []byte("ta")))

	upsert(t, database, artTrack("/music/2.mp3", b, []byte("tb")))
	for i, want := range [][]byte{a, b, a} {
		got, err := database.GetTrackArtwork(ids[i], models.ArtFull)
		if err != nil || !bytes.Equal(got.Data, want) {
			t.Errorf("track %d after the change: err %v, wrong image", ids[i], err)
		}
	}
	// Nothing is lost while any track still uses the old image, and the old
	// image is not deleted behind the scan's back either.
	if n := countArtwork(t, path); n != 2 {
		t.Errorf("%d stored images, want 2", n)
	}
}

func TestRemovingACoverClearsTheTrack(t *testing.T) {
	database, _ := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	ids := upsert(t, database, artTrack("/music/1.mp3", cover, []byte("t")))
	upsert(t, database, artTrack("/music/1.mp3", nil, nil))
	if _, err := database.GetTrackArtwork(ids[0], models.ArtFull); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("err %v, want sql.ErrNoRows after the cover was removed", err)
	}
	tr, err := database.GetTrack(ids[0])
	if err != nil || tr.ArtHash != "" {
		t.Errorf("ArtHash = %q, err %v, want empty", tr.ArtHash, err)
	}
}

func TestPruneArtworkRemovesOnlyImagesNoTrackUses(t *testing.T) {
	database, path := openTestDB(t)
	a, b, c := testImage(t, "jpeg", 64, 64, 1, 0), testImage(t, "jpeg", 64, 64, 2, 0), testImage(t, "jpeg", 64, 64, 3, 0)
	ids := upsert(t, database,
		artTrack("/music/1.mp3", a, []byte("t")),
		artTrack("/music/2.mp3", a, []byte("t")),
		artTrack("/music/3.mp3", b, []byte("t")),
		artTrack("/music/4.mp3", c, []byte("t")))
	// 1 and 2 share a; 3 moves from b to c's twin; 4 loses c.
	upsert(t, database, artTrack("/music/3.mp3", a, []byte("t")), artTrack("/music/4.mp3", nil, nil))
	// A hidden (missing) track still holds its cover.
	if err := database.MarkMissing(context.Background(), []int64{ids[0]}, time.Now()); err != nil {
		t.Fatal(err)
	}

	n, err := database.PruneArtwork(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Errorf("PruneArtwork removed %d images, want 2 (b and c)", n)
	}
	if got := countArtwork(t, path); got != 1 {
		t.Errorf("%d images left, want 1", got)
	}
	for _, id := range ids[:3] {
		if _, err := database.GetTrackArtwork(id, models.ArtFull); err != nil && id != ids[0] {
			t.Errorf("track %d lost its art by pruning: %v", id, err)
		}
	}
	if n, err := database.PruneArtwork(context.Background()); err != nil || n != 0 {
		t.Errorf("second PruneArtwork = %d, %v, want 0 nil", n, err)
	}
}

func TestArtworkHashesListsStoredImages(t *testing.T) {
	database, _ := openTestDB(t)
	a, b := testImage(t, "jpeg", 64, 64, 1, 0), testImage(t, "jpeg", 64, 64, 2, 0)
	upsert(t, database, artTrack("/music/1.mp3", a, []byte("t")), artTrack("/music/2.mp3", b, []byte("t")), track("/music/3.mp3"))
	got, err := database.ArtworkHashes(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 {
		t.Fatalf("ArtworkHashes = %v, want 2", got)
	}
	for _, c := range [][]byte{a, b} {
		if _, ok := got[artwork.Hash(c)]; !ok {
			t.Errorf("hash %s missing", artwork.Hash(c))
		}
	}
}

// A track can point at an image that is already stored without carrying its
// bytes, which is how a scan avoids reading and resizing a cover twice.
func TestTrackCanReferenceStoredArtwork(t *testing.T) {
	database, path := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	upsert(t, database, artTrack("/music/1.mp3", cover, []byte("t")))

	nt := track("/music/2.mp3")
	nt.ArtRef = artwork.Hash(cover)
	ids := upsert(t, database, nt)
	got, err := database.GetTrackArtwork(ids[0], models.ArtFull)
	if err != nil || !bytes.Equal(got.Data, cover) {
		t.Fatalf("referenced art: err %v", err)
	}
	if n := countArtwork(t, path); n != 1 {
		t.Errorf("%d stored images, want 1", n)
	}
}

func TestReferencingMissingArtworkFailsTheBatchCleanly(t *testing.T) {
	database, path := openTestDB(t)
	nt := track("/music/1.mp3")
	nt.ArtRef = artwork.Hash([]byte("never stored"))
	_, err := database.UpsertTracks(context.Background(), []NewTrack{track("/music/0.mp3"), nt}, time.Now())
	if err == nil {
		t.Fatal("UpsertTracks accepted a reference to artwork that is not stored")
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM tracks"); n != 0 {
		t.Errorf("%d tracks stored from the failed batch, want 0", n)
	}
}

// Every query that returns tracks reports the art hash, so a client can build
// the hash URL from any list.
func TestEveryTrackListCarriesTheArtHash(t *testing.T) {
	database, _ := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	want := artwork.Hash(cover)
	nt := artTrack("/music/Artist/Album/1.mp3", cover, []byte("t"))
	nt.Artist, nt.Album, nt.Title = "Artist", "Album", "Song"
	ids := upsert(t, database, nt)
	pid := testOwnerPlaylist(t, database, ids[0])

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
	}
	for name, list := range lists {
		got, err := list()
		if err != nil || len(got) != 1 {
			t.Errorf("%s: %d tracks, err %v", name, len(got), err)
			continue
		}
		if got[0].ArtHash != want {
			t.Errorf("%s: ArtHash = %q, want %q", name, got[0].ArtHash, want)
		}
	}
}

func testOwnerPlaylist(t *testing.T, database *DB, trackID int64) int64 {
	t.Helper()
	pid, err := database.CreatePlaylist(testOwner(t, database), "P")
	if err != nil {
		t.Fatal(err)
	}
	if err := database.AddTrackToPlaylist(pid, trackID); err != nil {
		t.Fatal(err)
	}
	return pid
}

// A track with no cover reports an empty hash, which JSON leaves out.
func TestTrackWithoutCoverHasNoArtHash(t *testing.T) {
	database, _ := openTestDB(t)
	ids := upsert(t, database, track("/music/1.mp3"))
	tr, err := database.GetTrack(ids[0])
	if err != nil || tr.ArtHash != "" {
		t.Errorf("ArtHash = %q, err %v, want empty", tr.ArtHash, err)
	}
}

// The art of a missing track is hidden along with the track, as before.
func TestArtOfAMissingTrackIsHidden(t *testing.T) {
	database, _ := openTestDB(t)
	cover := testImage(t, "jpeg", 64, 64, 1, 0)
	ids := upsert(t, database, artTrack("/music/1.mp3", cover, []byte("t")))
	if err := database.MarkMissing(context.Background(), ids, time.Now()); err != nil {
		t.Fatal(err)
	}
	for _, size := range []models.ArtSize{models.ArtFull, models.ArtThumb} {
		if _, err := database.GetTrackArtwork(ids[0], size); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("size %v: err %v, want sql.ErrNoRows", size, err)
		}
	}
}
