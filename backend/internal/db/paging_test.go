package db

import (
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// seedTracks inserts n tracks in one transaction and returns their ids.
func seedTracks(t testing.TB, database *DB, n int, build func(i int) models.Track) []int64 {
	t.Helper()
	ids := make([]int64, 0, n)
	err := database.inTx(func(tx *sql.Tx) error {
		stmt, err := tx.Prepare(`INSERT INTO tracks (title, artist, album, path, year, duration)
			VALUES (?, ?, ?, ?, ?, ?) RETURNING id`)
		if err != nil {
			return err
		}
		defer stmt.Close()
		for i := range n {
			tr := build(i)
			if tr.Path == "" {
				tr.Path = fmt.Sprintf("/music/%06d.mp3", i)
			}
			var id int64
			if err := stmt.QueryRow(tr.Title, tr.Artist, tr.Album, tr.Path, tr.Year, tr.Duration).Scan(&id); err != nil {
				return err
			}
			ids = append(ids, id)
		}
		return nil
	})
	if err != nil {
		t.Fatalf("seeding %d tracks: %v", n, err)
	}
	return ids
}

// walk follows next cursors from the first page and returns every item and
// the size of each page. It checks the invariants every page must keep.
func walk[T any](t *testing.T, limit int, fetch func(after string) (models.Page[T], error)) (items []T, sizes []int) {
	t.Helper()
	after := ""
	for range 100000 {
		p, err := fetch(after)
		if err != nil {
			t.Fatalf("page after %q: %v", after, err)
		}
		if p.Items == nil {
			t.Fatalf("page after %q has nil Items, want an empty slice", after)
		}
		if len(p.Items) > limit {
			t.Fatalf("page has %d items, limit is %d", len(p.Items), limit)
		}
		items = append(items, p.Items...)
		sizes = append(sizes, len(p.Items))
		if p.Next == nil {
			return items, sizes
		}
		if len(p.Items) != limit {
			t.Fatalf("a page of %d items (limit %d) has a next cursor", len(p.Items), limit)
		}
		after = *p.Next
	}
	t.Fatal("pagination did not terminate")
	return nil, nil
}

func trackIDs(tracks []models.Track) []int64 {
	var ids []int64
	for _, tr := range tracks {
		ids = append(ids, tr.ID)
	}
	return ids
}

func TestListTracksWalksEveryTrackOnce(t *testing.T) {
	database, _ := openTestDB(t)
	ids := seedTracks(t, database, 25, func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%02d", i), Artist: "A", Album: "B"}
	})

	for _, tc := range []struct {
		limit int
		sizes []int
	}{
		{7, []int{7, 7, 7, 4}},
		{5, []int{5, 5, 5, 5, 5}}, // the last full page has no next
		{25, []int{25}},           // exactly one page
		{24, []int{24, 1}},        // one item left over
		{1000, []int{25}},         // limit above the row count
		{1, slices.Repeat([]int{1}, 25)},
	} {
		t.Run(fmt.Sprintf("limit %d", tc.limit), func(t *testing.T) {
			got, sizes := walk(t, tc.limit, func(after string) (models.Page[models.Track], error) {
				return database.ListTracks(after, tc.limit)
			})
			if !slices.Equal(trackIDs(got), ids) {
				t.Fatalf("ids = %v, want %v", trackIDs(got), ids)
			}
			if !slices.Equal(sizes, tc.sizes) {
				t.Fatalf("page sizes = %v, want %v", sizes, tc.sizes)
			}
		})
	}
}

