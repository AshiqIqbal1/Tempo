package api

import (
	"bytes"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

func artWidthURL(hash, w string) string { return apiV1 + "/art/" + hash + "?w=" + url.QueryEscape(w) }

// Criterion: given a large cover, when art is requested with w, then the
// cover comes back scaled down to the next step of the ladder at or above w,
// never below what was asked for and never above the top step.
func TestArtWidthServesTheNextStepUp(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"big.mp3": testmedia.Image(1800, 1800, 1, false)})
	_, hash := e.trackArt("big")

	for _, tc := range []struct {
		w    string
		want int
	}{
		{"1", 256}, {"256", 256}, {"257", 512}, {"422", 512}, {"512", 512},
		{"600", 768}, {"768", 768}, {"990", 1024}, {"1024", 1024},
		{"1100", 1536}, {"1536", 1536}, {"4000", 1536},
	} {
		t.Run("w="+tc.w, func(t *testing.T) {
			rec := e.get(artWidthURL(hash, tc.w))
			if rec.Code != http.StatusOK {
				t.Fatalf("GET w=%s = %d: %s", tc.w, rec.Code, rec.Body.String())
			}
			w, h, format := imageDims(t, rec.Body.Bytes())
			if w != tc.want || h != tc.want || format != "jpeg" {
				t.Errorf("w=%s gave a %dx%d %s, want a %dx%d jpeg", tc.w, w, h, format, tc.want, tc.want)
			}
			if got := rec.Header().Get("Content-Type"); got != "image/jpeg" {
				t.Errorf("Content-Type = %q, want image/jpeg", got)
			}
		})
	}
}

func TestArtWidthKeepsTheAspectRatio(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"wide.mp3": testmedia.Image(1200, 600, 1, false)})
	_, hash := e.trackArt("wide")
	w, h, _ := imageDims(t, e.get(artWidthURL(hash, "500")).Body.Bytes())
	if w != 512 || h != 256 {
		t.Errorf("a 1200x600 cover at w=500 is %dx%d, want 512x256", w, h)
	}
}

// The first step is the stored thumbnail: the same bytes, so a client that
// already holds the thumbnail holds that variant too.
func TestArtWidthOfTheFirstStepIsTheThumbnail(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(900, 900, 1, false)})
	_, hash := e.trackArt("a")
	thumb := e.get(artURL(hash, "thumb"))
	for _, w := range []string{"1", "100", "256"} {
		rec := e.get(artWidthURL(hash, w))
		if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), thumb.Body.Bytes()) {
			t.Errorf("w=%s is not the thumbnail (%d, %d bytes vs %d)", w, rec.Code, rec.Body.Len(), thumb.Body.Len())
		}
		if got, want := rec.Header().Get("ETag"), thumb.Header().Get("ETag"); got != want {
			t.Errorf("w=%s ETag = %q, want the thumbnail's %q", w, got, want)
		}
	}
}

// w beats size, so a client can say size=thumb for a server that predates w
// and still get the width it asked for from one that knows it.
func TestArtWidthWinsOverSize(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(1800, 1800, 1, false)})
	_, hash := e.trackArt("a")
	for _, size := range []string{"thumb", "full"} {
		w, _, _ := imageDims(t, e.get(artURL(hash, size)+"&w=512").Body.Bytes())
		if w != 512 {
			t.Errorf("size=%s&w=512 gave width %d, want 512", size, w)
		}
	}
}

// Criterion: a cover that is no larger than the step is never enlarged and
// never re-encoded: the response is the original, with its own type and ETag.
func TestArtWidthLeavesACoverThatIsNotLargerThanTheStep(t *testing.T) {
	e := newEnv(t)
	jpg := testmedia.Image(640, 640, 1, false)
	pngCover := testmedia.Image(640, 640, 2, true)
	e.scanCovers(map[string][]byte{"jpg.mp3": jpg, "png.mp3": pngCover})
	_, jpgHash := e.trackArt("jpg")
	_, pngHash := e.trackArt("png")

	for _, tc := range []struct {
		hash, typ string
		body      []byte
	}{{jpgHash, "image/jpeg", jpg}, {pngHash, "image/png", pngCover}} {
		for _, w := range []string{"768", "1024", "1536", "9999"} {
			rec := e.get(artWidthURL(tc.hash, w))
			if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), tc.body) {
				t.Errorf("%s w=%s: %d, %d bytes, want the original %d bytes", tc.typ, w, rec.Code, rec.Body.Len(), len(tc.body))
			}
			if got := rec.Header().Get("Content-Type"); got != tc.typ {
				t.Errorf("%s w=%s: Content-Type = %q", tc.typ, w, got)
			}
			if got, want := rec.Header().Get("ETag"), `"`+tc.hash+`"`; got != want {
				t.Errorf("%s w=%s: ETag = %q, want the full cover's %q", tc.typ, w, got, want)
			}
		}
	}
	// A smaller step than the cover still resizes it.
	if w, _, _ := imageDims(t, e.get(artWidthURL(jpgHash, "512")).Body.Bytes()); w != 512 {
		t.Errorf("a 640 cover at w=512 has width %d, want 512", w)
	}
}

