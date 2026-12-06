package api

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// newTestServer serves the API over HTTP so requests can run concurrently.
func newTestServer(t *testing.T) (*httptest.Server, *testEnv) {
	t.Helper()
	e := newEnv(t)
	srv := httptest.NewServer(e.authed())
	t.Cleanup(func() {
		srv.Close()
		e.store.Close()
	})
	return srv, e
}

func postJSON(t *testing.T, url, body string) (*http.Response, []byte) {
	t.Helper()
	resp, err := http.Post(url, "application/json", strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	return resp, b
}

func TestCreateDuplicatePlaylistReturns409(t *testing.T) {
	srv, _ := newTestServer(t)

	resp, body := postJSON(t, srv.URL+"/playlists", `{"name":"X"}`)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("first create: %d %s", resp.StatusCode, body)
	}
	var created struct{ ID int64 }
	if err := json.Unmarshal(body, &created); err != nil || created.ID == 0 {
		t.Fatalf("first create body %q: %v", body, err)
	}

	resp, body = postJSON(t, srv.URL+"/playlists", `{"name":"X"}`)
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("duplicate create: status %d, want 409", resp.StatusCode)
	}
	if bytes.Contains(body, []byte(`"id"`)) {
		t.Errorf("duplicate create returned an id: %s", body)
	}

	resp, err := http.Get(srv.URL + "/playlists")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var playlists []models.Playlist
	if err := json.NewDecoder(resp.Body).Decode(&playlists); err != nil {
		t.Fatal(err)
	}
	if len(playlists) != 1 || playlists[0].ID != created.ID {
		t.Errorf("playlists = %+v, want only id %d", playlists, created.ID)
	}
}

// startScanLoad writes tracks and art the way the scanner does, one file at
// a time, until stop is closed. It returns a channel that reports the first
// write error, or closes when the load stops.
func startScanLoad(t *testing.T, database *db.DB, stop <-chan struct{}) <-chan error {
	t.Helper()
	art := make([]byte, 160<<10)
	thumb := make([]byte, 13<<10)
	done := make(chan error, 1)
	go func() {
		defer close(done)
		for i := 0; ; i++ {
			select {
			case <-stop:
				return
			default:
			}
			path := fmt.Sprintf("/music/Artist %d/Album %d/%02d - Track %d.mp3", i/20, i/10, i%10+1, i%10+1)
			_, _, err := database.InsertTrack(db.NewTrack{Track: models.Track{
				Title: fmt.Sprintf("Track %d of album %d", i%10+1, i/10), Artist: fmt.Sprintf("Artist %d", i/20),
				Album: fmt.Sprintf("Album %d", i/10), Path: path, Year: 1970 + i%56, Duration: 20,
			}, Art: art, Thumbnail: thumb})
			if err != nil {
				done <- err
				return
			}
		}
	}()
	return done
}