func TestListOnEmptyDatabase(t *testing.T) {
	database, _ := openTestDB(t)
	pid, err := database.CreatePlaylist(testOwner(t, database), "Empty")
	if err != nil {
		t.Fatal(err)
	}
	check := func(name string, items int, next *string, err error) {
		t.Helper()
		if err != nil || items != 0 || next != nil {
			t.Errorf("%s: items=%d next=%v err=%v, want an empty last page", name, items, next, err)
		}
	}
	tracks, err := database.ListTracks("", 10)
	check("tracks", len(tracks.Items), tracks.Next, err)
	if tracks.Items == nil {
		t.Error("tracks Items is nil, want an empty slice")
	}
	albums, err := database.ListAlbums("", 10)
	check("albums", len(albums.Items), albums.Next, err)
	if albums.Items == nil {
		t.Error("albums Items is nil, want an empty slice")
	}
	artists, err := database.ListArtists("", "", 10)
	check("artists", len(artists.Items), artists.Next, err)
	if artists.Items == nil {
		t.Error("artists Items is nil, want an empty slice")
	}
	byArtist, err := database.ListArtistTracks("Nobody", "", 10)
	check("artist tracks", len(byArtist.Items), byArtist.Next, err)
	byAlbum, err := database.ListAlbumTracks("Nothing", "Nobody", "", 10)
	check("album tracks", len(byAlbum.Items), byAlbum.Next, err)
	inList, err := database.ListPlaylistTracks(pid, "", 10)
	check("playlist tracks", len(inList.Items), inList.Next, err)
}

func TestListAlbumsOrderGroupsAndWalk(t *testing.T) {
	database, _ := openTestDB(t)
	type row struct {
		title, artist, album string
		year                 int
	}
	rows := []row{
		{"a1", "A", "Abbey", 1969}, {"a2", "A", "Abbey", 1970}, {"a3", "A", "Abbey", 1968},
		{"b1", "B", "Abbey", 1999}, {"b2", "B", "Abbey", 1999},
		{"c1", "A", "Zed", 2001},
		{"d1", "A", "abbey", 1980}, // lowercase sorts after uppercase: the order is by bytes
		{"e1", "", "", 0},          // empty tags are a real group
	}
	ids := seedTracks(t, database, len(rows), func(i int) models.Track {
		r := rows[i]
		return models.Track{Title: r.title, Artist: r.artist, Album: r.album, Year: r.year}
	})

	want := []models.AlbumGroup{
		{Album: "", Artist: "", TrackCount: 1, Year: 0, FirstTrackID: ids[7]},
		{Album: "Abbey", Artist: "A", TrackCount: 3, Year: 1970, FirstTrackID: ids[0]},
		{Album: "Abbey", Artist: "B", TrackCount: 2, Year: 1999, FirstTrackID: ids[3]},
		{Album: "Zed", Artist: "A", TrackCount: 1, Year: 2001, FirstTrackID: ids[5]},
		{Album: "abbey", Artist: "A", TrackCount: 1, Year: 1980, FirstTrackID: ids[6]},
	}
	for _, limit := range []int{1, 2, 3, 5, 100} {
		t.Run(fmt.Sprintf("limit %d", limit), func(t *testing.T) {
			got, _ := walk(t, limit, func(after string) (models.Page[models.AlbumGroup], error) {
				return database.ListAlbums(after, limit)
			})
			if !slices.Equal(got, want) {
				t.Fatalf("albums = %+v\nwant     %+v", got, want)
			}
		})
	}
}

func TestListAlbumsMatchesTheUnpaginatedList(t *testing.T) {
	database, _ := openTestDB(t)
	seedTracks(t, database, 600, func(i int) models.Track {
		return models.Track{
			Title:  fmt.Sprintf("T%d", i),
			Artist: fmt.Sprintf("Artist %d", i%13),
			Album:  fmt.Sprintf("Album %d", i%37),
			Year:   1990 + i%30,
		}
	})
	legacy, err := database.GetAlbums()
	if err != nil {
		t.Fatal(err)
	}
	got, _ := walk(t, 17, func(after string) (models.Page[models.AlbumGroup], error) {
		return database.ListAlbums(after, 17)
	})
	if len(got) != len(legacy) {
		t.Fatalf("paginated %d albums, the full list has %d", len(got), len(legacy))
	}
	byKey := map[string]models.AlbumGroup{}
	for _, a := range legacy {
		byKey[a.Album+"\x00"+a.Artist] = a
	}
	for i, a := range got {
		if byKey[a.Album+"\x00"+a.Artist] != a {
			t.Errorf("album %+v differs from the full list's %+v", a, byKey[a.Album+"\x00"+a.Artist])
		}
		if i > 0 {
			prev := got[i-1]
			if prev.Album > a.Album || (prev.Album == a.Album && prev.Artist >= a.Artist) {
				t.Fatalf("albums out of order: %q/%q before %q/%q", prev.Album, prev.Artist, a.Album, a.Artist)
			}
		}
	}
}

