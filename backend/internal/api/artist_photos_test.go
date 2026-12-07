package api

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artistphoto"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// photoSource is the outside photo service, standing in for the network: it
// knows a few artists, counts what it is asked, and can be held up.
type photoSource struct {
	mu      sync.Mutex
	known   map[string]artistphoto.Candidate
	picture []byte
	asked   []string
	gate    chan struct{}
}

func newPhotoSource(t *testing.T, names ...string) *photoSource {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 200, 200))
	for x := 0; x < 200; x++ {
		for y := 0; y < 200; y++ {
			img.Set(x, y, color.RGBA{R: uint8(x), G: uint8(y), B: 40, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	s := &photoSource{known: map[string]artistphoto.Candidate{}, picture: buf.Bytes()}
	for _, n := range names {
		s.known[n] = artistphoto.Candidate{
			ID: "id-" + n, Name: n, Fans: 1_000_000,
			PictureURL: "https://cdn-images.dzcdn.net/images/artist/" + n + "/500x500-000000-80-0-0.jpg",
		}
	}
	return s
}

func (s *photoSource) SearchArtists(ctx context.Context, name string) ([]artistphoto.Candidate, error) {
	s.mu.Lock()
	s.asked = append(s.asked, name)
	gate := s.gate
	c, ok := s.known[name]
	s.mu.Unlock()
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	if !ok {
		return nil, nil
	}
	return []artistphoto.Candidate{c}, nil
}

func (s *photoSource) FetchImage(context.Context, string) ([]byte, error) { return s.picture, nil }

func (s *photoSource) calls() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.asked)
}

// withArtistPhotos gives the router an artist photo service over the test
// database and the given photo source. The photos are kept in a temporary folder.
func withArtistPhotos(t *testing.T, src artistphoto.Source) envOption {
	return func(c *envConfig) {
		svc := artistphoto.New(artistphoto.Options{
			Store:  c.Store.(*db.DB),
			Source: src,
			Dir:    filepath.Join(c.MusicDir, "..", "artist-photos"),
			Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
		})
		t.Cleanup(svc.Close)
		c.ArtistPhotos = svc
	}
}

type photosReply struct {
	Enabled   bool    `json:"enabled"`
	State     string  `json:"state"`
	Artists   int     `json:"artists"`
	Found     int     `json:"found"`
	Missing   int     `json:"missing"`
	Pending   int     `json:"pending"`
	LastRunAt *string `json:"last_run_at"`
	LastError *string `json:"last_error"`
	Status    string  `json:"status"`
}

func decodePhotos(t *testing.T, rec *httptest.ResponseRecorder, want int) photosReply {
	t.Helper()
	if rec.Code != want {
		t.Fatalf("status = %d, want %d; body %s", rec.Code, want, rec.Body.String())
	}
	var r photosReply
	if err := json.Unmarshal(rec.Body.Bytes(), &r); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return r
}

// waitIdle polls the status until the run has finished.
func (e *testEnv) waitPhotosIdle() photosReply {
	e.t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		r := decodePhotos(e.t, e.get("/api/v1/artist-photos"), http.StatusOK)
		if r.State == "idle" {
			return r
		}
		if time.Now().After(deadline) {
			e.t.Fatal("the run did not finish")
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func (e *testEnv) addArtist(name string, tracks int) {
	e.t.Helper()
	for i := 0; i < tracks; i++ {
		e.addTrack(models.Track{Title: name + " song " + string(rune('a'+i)), Artist: name, Album: name + " album"})
	}
}

func TestArtistPhotosAreOffOnANewServerAndAskNothing(t *testing.T) {
	src := newPhotoSource(t, "Adele")
	e := newEnv(t, withArtistPhotos(t, src))
	e.addArtist("Adele", 6)

	r := decodePhotos(t, e.get("/api/v1/artist-photos"), http.StatusOK)
	if r.Enabled || r.State != "idle" || r.Artists != 1 || r.Found != 0 || r.Pending != 1 {
		t.Errorf("status = %+v, want off, idle, one artist still to do", r)
	}
	// Using the library does not turn it on: nothing is asked.
	e.get("/api/v1/artists")
	e.get("/artists")
	if rec := e.postJSON("/scan", ""); rec.Code != http.StatusOK {
		t.Fatalf("scan: %d", rec.Code)
	}
	time.Sleep(30 * time.Millisecond)
	if n := src.calls(); n != 0 {
		t.Errorf("%d requests to the photo service while the setting is off", n)
	}
}

func TestOnlyAnAdminMayReadOrChangeTheArtistPhotoSetting(t *testing.T) {
	e := newEnv(t, withArtistPhotos(t, newPhotoSource(t)))
	_, member := e.newAccount("sam", "member-password-1", models.RoleUser)
	for _, c := range []struct{ method, path, body string }{
		{"GET", "/api/v1/artist-photos", ""},
		{"PUT", "/api/v1/artist-photos", `{"enabled":true}`},
		{"POST", "/api/v1/artist-photos/refresh", ""},
	} {
		rec := e.sendJSON(c.method, c.path, c.body, bearer(member)...)
		assertError(t, rec, http.StatusForbidden, "forbidden")
	}
	if on, _ := e.store.ArtistPhotosEnabled(); on {
		t.Error("a member turned the setting on")
	}
}

func TestAdminTurnsArtistPhotosOnAndTheArtistsGetTheirPhotos(t *testing.T) {
	src := newPhotoSource(t, "Adele")
	e := newEnv(t, withArtistPhotos(t, src))
	e.addArtist("Adele", 6)
	e.addArtist("Nobody Known", 6)

	r := decodePhotos(t, e.sendJSON("PUT", "/api/v1/artist-photos", `{"enabled":true}`), http.StatusOK)
	if !r.Enabled {
		t.Fatalf("PUT reply = %+v, want enabled", r)
	}
	r = e.waitPhotosIdle()
	if !r.Enabled || r.Found != 1 || r.Missing != 1 || r.Pending != 0 || r.LastRunAt == nil || r.LastError != nil {
		t.Fatalf("status after the run = %+v, want 1 found and 1 missing", r)
	}
	if on, _ := e.store.ArtistPhotosEnabled(); !on {
		t.Error("the setting was not saved")
	}

	// The artist lists, in both trees, name the photo of the artist that has one.
	var v1 struct {
		Items []models.ArtistGroup `json:"items"`
	}
	if err := json.Unmarshal(e.get("/api/v1/artists").Body.Bytes(), &v1); err != nil {
		t.Fatal(err)
	}
	var bare []models.ArtistGroup
	if err := json.Unmarshal(e.get("/artists").Body.Bytes(), &bare); err != nil {
		t.Fatal(err)
	}
	for name, list := range map[string][]models.ArtistGroup{"/api/v1/artists": v1.Items, "/artists": bare} {
		got := map[string]string{}
		for _, a := range list {
			got[a.Artist] = a.PhotoHash
		}
		if len(got["Adele"]) != 64 || got["Nobody Known"] != "" || len(got) != 2 {
			t.Errorf("%s photos = %v, want a hash for Adele only", name, got)
		}
	}
	if strings.Contains(e.get("/artists").Body.String(), `"photo_hash":""`) {
		t.Error("an artist without a photo has an empty photo_hash: it should be left out")
	}
}

func TestTheSettingRejectsABodyThatIsNotOneBoolean(t *testing.T) {
	e := newEnv(t, withArtistPhotos(t, newPhotoSource(t)))
	for _, body := range []string{``, `{}`, `{"enabled":"yes"}`, `{"enabled":1}`, `[]`, `{"enabled":true,"extra":1}`, `not json`} {
		rec := e.sendJSON("PUT", "/api/v1/artist-photos", body)
		assertError(t, rec, http.StatusBadRequest, "bad_request")
	}
	if on, _ := e.store.ArtistPhotosEnabled(); on {
		t.Error("a bad body turned the setting on")
	}
}

func TestRefreshNeedsTheSettingOnAndRunsOneAtATime(t *testing.T) {
	src := newPhotoSource(t, "Adele")
	e := newEnv(t, withArtistPhotos(t, src))
	e.addArtist("Adele", 6)

	assertError(t, e.postJSON("/api/v1/artist-photos/refresh", ""), http.StatusConflict, "artist_photos_off")
	if n := src.calls(); n != 0 {
		t.Fatalf("%d requests went out for a refresh while off", n)
	}

	src.gate = make(chan struct{})
	e.sendJSON("PUT", "/api/v1/artist-photos", `{"enabled":true}`)
	deadline := time.Now().Add(5 * time.Second)
	for src.calls() == 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	r := decodePhotos(t, e.postJSON("/api/v1/artist-photos/refresh", ""), http.StatusOK)
	if r.State != "running" || r.Status != "already running" {
		t.Errorf("a refresh during a run = %+v, want it reported as already running", r)
	}
	close(src.gate)
	e.waitPhotosIdle()

	r = decodePhotos(t, e.postJSON("/api/v1/artist-photos/refresh", ""), http.StatusOK)
	if r.Status != "refresh started" {
		t.Errorf("a refresh after the run = %+v, want it started", r)
	}
	e.waitPhotosIdle()
}

func TestServedPhotoHasTheHeadersOfAnImmutableImage(t *testing.T) {
	src := newPhotoSource(t, "Adele")
	e := newEnv(t, withArtistPhotos(t, src))
	e.addArtist("Adele", 6)
	e.sendJSON("PUT", "/api/v1/artist-photos", `{"enabled":true}`)
	e.waitPhotosIdle()
	artists, err := e.store.GetArtists()
	if err != nil || len(artists) != 1 {
		t.Fatal(artists, err)
	}
	hash := artists[0].PhotoHash

	// Any signed-in user may fetch it, not only an admin.
	_, member := e.newAccount("sam", "member-password-1", models.RoleUser)
	rec := e.get("/api/v1/artist-photos/"+hash, bearer(member)...)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d; body %q", rec.Code, rec.Body.String())
	}
	if !bytes.Equal(rec.Body.Bytes(), src.picture) {
		t.Error("the body is not the cached picture")
	}
	if got := rec.Header().Get("Content-Type"); got != "image/jpeg" {
		t.Errorf("Content-Type = %q", got)
	}
	if got := rec.Header().Get("Cache-Control"); got != "private, max-age=31536000, immutable" {
		t.Errorf("Cache-Control = %q: the hash names the content, so it never changes, and the library is for signed-in users", got)
	}
	etag := rec.Header().Get("ETag")
	if etag != `"`+hash+`"` {
		t.Errorf("ETag = %q, want the quoted hash", etag)
	}
	if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q", got)
	}
	if w, h, format := imageDims(t, rec.Body.Bytes()); w != 200 || h != 200 || format != "jpeg" {
		t.Errorf("image = %dx%d %s", w, h, format)
	}

	again := e.get("/api/v1/artist-photos/"+hash, "If-None-Match", etag)
	if again.Code != http.StatusNotModified || again.Body.Len() != 0 {
		t.Errorf("a matching If-None-Match: status %d with %d bytes, want 304 and none", again.Code, again.Body.Len())
	}

	// A signed-out client gets nothing.
	assertError(t, e.get("/api/v1/artist-photos/"+hash, anonymous...), http.StatusUnauthorized, "unauthorized")
}

func TestPhotoRouteRefusesABadHashAndSaysNotFoundForAnUnknownOne(t *testing.T) {
	e := newEnv(t, withArtistPhotos(t, newPhotoSource(t)))
	for _, bad := range []string{"abc", strings.Repeat("A", 64), strings.Repeat("g", 64), strings.Repeat("a", 65), "..%2F..%2Fetc%2Fpasswd"} {
		assertError(t, e.get("/api/v1/artist-photos/"+bad), http.StatusBadRequest, "bad_request")
	}
	assertError(t, e.get("/api/v1/artist-photos/"+strings.Repeat("a", 64)), http.StatusNotFound, "not_found")
}

func TestWithoutAPhotoServiceTheRoutesSayTheyAreUnavailable(t *testing.T) {
	e := newEnv(t) // no service
	assertError(t, e.get("/api/v1/artist-photos"), http.StatusServiceUnavailable, "unavailable")
	assertError(t, e.sendJSON("PUT", "/api/v1/artist-photos", `{"enabled":true}`), http.StatusServiceUnavailable, "unavailable")
	assertError(t, e.postJSON("/api/v1/artist-photos/refresh", ""), http.StatusServiceUnavailable, "unavailable")
	assertError(t, e.get("/api/v1/artist-photos/"+strings.Repeat("a", 64)), http.StatusNotFound, "not_found")
}