func TestArtWidthIsImmutableAndRevalidates(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(1200, 1200, 1, false)})
	_, hash := e.trackArt("a")

	seen := map[string]string{}
	for _, w := range []string{"512", "768", "1024"} {
		target := artWidthURL(hash, w)
		first := e.get(target)
		if first.Code != http.StatusOK {
			t.Fatalf("GET %s = %d", target, first.Code)
		}
		etag := first.Header().Get("ETag")
		if !strings.HasPrefix(etag, `"`) || strings.HasPrefix(etag, "W/") || !strings.Contains(etag, hash) {
			t.Fatalf("w=%s ETag = %q, want a strong validator built from the hash", w, etag)
		}
		if other, dup := seen[etag]; dup {
			t.Errorf("w=%s and w=%s share the ETag %s", w, other, etag)
		}
		seen[etag] = w
		cc := first.Header().Get("Cache-Control")
		for _, want := range []string{"immutable", "max-age=31536000", "private"} {
			if !strings.Contains(cc, want) {
				t.Errorf("w=%s Cache-Control = %q, want %q", w, cc, want)
			}
		}
		again := e.get(target, "If-None-Match", etag)
		if again.Code != http.StatusNotModified || again.Body.Len() != 0 {
			t.Errorf("w=%s with If-None-Match = %d (%d bytes), want an empty 304", w, again.Code, again.Body.Len())
		}
		// Another width's validator must not match.
		for other := range seen {
			if other != etag {
				if rec := e.get(target, "If-None-Match", other); rec.Code != http.StatusOK {
					t.Errorf("w=%s matched the validator of another width: %d", w, rec.Code)
				}
			}
		}
	}
}

func TestArtWidthErrors(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(900, 900, 1, false)})
	id, hash := e.trackArt("a")

	for _, w := range []string{"abc", "0", "-1", "-512", "1.5", "5e2", "0x200", " 512", "99999999999999999999"} {
		assertError(t, e.get(artWidthURL(hash, w)), http.StatusBadRequest, "bad_request")
		assertError(t, e.get(fmt.Sprintf("/tracks/%d/art?w=%s", id, url.QueryEscape(w))), http.StatusBadRequest, "bad_request")
	}
	// An empty w is no w: the full cover, as before.
	if rec := e.get(artWidthURL(hash, "")); rec.Code != http.StatusOK || rec.Header().Get("ETag") != `"`+hash+`"` {
		t.Errorf("w= with no value = %d, ETag %q, want the full cover", rec.Code, rec.Header().Get("ETag"))
	}
	assertError(t, e.get(artWidthURL(artwork.Hash([]byte("not stored")), "512")), http.StatusNotFound, "not_found")
	assertError(t, e.get(artWidthURL(hash, "512"), anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.get(fmt.Sprintf("/tracks/%d/art?w=512", id), anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.get("/tracks/999999/art?w=512"), http.StatusNotFound, "not_found")
}

// The per-track routes (the ones the released app and a track without a hash
// use) take w too, serve the bytes of the hash route, and stay revalidated
// rather than immutable because a track's cover can change.
func TestPerTrackArtTakesWidthToo(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(1800, 1800, 1, false)})
	id, hash := e.trackArt("a")
	want := e.get(artWidthURL(hash, "512"))
	if want.Code != http.StatusOK {
		t.Fatal(want.Code)
	}
	for _, target := range []string{
		fmt.Sprintf("/tracks/%d/art?w=512", id),
		fmt.Sprintf("%s/tracks/%d/art?w=512", apiV1, id),
	} {
		rec := e.get(target)
		if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), want.Body.Bytes()) {
			t.Errorf("GET %s = %d, %d bytes; want the %d bytes of the hash route", target, rec.Code, rec.Body.Len(), want.Body.Len())
		}
		if cc := rec.Header().Get("Cache-Control"); cc == "" || strings.Contains(cc, "immutable") {
			t.Errorf("GET %s Cache-Control = %q, want a finite lifetime without immutable", target, cc)
		}
		etag := rec.Header().Get("ETag")
		if etag == "" || etag == `"`+hash+`"` {
			t.Errorf("GET %s ETag = %q, want one that names the width", target, etag)
		}
		if again := e.get(target, "If-None-Match", etag); again.Code != http.StatusNotModified {
			t.Errorf("GET %s with If-None-Match = %d, want 304", target, again.Code)
		}
	}
	// Without w nothing changes: the full cover.
	full := e.get(fmt.Sprintf("/tracks/%d/art", id))
	if w, _, _ := imageDims(t, full.Body.Bytes()); w != 1800 {
		t.Errorf("the per-track route without w is %d wide, want the full 1800", w)
	}
}

// Criterion: a cold start asks for many covers at once, and several phones may
// do it together. Every answer must be the same good image.
func TestArtWidthUnderConcurrentRequests(t *testing.T) {
	e := newEnv(t)
	e.scanCovers(map[string][]byte{"a.mp3": testmedia.Image(1500, 1500, 1, false), "b.mp3": testmedia.Image(1500, 1500, 2, false)})
	_, a := e.trackArt("a")
	_, b := e.trackArt("b")

	var wg sync.WaitGroup
	bodies := make([][]byte, 24)
	for i := range bodies {
		hash, w := a, "512"
		switch i % 3 {
		case 1:
			hash, w = b, "512"
		case 2:
			hash, w = a, "1024"
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			rec := e.get(artWidthURL(hash, w))
			if rec.Code != http.StatusOK {
				t.Errorf("request %d = %d", i, rec.Code)
				return
			}
			bodies[i] = rec.Body.Bytes()
		}()
	}
	wg.Wait()
	for i, body := range bodies {
		if len(body) == 0 {
			continue
		}
		w, _, _ := imageDims(t, body)
		wantW := 512
		if i%3 == 2 {
			wantW = 1024
		}
		if w != wantW {
			t.Errorf("request %d is %d wide, want %d", i, w, wantW)
		}
		if first := i % 3; i >= 3 && !bytes.Equal(body, bodies[first]) {
			t.Errorf("request %d differs from request %d for the same cover and width", i, first)
		}
	}
}