func TestListArtistsShowsEveryArtistSortedAndMerged(t *testing.T) {
	database, _ := openTestDB(t)
	tags := []string{
		"ABBA", "ABBA", "a-ha", "deadmau5", "Zedd",
		"Ann", "Ann / Bob", "Ann feat. Cy", "Annie", // "Ann" owns three tags, "Annie" is another artist
		"Solo", // a single track: the old list hid artists with fewer than five
	}
	seedTracks(t, database, len(tags), func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%d", i), Artist: tags[i], Album: "X"}
	})

	page, err := database.ListArtists("", "", 100)
	if err != nil {
		t.Fatal(err)
	}
	want := []models.ArtistGroup{
		{Artist: "a-ha", TrackCount: 1},
		{Artist: "ABBA", TrackCount: 2},
		{Artist: "Ann", TrackCount: 3},
		{Artist: "Annie", TrackCount: 1},
		{Artist: "deadmau5", TrackCount: 1},
		{Artist: "Solo", TrackCount: 1},
		{Artist: "Zedd", TrackCount: 1},
	}
	if !slices.Equal(page.Items, want) || page.Next != nil {
		t.Fatalf("artists = %+v next=%v\nwant     %+v", page.Items, page.Next, want)
	}

	// The paginated list never hides anyone, the legacy list still does.
	legacy, err := database.GetArtists()
	if err != nil {
		t.Fatal(err)
	}
	if len(legacy) != 0 {
		t.Errorf("the legacy list shows %+v, want none because no artist has 5 tracks", legacy)
	}

	for _, limit := range []int{1, 2, 3} {
		got, _ := walk(t, limit, func(after string) (models.Page[models.ArtistGroup], error) {
			return database.ListArtists("", after, limit)
		})
		if !slices.Equal(got, want) {
			t.Errorf("limit %d: artists = %+v, want %+v", limit, got, want)
		}
	}
}

func TestListArtistsSearch(t *testing.T) {
	database, _ := openTestDB(t)
	tags := []string{"Abba", "Tab Hunter", "Nirvana", "Cab Calloway / Guest", "ABBA", "50% Cent", "Under_score"}
	seedTracks(t, database, len(tags), func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%d", i), Artist: tags[i], Album: "X"}
	})
	names := func(p models.Page[models.ArtistGroup]) string {
		var out []string
		for _, a := range p.Items {
			out = append(out, a.Artist)
		}
		return strings.Join(out, "|")
	}
	for search, want := range map[string]string{
		"":         "50% Cent|ABBA|Abba|Cab Calloway|Nirvana|Tab Hunter|Under_score",
		"ab":       "ABBA|Abba|Cab Calloway|Tab Hunter", // case-insensitive, anywhere in the name
		"AB":       "ABBA|Abba|Cab Calloway|Tab Hunter",
		"nirv":     "Nirvana",
		"guest":    "",         // only the lead artist is searched
		"%":        "50% Cent", // wildcards are literal
		"_":        "Under_score",
		"nobody":   "",
		"  nirv  ": "Nirvana", // the ends of the search are trimmed
	} {
		t.Run("search="+search, func(t *testing.T) {
			p, err := database.ListArtists(search, "", 100)
			if err != nil {
				t.Fatal(err)
			}
			if got := names(p); got != want {
				t.Fatalf("search %q = %q, want %q", search, got, want)
			}
			if p.Items == nil || p.Next != nil {
				t.Fatalf("items nil=%v next=%v", p.Items == nil, p.Next)
			}
		})
	}

	got, _ := walk(t, 1, func(after string) (models.Page[models.ArtistGroup], error) {
		return database.ListArtists("ab", after, 1)
	})
	if len(got) != 4 {
		t.Errorf("walking a search one at a time found %d artists, want 4", len(got))
	}
}

