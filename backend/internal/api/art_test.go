package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// scanCovers writes one MP3 per entry (name relative to the music folder, with
// that cover embedded) and scans the folder, the way a real library gets its art.
func (e *testEnv) scanCovers(covers map[string][]byte) {
	e.t.Helper()
	for rel, cover := range covers {
		testmedia.Write(e.t, filepath.Join(e.musicDir, filepath.FromSlash(rel)), testmedia.MP3{
			Title: strings.TrimSuffix(filepath.Base(rel), ".mp3"), Artist: "Artist", Album: "Album", Cover: cover,
		})
	}
	if _, err := scanner.Scan(context.Background(), e.musicDir, e.store, scanner.Options{}); err != nil {
		e.t.Fatalf("scan: %v", err)
	}
}

// trackArt returns the id and art hash of the track with this title.
func (e *testEnv) trackArt(title string) (int64, string) {
	e.t.Helper()
	tracks, err := e.store.GetTracks(500, 0)
	if err != nil {
		e.t.Fatal(err)
	}
	for _, tr := range tracks {
		if tr.Title == title {
			return tr.ID, tr.ArtHash
		}
	}
	e.t.Fatalf("no track titled %q", title)
	return 0, ""
}

func imageDims(t *testing.T, data []byte) (w, h int, format string) {
	t.Helper()
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("response body is not an image: %v", err)
	}
	return cfg.Width, cfg.Height, format
}

func artURL(hash string, size string) string {
	u := apiV1 + "/art/" + hash
	if size != "" {
		u += "?size=" + size
	}
	return u
}

// Criterion: given a PNG cover, when its art is requested, then Content-Type
// is image/png.
func TestArtByHashIsServedWithItsRealType(t *testing.T) {
	e := newEnv(t)
	pngCover := testmedia.Image(600, 600, 1, true)
	jpgCover := testmedia.Image(600, 600, 2, false)
	e.scanCovers(map[string][]byte{"png.mp3": pngCover, "jpg.mp3": jpgCover})
	_, pngHash := e.trackArt("png")
	_, jpgHash := e.trackArt("jpg")

	for _, tc := range []struct {
		hash, want string
		body       []byte
	}{
		{pngHash, "image/png", pngCover},
		{jpgHash, "image/jpeg", jpgCover},
	} {
		for _, target := range []string{artURL(tc.hash, ""), artURL(tc.hash, "full")} {
			rec := e.get(target)
			if rec.Code != http.StatusOK {
				t.Fatalf("GET %s = %d, want 200: %s", target, rec.Code, rec.Body.String())
			}
			if got := rec.Header().Get("Content-Type"); got != tc.want {
				t.Errorf("GET %s Content-Type = %q, want %q", target, got, tc.want)
			}
			if !bytes.Equal(rec.Body.Bytes(), tc.body) {
				t.Errorf("GET %s body is not the cover that was scanned", target)
			}
			if got := rec.Header().Get("Content-Length"); got != strconv.Itoa(len(tc.body)) {
				t.Errorf("GET %s Content-Length = %q, want %d", target, got, len(tc.body))
			}
		}
	}
	// The thumbnail of a PNG is a JPEG, and says so.
	rec := e.get(artURL(pngHash, "thumb"))
	if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != "image/jpeg" {
		t.Errorf("thumbnail of a PNG: %d %q, want 200 image/jpeg", rec.Code, rec.Header().Get("Content-Type"))
	}
}

// Criterion: given a 1200x600 cover, when its thumbnail is requested, then
// the thumbnail keeps the 2:1 aspect ratio.
func TestThumbnailOfAWideCoverKeepsItsAspectRatio(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"wide.mp3": testmedia.Image(1200, 600, 1, false)})
	id, hash := e.trackArt("wide")

	for name, target := range map[string]string{
		"by hash":     artURL(hash, "thumb"),
		"by track id": fmt.Sprintf("/tracks/%d/art/thumbnail", id),
		"v1 by track": fmt.Sprintf("%s/tracks/%d/art/thumbnail", apiV1, id),
	} {
		rec := e.get(target)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s: GET %s = %d", name, target, rec.Code)
		}
		w, h, _ := imageDims(t, rec.Body.Bytes())
		if w != 2*h {
			t.Errorf("%s: thumbnail is %dx%d, want 2:1", name, w, h)
		}
		if w > 256 || h > 256 || w < 2 {
			t.Errorf("%s: thumbnail is %dx%d, want it to fit in 256x256", name, w, h)
		}
	}
	// The full image is untouched.
	rec := e.get(artURL(hash, "full"))
	if w, h, _ := imageDims(t, rec.Body.Bytes()); w != 1200 || h != 600 {
		t.Errorf("full image is %dx%d, want 1200x600", w, h)
	}
}