func TestEndpointsDuringScan(t *testing.T) {
	srv, e := newTestServer(t)
	database := e.store

	audio := e.addFile("seed.mp3", bytes.Repeat([]byte{0xFF, 0xFB, 0x90, 0x00}, 4096))
	seed, _, err := database.InsertTrack(db.NewTrack{Track: models.Track{Title: "Track seed", Artist: "A", Album: "B", Path: audio}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.CreatePlaylist(e.admin.ID, "P"); err != nil {
		t.Fatal(err)
	}

	stop := make(chan struct{})
	scanErr := startScanLoad(t, database, stop)

	paths := []string{
		"/tracks?limit=20&offset=0",
		"/tracks/search?q=Track",
		"/albums",
		"/playlists",
		fmt.Sprintf("/tracks/%d/stream", seed),
	}
	type result struct {
		path string
		code int
		body string
	}
	results := make(chan result, 50*len(paths))
	var wg sync.WaitGroup
	for _, p := range paths {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 50; i++ {
				resp, err := http.Get(srv.URL + p)
				if err != nil {
					results <- result{p, 0, err.Error()}
					continue
				}
				b, _ := io.ReadAll(resp.Body)
				resp.Body.Close()
				if resp.StatusCode != http.StatusOK {
					results <- result{p, resp.StatusCode, strings.TrimSpace(string(b))}
				} else {
					results <- result{p, 200, ""}
				}
			}
		}()
	}
	wg.Wait()
	close(stop)
	if err := <-scanErr; err != nil {
		t.Errorf("scan writes failed: %v", err)
	}
	close(results)

	failures := map[string]map[int]int{}
	for r := range results {
		if r.code == http.StatusOK {
			continue
		}
		if failures[r.path] == nil {
			failures[r.path] = map[int]int{}
		}
		failures[r.path][r.code]++
		if failures[r.path][r.code] == 1 {
			t.Logf("%s -> %d %q", r.path, r.code, r.body)
		}
	}
	for p, codes := range failures {
		t.Errorf("%s: non-200 responses during scan: %v", p, codes)
	}

	tracks, err := database.GetTracks(2, 0)
	if err != nil || len(tracks) < 2 {
		t.Errorf("scan load wrote nothing (err=%v); the requests did not overlap a scan", err)
	}
}

func TestAddToPlaylistDuringScan(t *testing.T) {
	srv, e := newTestServer(t)
	database := e.store
	playlistID, err := database.CreatePlaylist(e.admin.ID, "During scan")
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for i := 0; i < 100; i++ {
		id, _, err := database.InsertTrack(db.NewTrack{Track: models.Track{Title: "t", Artist: "a", Album: "b", Path: fmt.Sprintf("/fav/%03d.mp3", i)}})
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}

	stop := make(chan struct{})
	scanErr := startScanLoad(t, database, stop)
	var failed []string
	for _, id := range ids {
		resp, body := postJSON(t, fmt.Sprintf("%s/playlists/%d/tracks", srv.URL, playlistID), fmt.Sprintf(`{"track_id":%d}`, id))
		if resp.StatusCode != http.StatusNoContent {
			failed = append(failed, fmt.Sprintf("%d %s", resp.StatusCode, strings.TrimSpace(string(body))))
		}
	}
	close(stop)
	if err := <-scanErr; err != nil {
		t.Errorf("scan writes failed: %v", err)
	}
	if len(failed) > 0 {
		t.Fatalf("%d of 100 adds failed during the scan; first: %s", len(failed), failed[0])
	}

	resp, err := http.Get(fmt.Sprintf("%s/playlists/%d/tracks?limit=200", srv.URL, playlistID))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var got []models.Track
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatal(err)
	}
	if len(got) != len(ids) {
		t.Fatalf("playlist has %d tracks, want %d", len(got), len(ids))
	}
	for i := range ids {
		if got[i].ID != ids[i] {
			t.Errorf("position %d holds track %d, want %d", i, got[i].ID, ids[i])
		}
	}
}

// staleExistsStore lets every playlist through the access check, as a check
// that ran just before the playlist was deleted would.
type staleExistsStore struct{ Store }

func (staleExistsStore) PlaylistAccess(int64, int64) (bool, error) { return false, nil }

// A playlist deleted between the handler's existence check and the insert is
// still a 404, not a 500.
func TestAddToPlaylistDeletedDuringRequestIs404(t *testing.T) {
	e := newEnv(t, withStore(func(d *db.DB) Store { return staleExistsStore{d} }))
	tid := e.addTrack(models.Track{Title: "Song"})
	pid := e.addPlaylist("P")
	if err := e.store.DeletePlaylist(pid); err != nil {
		t.Fatal(err)
	}
	rec := e.do("POST", fmt.Sprintf("/playlists/%d/tracks", pid), strings.NewReader(fmt.Sprintf(`{"track_id":%d}`, tid)))
	assertError(t, rec, http.StatusNotFound, "not_found")
}

func getStatus(t *testing.T, url string) int {
	t.Helper()
	resp, err := http.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	return resp.StatusCode
}

// TestTrackLookupsReport404OnlyForMissingRows checks that a database failure
// is reported as a server error, not as a missing track.
func TestTrackLookupsReport404OnlyForMissingRows(t *testing.T) {
	srv, e := newTestServer(t)
	database := e.store
	id, _, err := database.InsertTrack(db.NewTrack{Track: models.Track{Title: "t", Artist: "a", Album: "b", Path: "/music/t.mp3"}})
	if err != nil {
		t.Fatal(err)
	}
	paths := []string{"/tracks/%d/stream", "/tracks/%d/art", "/tracks/%d/art/thumbnail"}

	for _, p := range paths {
		if got := getStatus(t, srv.URL+fmt.Sprintf(p, id+100)); got != http.StatusNotFound {
			t.Errorf("GET %s for a missing track: %d, want 404", p, got)
		}
	}
	if err := database.Close(); err != nil {
		t.Fatal(err)
	}
	for _, p := range paths {
		if got := getStatus(t, srv.URL+fmt.Sprintf(p, id)); got != http.StatusInternalServerError {
			t.Errorf("GET %s with the database unavailable: %d, want 500", p, got)
		}
	}
}