func TestListArtistTracksMergesTagsInAlbumOrder(t *testing.T) {
	database, _ := openTestDB(t)
	type row struct{ title, artist, album string }
	rows := []row{
		{"z", "Ann", "Alpha"},
		{"b", "Ann / Bob", "Alpha"},
		{"a", "Ann feat. Cy", "Alpha"},
		{"m", "Ann", "Beta"},
		{"m", "Ann / Bob", "Beta"}, // same album and title as the row above: the id breaks the tie
		{"x", "Annie", "Alpha"},    // a different artist
		{"y", "Ann Arbor", "Alpha"},
		{"k", "Ann", "Zeta"},
	}
	ids := seedTracks(t, database, len(rows), func(i int) models.Track {
		return models.Track{Title: rows[i].title, Artist: rows[i].artist, Album: rows[i].album}
	})
	want := []int64{ids[2], ids[1], ids[0], ids[3], ids[4], ids[7]}
	for _, limit := range []int{1, 2, 4, 100} {
		got, _ := walk(t, limit, func(after string) (models.Page[models.Track], error) {
			return database.ListArtistTracks("Ann", after, limit)
		})
		if !slices.Equal(trackIDs(got), want) {
			t.Errorf("limit %d: ids = %v, want %v", limit, trackIDs(got), want)
		}
	}
}

// A tag's lead artist ignores leading whitespace of any kind, so these tags
// open under "Ann" even though they do not start with it.
func TestListArtistTracksMatchesTagsWithLeadingWhitespace(t *testing.T) {
	database, _ := openTestDB(t)
	artists := []string{
		" Ann / Bob",
		"\tAnn",
		"\u00a0Ann feat. Cy",
		"\u3000 Ann",
		"\u2009Ann /Dee",
		"Ann",
		" Annie",      // a different artist
		"\u00a0Bob",   // a different artist
		"\u3000Annex", // a different artist
	}
	ids := seedTracks(t, database, len(artists), func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("t%d", i), Artist: artists[i], Album: "Alpha"}
	})
	want := ids[:6]
	got, _ := walk(t, 2, func(after string) (models.Page[models.Track], error) {
		return database.ListArtistTracks("Ann", after, 2)
	})
	if !slices.Equal(trackIDs(got), want) {
		t.Errorf("ids = %v, want %v", trackIDs(got), want)
	}
	legacy, err := database.GetTracksByArtist("Ann")
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(trackIDs(legacy), want) {
		t.Errorf("GetTracksByArtist ids = %v, want %v", trackIDs(legacy), want)
	}
}

func TestListArtistTracksWithManyTags(t *testing.T) {
	// Up to maxArtistTagTerms spellings are merged from the index, more are read
	// with one IN query. Both give the same order and the same pages.
	for _, n := range []int{maxArtistTagTerms, maxArtistTagTerms + 1} {
		t.Run(fmt.Sprintf("%d tags", n), func(t *testing.T) {
			database, _ := openTestDB(t)
			ids := seedTracks(t, database, n, func(i int) models.Track {
				return models.Track{
					Title:  fmt.Sprintf("T%04d", n-i), // title order is the reverse of id order
					Artist: fmt.Sprintf("Big feat. Guest %04d", i),
					Album:  "Album",
				}
			})
			slices.Reverse(ids)
			for _, limit := range []int{70, 1000} {
				got, _ := walk(t, limit, func(after string) (models.Page[models.Track], error) {
					return database.ListArtistTracks("Big", after, limit)
				})
				if !slices.Equal(trackIDs(got), ids) {
					t.Fatalf("limit %d: got %d tracks in the wrong order", limit, len(got))
				}
			}
		})
	}
}