// Criterion: given an art URL, when requested twice with If-None-Match set to
// the returned ETag, then the second response is 304, and Cache-Control
// includes immutable.
func TestArtETagAnswers304AndIsImmutable(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(600, 600, 1, true)})
	_, hash := e.trackArt("a")

	for _, size := range []string{"full", "thumb"} {
		t.Run(size, func(t *testing.T) {
			target := artURL(hash, size)
			first := e.get(target)
			if first.Code != http.StatusOK {
				t.Fatalf("first request = %d", first.Code)
			}
			etag := first.Header().Get("ETag")
			if etag == "" || !strings.HasPrefix(etag, `"`) || !strings.HasSuffix(etag, `"`) || strings.HasPrefix(etag, "W/") {
				t.Fatalf("ETag = %q, want a quoted strong validator", etag)
			}
			if !strings.Contains(etag, hash) {
				t.Errorf("ETag %q does not carry the content hash %s", etag, hash)
			}
			cc := first.Header().Get("Cache-Control")
			for _, want := range []string{"immutable", "max-age=31536000"} {
				if !strings.Contains(cc, want) {
					t.Errorf("Cache-Control = %q, want it to include %q", cc, want)
				}
			}

			second := e.get(target, "If-None-Match", etag)
			if second.Code != http.StatusNotModified {
				t.Fatalf("second request with If-None-Match = %d, want 304", second.Code)
			}
			if second.Body.Len() != 0 {
				t.Errorf("304 carries a body of %d bytes", second.Body.Len())
			}
			if got := second.Header().Get("ETag"); got != etag {
				t.Errorf("304 ETag = %q, want %q", got, etag)
			}
			if got := second.Header().Get("Cache-Control"); !strings.Contains(got, "immutable") {
				t.Errorf("304 Cache-Control = %q, want it to include immutable", got)
			}

			// Other forms of the same validator match, a different one does not.
			for _, inm := range []string{"W/" + etag, `"nope", ` + etag, "*"} {
				if rec := e.get(target, "If-None-Match", inm); rec.Code != http.StatusNotModified {
					t.Errorf("If-None-Match: %s = %d, want 304", inm, rec.Code)
				}
			}
			rec := e.get(target, "If-None-Match", `"some-other-validator"`)
			if rec.Code != http.StatusOK || rec.Body.Len() == 0 {
				t.Errorf("a stale validator got %d with %d bytes, want the full 200", rec.Code, rec.Body.Len())
			}
		})
	}
}

// The full image and its thumbnail are different bytes, so they never share a
// validator.
func TestFullAndThumbnailHaveDifferentETags(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(600, 600, 1, false)})
	_, hash := e.trackArt("a")
	full, thumb := e.get(artURL(hash, "full")).Header().Get("ETag"), e.get(artURL(hash, "thumb")).Header().Get("ETag")
	if full == "" || thumb == "" || full == thumb {
		t.Errorf("full ETag %q and thumb ETag %q must both exist and differ", full, thumb)
	}
	if rec := e.get(artURL(hash, "thumb"), "If-None-Match", full); rec.Code != http.StatusOK {
		t.Errorf("the full image's validator matched the thumbnail: %d", rec.Code)
	}
}

func TestArtHeadRequest(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(600, 600, 1, true)})
	_, hash := e.trackArt("a")
	rec := e.do(http.MethodHead, artURL(hash, ""), nil)
	if rec.Code != http.StatusOK || rec.Body.Len() != 0 || rec.Header().Get("Content-Type") != "image/png" || rec.Header().Get("ETag") == "" {
		t.Errorf("HEAD = %d, %d body bytes, %q, ETag %q", rec.Code, rec.Body.Len(), rec.Header().Get("Content-Type"), rec.Header().Get("ETag"))
	}
}

func TestArtErrors(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(600, 600, 1, false)})
	_, hash := e.trackArt("a")

	// An image nobody stored, under a well-formed hash.
	assertError(t, e.get(artURL(artwork.Hash([]byte("not stored")), "")), http.StatusNotFound, "not_found")
	assertError(t, e.get(artURL(artwork.Hash([]byte("not stored")), "thumb")), http.StatusNotFound, "not_found")
	// Things that can never be a hash, and an unknown size.
	for _, target := range []string{
		artURL("abc", ""), artURL(strings.ToUpper(hash), ""), artURL(hash+"0", ""), artURL("..%2F..%2Fetc", ""),
	} {
		assertError(t, e.get(target), http.StatusBadRequest, "bad_request")
	}
	for _, size := range []string{"huge", "THUMB", "256"} {
		assertError(t, e.get(artURL(hash, size)), http.StatusBadRequest, "bad_request")
	}
	// Art is for signed-in users, like every other media route.
	assertError(t, e.get(artURL(hash, ""), anonymous...), http.StatusUnauthorized, "unauthorized")
}

