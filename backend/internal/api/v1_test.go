package api

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

type pageBody struct {
	Items []map[string]any `json:"items"`
	Next  *string          `json:"next"`
}

// getPage requests a list under /api/v1 and decodes the envelope.
func (e *testEnv) getPage(target string) pageBody {
	e.t.Helper()
	rec := e.get(target)
	if rec.Code != http.StatusOK {
		e.t.Fatalf("GET %s: status = %d, body %s", target, rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		e.t.Fatalf("GET %s: Content-Type = %q", target, ct)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(rec.Body.Bytes(), &raw); err != nil {
		e.t.Fatalf("GET %s: %q is not a JSON object: %v", target, rec.Body.String(), err)
	}
	keys := make([]string, 0, len(raw))
	for k := range raw {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	if strings.Join(keys, ",") != "items,next" {
		e.t.Fatalf("GET %s: keys = %v, want exactly items and next", target, keys)
	}
	var p pageBody
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
		e.t.Fatalf("GET %s: %v", target, err)
	}
	if p.Items == nil {
		e.t.Fatalf("GET %s: items is null, want an array", target)
	}
	return p
}

// walkPages follows next cursors from base (a path that may have a query)
// and returns every item and the size of each page.
func (e *testEnv) walkPages(base string, limit int) (items []map[string]any, sizes []int) {
	e.t.Helper()
	sep := "?"
	if strings.Contains(base, "?") {
		sep = "&"
	}
	target := fmt.Sprintf("%s%slimit=%d", base, sep, limit)
	for range 10000 {
		p := e.getPage(target)
		items = append(items, p.Items...)
		sizes = append(sizes, len(p.Items))
		if p.Next == nil {
			return items, sizes
		}
		if len(p.Items) != limit {
			e.t.Fatalf("a page of %d items (limit %d) has a next cursor", len(p.Items), limit)
		}
		target = fmt.Sprintf("%s%slimit=%d&after=%s", base, sep, limit, url.QueryEscape(*p.Next))
	}
	e.t.Fatal("pagination did not terminate")
	return nil, nil
}

func ids(items []map[string]any) []int64 {
	var out []int64
	for _, it := range items {
		out = append(out, int64(it["id"].(float64)))
	}
	return out
}

// Criterion: next lets the client walk every item exactly once.
func TestV1TracksWalkEveryTrackOnce(t *testing.T) {
	e := newEnv(t)
	var want []int64
	for i := range 25 {
		want = append(want, e.addTrack(models.Track{Title: fmt.Sprintf("T%02d", i)}))
	}

	items, sizes := e.walkPages("/api/v1/tracks", 10)
	if !slices.Equal(ids(items), want) {
		t.Fatalf("ids = %v, want %v", ids(items), want)
	}
	if !slices.Equal(sizes, []int{10, 10, 5}) {
		t.Fatalf("page sizes = %v, want [10 10 5]", sizes)
	}

	// The last page says so with a JSON null, not a missing key or an empty string.
	rec := e.get("/api/v1/tracks?limit=25")
	if !strings.Contains(rec.Body.String(), `"next":null`) {
		t.Errorf("last page body %s does not contain \"next\":null", rec.Body.String())
	}
	rec = e.get("/api/v1/tracks?limit=24")
	if strings.Contains(rec.Body.String(), `"next":null`) {
		t.Errorf("a page with more behind it has no cursor: %s", rec.Body.String())
	}
}

// Criterion: an empty library gives an empty items array, never null.
func TestV1EmptyLibraryListsAreEmptyEnvelopes(t *testing.T) {
	e := newEnv(t)
	pid := e.addPlaylist("Empty")
	for _, target := range []string{
		"/api/v1/tracks",
		"/api/v1/tracks/shuffle",
		"/api/v1/tracks/search?q=anything",
		"/api/v1/tracks/search?q=",
		"/api/v1/artists",
		"/api/v1/artists?q=nobody",
		"/api/v1/albums",
		"/api/v1/artists/tracks?name=Nobody",
		"/api/v1/albums/tracks?album=Nothing&artist=Nobody",
		fmt.Sprintf("/api/v1/playlists/%d/tracks", pid),
	} {
		t.Run(target, func(t *testing.T) {
			rec := e.get(target)
			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, body %q", rec.Code, rec.Body.String())
			}
			if got := strings.TrimSpace(rec.Body.String()); got != `{"items":[],"next":null}` {
				t.Fatalf("body = %q, want {\"items\":[],\"next\":null}", got)
			}
		})
	}
	// With no playlists of its own an account still has the built-in smart ones,
	// and the list is still a single page.
	e2 := newEnv(t)
	p := e2.getPage("/api/v1/playlists")
	if p.Next != nil || len(p.Items) != 3 || len(userPlaylists(p.Items)) != 0 {
		t.Fatalf("/api/v1/playlists with no playlists = %+v next=%v, want only the three built-in smart playlists", p.Items, p.Next)
	}
}

// userPlaylists drops the built-in smart playlists from a playlist list.
func userPlaylists(items []map[string]any) []map[string]any {
	var out []map[string]any
	for _, it := range items {
		if it["builtin"] != true {
			out = append(out, it)
		}
	}
	return out
}

// Criterion: the limit is capped at 500, and defaults to 100.
func TestV1LimitDefaultAndCap(t *testing.T) {
	e := newEnv(t)
	var tids []int64
	for i := range 600 {
		tids = append(tids, e.addTrack(models.Track{Title: fmt.Sprintf("Track %03d", i), Artist: "Same", Album: "Same"}))
	}
	pid := e.addPlaylist("Big", tids...)

	for target, want := range map[string]int{
		"/api/v1/tracks":                                                100,
		"/api/v1/tracks?limit=100000000":                                500,
		"/api/v1/tracks?limit=99999999999999999999":                     500,
		"/api/v1/tracks?limit=500":                                      500,
		"/api/v1/tracks?limit=1":                                        1,
		"/api/v1/artists/tracks?name=Same&limit=9999":                   500,
		"/api/v1/albums/tracks?album=Same&artist=Same&limit=9999":       500,
		fmt.Sprintf("/api/v1/playlists/%d/tracks?limit=100000000", pid): 500,
		"/api/v1/tracks/search?q=Track&limit=100000000":                 500,
	} {
		t.Run(target, func(t *testing.T) {
			if n := len(e.getPage(target).Items); n != want {
				t.Fatalf("got %d items, want %d", n, want)
			}
		})
	}
	if e.getPage("/api/v1/tracks?limit=100000000").Next == nil {
		t.Error("a capped page with more behind it has no next cursor")
	}
}

func TestV1RejectsBadParameters(t *testing.T) {
	e := newEnv(t)
	for i := range 5 {
		e.addTrack(models.Track{Title: fmt.Sprintf("T%d", i), Album: fmt.Sprintf("Album %d", i)})
	}
	pid := e.addPlaylist("P")
	tracksCursor := *e.getPage("/api/v1/tracks?limit=2").Next

	for _, target := range []string{
		"/api/v1/tracks?limit=abc",
		"/api/v1/tracks?limit=0",
		"/api/v1/tracks?limit=-5",
		"/api/v1/albums?limit=1e3",
		"/api/v1/tracks?after=!!!",
		"/api/v1/tracks?after=" + tracksCursor[:len(tracksCursor)-2],
		"/api/v1/albums?after=" + tracksCursor, // made for another list
		"/api/v1/artists?after=" + tracksCursor,
		"/api/v1/artists/tracks?name=Artist&after=" + tracksCursor,
		"/api/v1/albums/tracks?album=Album+0&after=" + url.QueryEscape("e30"),
		fmt.Sprintf("/api/v1/playlists/%d/tracks?after=garbage", pid),
		"/api/v1/tracks?after=" + strings.Repeat("A", 5000),
		"/api/v1/artists/tracks",
		"/api/v1/albums/tracks?artist=A",
		"/api/v1/playlists/x/tracks",
	} {
		t.Run(target[:min(len(target), 80)], func(t *testing.T) {
			assertError(t, e.get(target), http.StatusBadRequest, "bad_request")
		})
	}
	assertError(t, e.get("/api/v1/playlists/9999/tracks"), http.StatusNotFound, "not_found")
	assertError(t, e.get("/api/v1/nothing"), http.StatusNotFound, "not_found")
	assertError(t, e.do(http.MethodDelete, "/api/v1/tracks", nil), http.StatusMethodNotAllowed, "method_not_allowed")
}

func TestV1AlbumsWalkEveryAlbumOnce(t *testing.T) {
	e := newEnv(t)
	type key struct{ album, artist string }
	want := map[key]int{}
	for a := range 12 {
		for al := range 4 {
			album := fmt.Sprintf("Album %02d", (a+al)%7) // albums shared between artists
			artist := fmt.Sprintf("Artist %02d", a)
			for tr := range al + 1 {
				e.addTrack(models.Track{Title: fmt.Sprintf("%d-%d-%d", a, al, tr), Artist: artist, Album: album, Year: 2000 + al})
				want[key{album, artist}]++
			}
		}
	}

	items, _ := e.walkPages("/api/v1/albums", 5)
	if len(items) != len(want) {
		t.Fatalf("walked %d albums, want %d", len(items), len(want))
	}
	seen := map[key]bool{}
	var prev key
	for _, it := range items {
		k := key{it["album"].(string), it["artist"].(string)}
		if seen[k] {
			t.Fatalf("album %v listed twice", k)
		}
		seen[k] = true
		if int(it["track_count"].(float64)) != want[k] {
			t.Errorf("album %v: track_count = %v, want %d", k, it["track_count"], want[k])
		}
		if it["first_track_id"].(float64) < 1 || it["year"].(float64) < 2000 {
			t.Errorf("album %v: incomplete item %v", k, it)
		}
		if prev != (key{}) && (prev.album > k.album || prev.album == k.album && prev.artist >= k.artist) {
			t.Fatalf("albums out of order: %v before %v", prev, k)
		}
		prev = k
	}
}

// Decision OQ11: the app shows every artist, sorted, with a search box. The
// old list keeps hiding artists with fewer than five tracks for the released app.
func TestV1ArtistsShowEveryoneSortedWithSearch(t *testing.T) {
	e := newEnv(t)
	for i := range 5 {
		e.addTrack(models.Track{Title: fmt.Sprintf("Big %d", i), Artist: "Big Band", Album: "A"})
	}
	e.addTrack(models.Track{Title: "S", Artist: "Solo", Album: "A"})
	e.addTrack(models.Track{Title: "a-ha song", Artist: "a-ha", Album: "A"})
	e.addTrack(models.Track{Title: "Z", Artist: "Zedd", Album: "A"})
	e.addTrack(models.Track{Title: "D", Artist: "Duo / Guest", Album: "A"})
	e.addTrack(models.Track{Title: "D2", Artist: "Duo", Album: "A"})

	names := func(items []map[string]any) string {
		var out []string
		for _, it := range items {
			out = append(out, fmt.Sprintf("%s:%v", it["artist"], it["track_count"]))
		}
		return strings.Join(out, "|")
	}
	if got, want := names(e.getPage("/api/v1/artists").Items), "a-ha:1|Big Band:5|Duo:2|Solo:1|Zedd:1"; got != want {
		t.Errorf("v1 artists = %q, want %q", got, want)
	}
	if got, want := names(e.getPage("/api/v1/artists?q=o").Items), "Duo:2|Solo:1"; got != want {
		t.Errorf("q=o = %q, want %q (case-insensitive, anywhere in the name)", got, want)
	}
	if got, want := names(e.getPage("/api/v1/artists?q=ZED").Items), "Zedd:1"; got != want {
		t.Errorf("q=ZED = %q, want %q", got, want)
	}
	if got := names(e.getPage("/api/v1/artists?q=nobody").Items); got != "" {
		t.Errorf("q=nobody = %q, want none", got)
	}
	items, sizes := e.walkPages("/api/v1/artists?q=d", 2)
	if names(items) != "Big Band:5|Duo:2|Zedd:1" || !slices.Equal(sizes, []int{2, 1}) {
		t.Errorf("walking a search: %q in pages %v", names(items), sizes)
	}

	// Legacy list: unchanged, a bare array without the one-track artists.
	var legacy []map[string]any
	rec := e.get("/artists")
	if err := json.Unmarshal(rec.Body.Bytes(), &legacy); err != nil {
		t.Fatalf("legacy /artists is no longer a bare array: %v\n%s", err, rec.Body.String())
	}
	if got := names(legacy); got != "Big Band:5" {
		t.Errorf("legacy /artists = %q, want only the artist with 5 tracks", got)
	}
}

func TestV1TrackListsPaginate(t *testing.T) {
	e := newEnv(t)
	var mine, inList []int64
	for i := range 9 {
		artist := "Ann"
		if i%4 == 3 {
			artist = "Ann feat. Cy"
		}
		mine = append(mine, e.addTrack(models.Track{Title: fmt.Sprintf("Song %d", i), Artist: artist, Album: fmt.Sprintf("Album %d", i%3)}))
	}
	e.addTrack(models.Track{Title: "Other", Artist: "Other", Album: "Album 1"})
	pid := e.addPlaylist("Mix")
	for _, id := range slices.Backward(mine) {
		if err := e.store.AddTrackToPlaylist(pid, id); err != nil {
			t.Fatal(err)
		}
		inList = append(inList, id)
	}

	t.Run("artist", func(t *testing.T) {
		items, sizes := e.walkPages("/api/v1/artists/tracks?name=Ann", 4)
		if len(items) != 9 || !slices.Equal(sizes, []int{4, 4, 1}) {
			t.Fatalf("got %d tracks in pages %v, want 9 in [4 4 1]", len(items), sizes)
		}
		got := ids(items)
		slices.Sort(got)
		if !slices.Equal(got, mine) {
			t.Fatalf("ids = %v, want %v", got, mine)
		}
		var prevAlbum string
		for _, it := range items {
			if a := it["album"].(string); a < prevAlbum {
				t.Fatalf("tracks are not in album order: %q after %q", a, prevAlbum)
			}
			prevAlbum = it["album"].(string)
		}
	})
	t.Run("album", func(t *testing.T) {
		items, _ := e.walkPages("/api/v1/albums/tracks?album="+url.QueryEscape("Album 1")+"&artist=Ann", 1)
		// Songs 1, 4 and 7 are on Album 1, but song 7 is tagged "Ann feat. Cy",
		// and an album belongs to the exact artist tag.
		if want := []int64{mine[1], mine[4]}; !slices.Equal(ids(items), want) {
			t.Fatalf("ids = %v, want %v", ids(items), want)
		}
	})
	t.Run("playlist", func(t *testing.T) {
		items, sizes := e.walkPages(fmt.Sprintf("/api/v1/playlists/%d/tracks", pid), 4)
		if !slices.Equal(ids(items), inList) || !slices.Equal(sizes, []int{4, 4, 1}) {
			t.Fatalf("ids = %v pages %v, want %v in [4 4 1]", ids(items), sizes, inList)
		}
	})
}

func TestV1TrackJSONHasNoAbsolutePaths(t *testing.T) {
	e := newEnv(t)
	id := e.addTrack(models.Track{Title: "Song", Artist: "Artist", Album: "Album"})
	e.addTrack(models.Track{Title: "Stray", Artist: "Artist", Album: "Album", Path: "/srv/elsewhere/Stray.mp3"})
	pid := e.addPlaylist("P", id)
	for _, target := range []string{
		"/api/v1/tracks",
		"/api/v1/tracks/shuffle",
		"/api/v1/tracks/search?q=S",
		"/api/v1/artists/tracks?name=Artist",
		"/api/v1/albums/tracks?album=Album&artist=Artist",
		fmt.Sprintf("/api/v1/playlists/%d/tracks", pid),
	} {
		t.Run(target, func(t *testing.T) {
			rec := e.get(target)
			if body := rec.Body.String(); strings.Contains(body, e.musicDir) || strings.Contains(body, "/srv/elsewhere") {
				t.Fatalf("body leaks a server path: %s", body)
			}
			for _, tr := range e.getPage(target).Items {
				if p, _ := tr["path"].(string); p == "" || strings.HasPrefix(p, "/") {
					t.Fatalf("path %q is missing or absolute", p)
				}
			}
		})
	}
}

func TestV1PlaylistsListAndEmptyPlaylist(t *testing.T) {
	e := newEnv(t)
	tid := e.addTrack(models.Track{Title: "Song"})
	e.addPlaylist("B list", tid)
	e.addPlaylist("A list")
	p := e.getPage("/api/v1/playlists")
	items := userPlaylists(p.Items)
	if len(items) != 2 || p.Next != nil || items[0]["name"] != "A list" || items[1]["track_count"] != float64(1) {
		t.Fatalf("playlists = %+v next=%v", p.Items, p.Next)
	}
}

// Every route the released app uses also exists under /api/v1, so the app can
// move over with a prefix change. The same requests get the same statuses.
func TestV1MirrorsEveryRoute(t *testing.T) {
	run := func(prefix string) []string {
		e := newEnv(t)
		audio := e.addFile("a.mp3", []byte("not really audio, but bytes"))
		tid := e.addTrack(models.Track{Title: "A", Artist: "Artist", Album: "Album", Path: audio})
		var out []string
		do := func(want int, method, path, body string) *httptest.ResponseRecorder {
			t.Helper()
			rec := e.do(method, prefix+path, strings.NewReader(body), "Content-Type", "application/json")
			out = append(out, fmt.Sprintf("%s %s -> %d", method, path, rec.Code))
			if rec.Code != want {
				t.Errorf("%s %s%s: status = %d, want %d; body %s", method, prefix, path, rec.Code, want, rec.Body.String())
			}
			return rec
		}
		do(200, "GET", "/health", "")
		do(200, "GET", "/tracks", "")
		do(200, "GET", "/tracks/shuffle", "")
		do(200, "GET", "/tracks/search?q=A", "")
		do(200, "GET", fmt.Sprintf("/tracks/%d/stream", tid), "")
		do(404, "GET", fmt.Sprintf("/tracks/%d/art", tid), "") // the track has no cover
		do(404, "GET", fmt.Sprintf("/tracks/%d/art/thumbnail", tid), "")
		do(404, "GET", "/tracks/999/stream", "")
		do(200, "GET", "/artists", "")
		do(200, "GET", "/artists/tracks?name=Artist", "")
		do(200, "GET", "/albums", "")
		do(200, "GET", "/albums/tracks?album=Album&artist=Artist", "")
		do(200, "POST", "/scan", "")
		do(200, "GET", "/playlists", "")
		var created struct{ ID int64 }
		rec := do(200, "POST", "/playlists", `{"name":"Mix"}`)
		_ = json.Unmarshal(rec.Body.Bytes(), &created)
		do(409, "POST", "/playlists", `{"name":"Mix"}`)
		do(204, "POST", fmt.Sprintf("/playlists/%d/tracks", created.ID), fmt.Sprintf(`{"track_id":%d}`, tid))
		do(200, "GET", fmt.Sprintf("/playlists/%d/tracks", created.ID), "")
		do(204, "DELETE", fmt.Sprintf("/playlists/%d/tracks/%d", created.ID, tid), "")
		do(204, "DELETE", fmt.Sprintf("/playlists/%d", created.ID), "")
		do(404, "DELETE", fmt.Sprintf("/playlists/%d", created.ID), "")
		return out
	}
	legacy, v1 := run(""), run("/api/v1")
	if !slices.Equal(legacy, v1) {
		t.Fatalf("statuses differ.\nlegacy: %s\nv1:     %s", strings.Join(legacy, "\n        "), strings.Join(v1, "\n        "))
	}

	e := newEnv(t)
	if a, b := e.get("/health").Body.String(), e.get("/api/v1/health").Body.String(); a != b || !strings.Contains(a, testVersion) {
		t.Errorf("health bodies differ: %q and %q", a, b)
	}
}

// The released app keeps using the old routes until it moves to /api/v1, so
// their shapes must not change: bare arrays, and offset paging.
func TestLegacyRoutesKeepTheirShape(t *testing.T) {
	e := newEnv(t)
	var tids []int64
	for i := range 12 {
		tids = append(tids, e.addTrack(models.Track{Title: fmt.Sprintf("T%02d", i), Artist: "Band", Album: "Record"}))
	}
	pid := e.addPlaylist("Mix", tids...)

	for target, want := range map[string]int{
		"/tracks?limit=5&offset=2":                5,
		"/tracks?limit=5&offset=10":               2,
		"/albums":                                 1,
		"/artists":                                1,
		"/artists/tracks?name=Band":               12,
		"/albums/tracks?album=Record&artist=Band": 12,
		fmt.Sprintf("/playlists/%d/tracks?limit=3&offset=3", pid): 3,
	} {
		t.Run(target, func(t *testing.T) {
			rec := e.get(target)
			var arr []map[string]any
			if err := json.Unmarshal(rec.Body.Bytes(), &arr); err != nil {
				t.Fatalf("not a bare array: %v\n%s", err, rec.Body.String())
			}
			if len(arr) != want {
				t.Fatalf("got %d items, want %d", len(arr), want)
			}
		})
	}
	if got := titles(decodeTracks(t, e.get("/tracks?limit=2&offset=1"))); !slices.Equal(got, []string{"T01", "T02"}) {
		t.Errorf("offset paging returned %v", got)
	}
}

// Criterion: on the 50,000-track database, GET /api/v1/albums?limit=100 has a
// p95 latency of at most 10 ms (the unpaginated list took 52 ms), and next
// walks every album exactly once.
func TestV1AlbumsP95OnA50kLibrary(t *testing.T) {
	e := newEnv(t)
	raw, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	const albums, perAlbum = 5000, 10
	_, err = raw.Exec(`
		WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO tracks (title, artist, album, path, year, duration)
		SELECT printf('Track %05d', i),
		       printf('Artist %04d', i / 20),
		       printf('Album %04d', i / 10),
		       printf('%s/%05d.mp3', ?, i),
		       1970 + (i / 10) % 50,
		       200
		FROM n`, albums*perAlbum-1, e.musicDir)
	if err != nil {
		t.Fatal(err)
	}

	budget := 10 * time.Millisecond
	if raceEnabled {
		// The race detector and a shared CI runner slow this several times over:
		// the p95 measured 91 ms on a CI runner with the race detector on.
		budget = 150 * time.Millisecond
	}
	var durations []time.Duration
	seen := map[string]bool{}
	for round := range 3 {
		target := "/api/v1/albums?limit=100"
		for {
			start := time.Now()
			rec := e.get(target)
			durations = append(durations, time.Since(start))
			if rec.Code != http.StatusOK {
				t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
			}
			var p pageBody
			if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
				t.Fatal(err)
			}
			if round == 0 {
				for _, it := range p.Items {
					k := it["album"].(string) + "\x00" + it["artist"].(string)
					if seen[k] {
						t.Fatalf("album %q listed twice", k)
					}
					seen[k] = true
				}
			}
			if p.Next == nil {
				break
			}
			target = "/api/v1/albums?limit=100&after=" + url.QueryEscape(*p.Next)
		}
	}
	if len(seen) != albums {
		t.Fatalf("walked %d albums, want %d", len(seen), albums)
	}
	sort.Slice(durations, func(i, j int) bool { return durations[i] < durations[j] })
	p95 := durations[len(durations)*95/100]
	t.Logf("%d requests: p50 %v, p95 %v, max %v", len(durations), durations[len(durations)/2], p95, durations[len(durations)-1])
	if p95 > budget {
		t.Errorf("p95 = %v, want at most %v", p95, budget)
	}
}