func TestListAlbumTracksKeepsAlbumsAndArtistsApart(t *testing.T) {
	database, _ := openTestDB(t)
	type row struct{ artist, album string }
	rows := []row{{"A", "Hits"}, {"B", "Hits"}, {"A", "Hits"}, {"A", "hits"}, {"A", "Hits"}}
	ids := seedTracks(t, database, len(rows), func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%d", i), Artist: rows[i].artist, Album: rows[i].album}
	})
	want := []int64{ids[0], ids[2], ids[4]}
	for _, limit := range []int{1, 2, 3, 10} {
		got, _ := walk(t, limit, func(after string) (models.Page[models.Track], error) {
			return database.ListAlbumTracks("Hits", "A", after, limit)
		})
		if !slices.Equal(trackIDs(got), want) {
			t.Errorf("limit %d: ids = %v, want %v", limit, trackIDs(got), want)
		}
	}
}

func TestListPlaylistTracksFollowsPositionsAcrossGaps(t *testing.T) {
	database, _ := openTestDB(t)
	ids := seedTracks(t, database, 12, func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%d", i), Artist: "A", Album: "B"}
	})
	pid, err := database.CreatePlaylist(testOwner(t, database), "Mix")
	if err != nil {
		t.Fatal(err)
	}
	// Reverse insertion order, so position order differs from id order.
	var want []int64
	for i := len(ids) - 1; i >= 0; i-- {
		if err := database.AddTrackToPlaylist(pid, ids[i]); err != nil {
			t.Fatal(err)
		}
		want = append(want, ids[i])
	}
	// Removing entries leaves gaps in the positions.
	for _, drop := range []int64{ids[10], ids[5], ids[0]} {
		if err := database.RemoveTrackFromPlaylist(pid, drop); err != nil {
			t.Fatal(err)
		}
		want = slices.DeleteFunc(want, func(id int64) bool { return id == drop })
	}
	for _, limit := range []int{1, 4, 9, 50} {
		got, _ := walk(t, limit, func(after string) (models.Page[models.Track], error) {
			return database.ListPlaylistTracks(pid, after, limit)
		})
		if !slices.Equal(trackIDs(got), want) {
			t.Errorf("limit %d: ids = %v, want %v", limit, trackIDs(got), want)
		}
	}
}

// A cursor is a position in the sort order, not a row, so rows that appear
// or disappear between two requests never repeat or skip an item.
func TestCursorsSurviveChangesBetweenPages(t *testing.T) {
	database, _ := openTestDB(t)
	seedTracks(t, database, 30, func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%02d", i), Artist: "A", Album: fmt.Sprintf("Album %02d", i)}
	})
	first, err := database.ListAlbums("", 10)
	if err != nil || first.Next == nil {
		t.Fatalf("first page: %+v %v", first, err)
	}
	last := first.Items[len(first.Items)-1].Album

	// One album sorts before the cursor, one after it; one already listed is deleted.
	seedTracks(t, database, 1, func(int) models.Track {
		return models.Track{Title: "early", Artist: "A", Album: "Album 00 early", Path: "/music/early.mp3"}
	})
	seedTracks(t, database, 1, func(int) models.Track {
		return models.Track{Title: "late", Artist: "A", Album: "Album 99 late", Path: "/music/late.mp3"}
	})
	if _, err := database.write.Exec("DELETE FROM tracks WHERE album = ?", first.Items[0].Album); err != nil {
		t.Fatal(err)
	}

	var rest []string
	after := *first.Next
	for after != "" {
		p, err := database.ListAlbums(after, 10)
		if err != nil {
			t.Fatal(err)
		}
		for _, a := range p.Items {
			rest = append(rest, a.Album)
		}
		after = ""
		if p.Next != nil {
			after = *p.Next
		}
	}
	if len(rest) != 21 || rest[0] <= last || rest[len(rest)-1] != "Album 99 late" {
		t.Fatalf("remaining albums = %v, want the 20 after %q plus the new late one", rest, last)
	}
	if slices.Contains(rest, "Album 00 early") {
		t.Errorf("an album that sorts before the cursor showed up on a later page")
	}
	if !slices.IsSorted(rest) {
		t.Errorf("remaining albums are not in order: %v", rest)
	}
}