// The routes the released app calls keep working, report the right type, and
// now support validators too. They are not immutable: a track's cover can change.
func TestPerTrackArtRoutesStillWork(t *testing.T) {
	e := newEnv(t)
	pngCover := testmedia.Image(600, 600, 1, true)
	e.scanCovers(map[string][]byte{"a.mp3": pngCover, "b.mp3": pngCover})
	aID, hash := e.trackArt("a")
	bID, _ := e.trackArt("b")

	for _, target := range []string{
		fmt.Sprintf("/tracks/%d/art", aID),
		fmt.Sprintf("%s/tracks/%d/art", apiV1, aID),
		fmt.Sprintf("/tracks/%d/art", bID),
	} {
		rec := e.get(target)
		if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != "image/png" || !bytes.Equal(rec.Body.Bytes(), pngCover) {
			t.Fatalf("GET %s = %d %q", target, rec.Code, rec.Header().Get("Content-Type"))
		}
		if cc := rec.Header().Get("Cache-Control"); cc == "" || strings.Contains(cc, "immutable") {
			t.Errorf("GET %s Cache-Control = %q, want a finite lifetime without immutable", target, cc)
		}
		etag := rec.Header().Get("ETag")
		if etag == "" || !strings.Contains(etag, hash) {
			t.Errorf("GET %s ETag = %q, want one built from the content hash", target, etag)
		}
		if again := e.get(target, "If-None-Match", etag); again.Code != http.StatusNotModified {
			t.Errorf("GET %s with If-None-Match = %d, want 304", target, again.Code)
		}
	}
	// Both tracks resolve to the one stored image.
	if got := e.get(fmt.Sprintf("/tracks/%d/art", aID)).Header().Get("ETag"); got != e.get(fmt.Sprintf("/tracks/%d/art", bID)).Header().Get("ETag") {
		t.Errorf("tracks sharing a cover got different ETags")
	}
}

// Track JSON names the cover by hash, in the old and the v1 lists, and leaves
// the field out for a track without a cover.
func TestTrackJSONCarriesTheArtHash(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"with.mp3": testmedia.Image(64, 64, 1, false)})
	testmedia.Write(t, filepath.Join(e.musicDir, "without.mp3"), testmedia.MP3{Title: "without", Artist: "Artist", Album: "Album"})
	if _, err := scanner.Scan(context.Background(), e.musicDir, e.store, scanner.Options{}); err != nil {
		t.Fatal(err)
	}
	_, hash := e.trackArt("with")
	if len(hash) != 64 {
		t.Fatalf("track hash = %q", hash)
	}

	check := func(name string, tracks []map[string]any) {
		t.Helper()
		seen := 0
		for _, tr := range tracks {
			got, present := tr["art_hash"]
			switch tr["title"] {
			case "with":
				seen++
				if got != hash {
					t.Errorf("%s: art_hash of the track with a cover = %v, want %s", name, got, hash)
				}
			case "without":
				seen++
				if present {
					t.Errorf("%s: a track without a cover has art_hash %v", name, got)
				}
			}
		}
		if seen != 2 {
			t.Errorf("%s: saw %d of the 2 tracks", name, seen)
		}
	}
	check("/tracks", decodeTracks(t, e.get("/tracks?limit=50")))
	check("/tracks/search", decodeTracks(t, e.get("/tracks/search?q=th")))
	check("/albums/tracks", decodeTracks(t, e.get("/albums/tracks?album=Album&artist=Artist")))

	rec := e.get(apiV1 + "/tracks?limit=50")
	var page struct {
		Items []map[string]any `json:"items"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	check("/api/v1/tracks", page.Items)
}

// The cover of a hash is served whether or not any visible track uses it, so
// a client that cached a list a moment ago still gets its images.
func TestArtByHashDoesNotDependOnTheTrack(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(64, 64, 1, false)})
	id, hash := e.trackArt("a")
	if err := e.store.MarkMissing(context.Background(), []int64{id}, e.clock.Now()); err != nil {
		t.Fatal(err)
	}
	if rec := e.get(artURL(hash, "")); rec.Code != http.StatusOK {
		t.Errorf("GET by hash after the track went missing = %d, want 200", rec.Code)
	}
	assertError(t, e.get(fmt.Sprintf("/tracks/%d/art", id)), http.StatusNotFound, "not_found")
}

var _ = httptest.NewRecorder