// Tags are not always valid UTF-8, and a cursor must still point at the row.
func TestCursorsRoundTripAnyTagBytes(t *testing.T) {
	database, _ := openTestDB(t)
	albums := []string{"plain", "bad\xff\xfebytes", "nul\x00inside", "quote\"and\\slash", "日本語", "caf\u00e9"}
	seedTracks(t, database, len(albums), func(i int) models.Track {
		return models.Track{Title: "T", Artist: "A", Album: albums[i]}
	})
	got, _ := walk(t, 1, func(after string) (models.Page[models.AlbumGroup], error) {
		return database.ListAlbums(after, 1)
	})
	var names []string
	for _, a := range got {
		names = append(names, a.Album)
	}
	slices.Sort(albums)
	if !slices.Equal(names, albums) {
		t.Fatalf("albums = %q, want %q", names, albums)
	}
}

func TestInvalidCursorsAreRejected(t *testing.T) {
	database, _ := openTestDB(t)
	seedTracks(t, database, 5, func(i int) models.Track {
		return models.Track{Title: fmt.Sprintf("T%d", i), Artist: "A", Album: fmt.Sprintf("B%d", i)}
	})
	pid, err := database.CreatePlaylist(testOwner(t, database), "P")
	if err != nil {
		t.Fatal(err)
	}
	tracksPage, err := database.ListTracks("", 2)
	if err != nil || tracksPage.Next == nil {
		t.Fatalf("tracks page: %+v %v", tracksPage, err)
	}
	albumsPage, err := database.ListAlbums("", 2)
	if err != nil || albumsPage.Next == nil {
		t.Fatalf("albums page: %+v %v", albumsPage, err)
	}

	lists := map[string]func(after string) error{
		"tracks":          func(a string) error { _, err := database.ListTracks(a, 10); return err },
		"albums":          func(a string) error { _, err := database.ListAlbums(a, 10); return err },
		"artists":         func(a string) error { _, err := database.ListArtists("", a, 10); return err },
		"artist tracks":   func(a string) error { _, err := database.ListArtistTracks("A", a, 10); return err },
		"album tracks":    func(a string) error { _, err := database.ListAlbumTracks("B0", "A", a, 10); return err },
		"playlist tracks": func(a string) error { _, err := database.ListPlaylistTracks(pid, a, 10); return err },
	}
	cursors := map[string]string{
		"not base64":             "!!!",
		"base64 of text":         "bm90IGpzb24",
		"base64 of empty object": "e30",
		"truncated":              (*tracksPage.Next)[:len(*tracksPage.Next)-3],
		"padded":                 *tracksPage.Next + "==",
	}
	for name, run := range lists {
		for desc, cursor := range cursors {
			if err := run(cursor); !errors.Is(err, ErrInvalidCursor) {
				t.Errorf("%s with a %s cursor: err = %v, want ErrInvalidCursor", name, desc, err)
			}
		}
	}
	// A cursor made for one list does not work on another.
	if _, err := database.ListAlbums(*tracksPage.Next, 10); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("a tracks cursor on the albums list: err = %v, want ErrInvalidCursor", err)
	}
	if _, err := database.ListTracks(*albumsPage.Next, 10); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("an albums cursor on the tracks list: err = %v, want ErrInvalidCursor", err)
	}
	if _, err := database.ListArtistTracks("A", *albumsPage.Next, 10); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("an albums cursor on the artist tracks list: err = %v, want ErrInvalidCursor", err)
	}
}

func explain(t testing.TB, database *DB, query string, args []any) []string {
	t.Helper()
	rows, err := database.read.Query("EXPLAIN QUERY PLAN "+query, args...)
	if err != nil {
		t.Fatalf("EXPLAIN %s: %v", query, err)
	}
	defer rows.Close()
	var plan []string
	for rows.Next() {
		var id, parent, unused int
		var detail string
		if err := rows.Scan(&id, &parent, &unused, &detail); err != nil {
			t.Fatal(err)
		}
		plan = append(plan, detail)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return plan
}

// bigLibrary builds the 50,000-track library from the assessment: 5,000
// albums of 10 tracks and 2,500 artists, where two tracks per album carry a
// guest in the artist tag. One statement inserts all rows, which is far
// quicker than one insert per track under the race detector.
func bigLibrary(t testing.TB) *DB {
	database, _ := openTestDB(t)
	_, err := database.write.Exec(`
		WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 49999)
		INSERT INTO tracks (title, artist, album, path, year, duration)
		SELECT printf('Track %05d', i),
		       printf('Artist %04d', i / 20) || CASE WHEN i % 10 >= 8 THEN ' / Guest' ELSE '' END,
		       printf('Album %04d', i / 10),
		       printf('/music/%06d.mp3', i),
		       1970 + (i / 10) % 50,
		       200
		FROM n`)
	if err != nil {
		t.Fatalf("seeding the big library: %v", err)
	}
	return database
}

// TestOn50kLibrary runs the checks that need the 50,000-track library of the
// assessment, which is built once for all of them.
func TestOn50kLibrary(t *testing.T) {
	database := bigLibrary(t)
	t.Run("query plans", func(t *testing.T) { checkQueryPlans(t, database) })
	t.Run("legacy queries", func(t *testing.T) { checkLegacyQueryPlans(t, database) })
	t.Run("walks", func(t *testing.T) { checkWalks(t, database) })
}

// Criterion: for artist tracks, album tracks and playlist tracks on the
// 50,000-track database, the plan has no table scan and no temporary B-tree
// for ORDER BY.
func checkQueryPlans(t *testing.T, database *DB) {
	pid, err := database.CreatePlaylist(testOwner(t, database), "Big")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.write.Exec(
		`INSERT INTO playlist_tracks (playlist_id, track_id, position) SELECT ?, id, id FROM tracks WHERE id <= 2000`, pid,
	); err != nil {
		t.Fatal(err)
	}
	// The server never runs ANALYZE, so the plans are checked without statistics.
	type plan struct {
		name   string
		query  string
		args   []any
		scanOK bool // an index scan that stops at LIMIT is fine for the first page of a full list
	}
	var plans []plan
	add := func(name string, scanOK bool, query string, args []any) {
		plans = append(plans, plan{name, query, args, scanOK})
	}

	q, a := tracksQuery(0, 101)
	add("tracks first page", true, q, a)
	q, a = tracksQuery(12345, 101)
	add("tracks next page", false, q, a)

	q, a = albumsQuery(nil, 101)
	add("albums first page", true, q, a)
	q, a = albumsQuery(&albumKey{"Album 2500", "Artist 1250"}, 101)
	add("albums next page", false, q, a)

	for _, tags := range [][]string{{"Artist 0100"}, {"Artist 0100", "Artist 0100 / Guest"}, manyTags(50)} {
		q, a = artistTracksQuery(tags, nil, 101)
		add(fmt.Sprintf("artist tracks, %d tags, first page", len(tags)), false, q, a)
		q, a = artistTracksQuery(tags, &artistTrackKey{"Album 0100", "Track 01000", 1000}, 101)
		add(fmt.Sprintf("artist tracks, %d tags, next page", len(tags)), false, q, a)
	}

	for _, name := range []string{"Artist 0100", "A", "\u00a0Artist", "\xff\xff"} {
		q, a = artistTagsQuery(name)
		add(fmt.Sprintf("artist tags of %q", name), false, q, a)
	}

	q, a = albumTracksQuery("Album 0100", "Artist 0050", 0, 101)
	add("album tracks first page", false, q, a)
	q, a = albumTracksQuery("Album 0100", "Artist 0050", 1005, 101)
	add("album tracks next page", false, q, a)

	q, a = playlistTracksQuery(pid, nil, 101)
	add("playlist tracks first page", false, q, a)
	q, a = playlistTracksQuery(pid, &playlistKey{500, 501}, 101)
	add("playlist tracks next page", false, q, a)

	for _, p := range plans {
		t.Run(p.name, func(t *testing.T) {
			steps := explain(t, database, p.query, p.args)
			text := strings.Join(steps, "\n")
			if len(steps) <= 8 {
				t.Logf("plan:\n%s", text)
			}
			if strings.Contains(text, "TEMP B-TREE") {
				t.Errorf("plan uses a temporary B-tree:\n%s", text)
			}
			for _, step := range steps {
				if strings.HasPrefix(step, "SCAN ") && !(p.scanOK && strings.Contains(step, "USING INDEX")) && !strings.Contains(step, "CONSTANT") {
					t.Errorf("plan scans: %q\nfull plan:\n%s", step, text)
				}
			}
			if !strings.Contains(text, "INDEX") && !strings.Contains(text, "PRIMARY KEY") {
				t.Errorf("plan uses no index:\n%s", text)
			}
		})
	}
}

func manyTags(n int) []string {
	tags := make([]string, n)
	for i := range tags {
		tags[i] = fmt.Sprintf("Artist 0100 feat. Guest %03d", i)
	}
	return tags
}

// The legacy list queries gain the new indexes too, so they stop scanning.
func checkLegacyQueryPlans(t *testing.T, database *DB) {
	for name, tc := range map[string]struct {
		query string
		args  []any
	}{
		"album tracks": {`SELECT id, title, artist, album, path, year, duration
			FROM tracks WHERE album = ? AND artist = ? ORDER BY id`, []any{"Album 0100", "Artist 0050"}},
		"artist tracks": {`SELECT id, title, artist, album, path, year, duration
			FROM tracks WHERE artist IN (?) ORDER BY album, title`, []any{"Artist 0100"}},
		"playlist tracks": {`SELECT t.id FROM tracks t JOIN playlist_tracks pt ON t.id = pt.track_id
			WHERE pt.playlist_id = ? ORDER BY pt.position LIMIT ? OFFSET ?`, []any{1, 20, 0}},
	} {
		t.Run(name, func(t *testing.T) {
			text := strings.Join(explain(t, database, tc.query, tc.args), "\n")
			if strings.Contains(text, "TEMP B-TREE") || strings.Contains(text, "SCAN tracks") {
				t.Errorf("plan:\n%s", text)
			}
		})
	}
}

func checkWalks(t *testing.T, database *DB) {
	got, sizes := walk(t, 500, func(after string) (models.Page[models.AlbumGroup], error) {
		return database.ListAlbums(after, 500)
	})
	// Each album has its own tracks and the two tagged with a guest, so 10,000 groups.
	if len(got) != 10000 || len(sizes) != 20 {
		t.Fatalf("walked %d albums in %d pages, want 10000 in 20", len(got), len(sizes))
	}
	artists, _ := walk(t, 500, func(after string) (models.Page[models.ArtistGroup], error) {
		return database.ListArtists("", after, 500)
	})
	if len(artists) != 2500 {
		t.Fatalf("walked %d artists, want 2500", len(artists))
	}
	tracks, err := database.ListArtistTracks("Artist 0100", "", 100)
	if err != nil || len(tracks.Items) != 20 {
		t.Fatalf("artist tracks: %d items, err %v; want 20 (two albums of 10)", len(tracks.Items), err)
	}
	if _, err := database.ListTracks("", 0); err == nil {
		t.Errorf("a limit of 0 was accepted")
	}
}

// The benchmarks run the first page and a deep page of each list on the
// 50,000-track library: go test -bench List ./internal/db
func BenchmarkListAlbums(b *testing.B) {
	database := bigLibrary(b)
	deep, err := database.ListAlbums("", 5000)
	if err != nil || deep.Next == nil {
		b.Fatal(err)
	}
	for name, after := range map[string]string{"first page": "", "deep page": *deep.Next} {
		b.Run(name, func(b *testing.B) {
			for range b.N {
				if _, err := database.ListAlbums(after, 100); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

func BenchmarkListArtists(b *testing.B) {
	database := bigLibrary(b)
	b.Run("all", func(b *testing.B) {
		for range b.N {
			if _, err := database.ListArtists("", "", 100); err != nil {
				b.Fatal(err)
			}
		}
	})
	b.Run("search", func(b *testing.B) {
		for range b.N {
			if _, err := database.ListArtists("artist 12", "", 100); err != nil {
				b.Fatal(err)
			}
		}
	})
}

func BenchmarkListArtistTracks(b *testing.B) {
	database := bigLibrary(b)
	for range b.N {
		if _, err := database.ListArtistTracks("Artist 1234", "", 100); err != nil {
			b.Fatal(err)
		}
	}
}
