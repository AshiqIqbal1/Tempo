package db

import (
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// fixtureTrack is one row of the small library most search tests use.
type fixtureTrack struct {
	title, artist, album, genre string
	year                        int
}

var searchFixture = []fixtureTrack{
	{"Halo", "Beyoncé", "I Am... Sasha Fierce", "R&B", 2008},
	{"Crazy in Love", "Beyoncé", "Dangerously in Love", "R&B", 2003},
	{"Formation", "Beyoncé", "Lemonade", "R&B", 2016},
	{"Single Ladies (Put a Ring on It)", "Beyoncé", "I Am... Sasha Fierce", "R&B", 2008},
	{"Beyond the Sea", "Bobby Darin", "That's All", "Jazz", 1959},
	{"Bohemian Rhapsody", "Queen", "A Night at the Opera", "Rock", 1975},
	{"Killer Queen", "Queen", "Sheer Heart Attack", "Rock", 1974},
	{"Don't Stop Me Now", "Queen", "Jazz", "Rock", 1978},
	{"Creep", "Radiohead", "Pablo Honey", "Alternative", 1993},
	{"Karma Police", "Radiohead", "OK Computer", "Alternative", 1997},
	{"Paranoid Android", "Radiohead", "OK Computer", "Alternative", 1997},
	{"Yellow", "Coldplay", "Parachutes", "Alternative", 2000},
	{"Clocks", "Coldplay", "A Rush of Blood to the Head", "Alternative", 2002},
	{"Enter Sandman", "Metallica", "Metallica", "Metal", 1991},
	{"One", "Metallica", "...And Justice for All", "Metal", 1988},
	{"One", "U2", "Achtung Baby", "Rock", 1991},
	{"Smells Like Teen Spirit", "Nirvana", "Nevermind", "Grunge", 1991},
	{"Come as You Are", "Nirvana", "Nevermind", "Grunge", 1991},
	{"Go Your Own Way", "Fleetwood Mac", "Rumours", "Rock", 1977},
	{"Dreams", "Fleetwood Mac", "Rumours", "Rock", 1977},
	{"Hotel California", "Eagles", "Hotel California", "Rock", 1976},
	{"Jóga", "Björk", "Homogenic", "Electronic", 1997},
	{"Ænima", "Tool", "Ænima", "Metal", 1996},
	{"Ace of Spades", "Motörhead", "Ace of Spades", "Metal", 1980},
	{"Wonderwall", "Oasis", "(What's the Story) Morning Glory?", "Britpop", 1995},
	{"Hallelujah", "Jeff Buckley", "Grace", "Rock", 1994},
	{"Cafe del Mar", "Cafe Tacvba", "Re", "Latin", 1994},
	{"Yesterday", "The Beatles", "Help!", "Rock", 1965},
}

var trackSeq atomic.Int64

// addTrack stores a track with a unique path and returns its id.
func addTrack(t testing.TB, database *DB, f fixtureTrack) int64 {
	t.Helper()
	nt := NewTrack{Track: models.Track{
		Title: f.title, Artist: f.artist, Album: f.album, Genre: f.genre, Year: f.year,
		Path:     fmt.Sprintf("/music/%06d.mp3", trackSeq.Add(1)),
		Duration: 200,
	}}
	id, created, err := database.InsertTrack(nt)
	if err != nil || !created {
		t.Fatalf("InsertTrack(%+v): id=%d created=%v err=%v", f, id, created, err)
	}
	return id
}

// fixtureDB returns a database holding searchFixture. ids maps "title|artist"
// to the track id.
func fixtureDB(t testing.TB) (database *DB, ids map[string]int64) {
	t.Helper()
	database, _ = openTestDB(t)
	ids = map[string]int64{}
	for _, f := range searchFixture {
		ids[f.title+"|"+f.artist] = addTrack(t, database, f)
	}
	return database, ids
}

func titleList(tracks []models.Track) []string {
	out := make([]string, 0, len(tracks))
	for _, tr := range tracks {
		out = append(out, tr.Title)
	}
	return out
}

func artistList(tracks []models.Track) []string {
	out := make([]string, 0, len(tracks))
	for _, tr := range tracks {
		out = append(out, tr.Artist)
	}
	return out
}

func runQuery(t testing.TB, database *DB, q Query) models.Page[models.Track] {
	t.Helper()
	if q.Limit == 0 {
		q.Limit = 30
	}
	page, err := database.QueryTracks(q)
	if err != nil {
		t.Fatalf("QueryTracks(%+v): %v", q, err)
	}
	if page.Items == nil {
		t.Fatalf("QueryTracks(%+v): Items is nil, want an empty slice", q)
	}
	return page
}

func search(t testing.TB, database *DB, text string) []models.Track {
	t.Helper()
	return runQuery(t, database, Query{Text: text}).Items
}

func TestFold(t *testing.T) {
	for in, want := range map[string]string{
		"Beyoncé":           "beyonce",
		"BJÖRK":             "bjork",
		"Sigur Rós":         "sigur ros",
		"Motörhead":         "motorhead",
		"Nguyễn":            "nguyen",
		"Ænima":             "aenima",
		"Straße":            "strasse",
		"Mø":                "mo",
		"ŁÓDŹ":              "lodz",
		"Đorđe":             "dorde",
		"Cœur":              "coeur",
		"Don't Stop":        "dont stop",
		"Don’t Stop":        "dont stop",
		"  Hello \t World ": "hello world",
		"日本語のうた":            "日本語のうた",
		"":                  "",
		"AC/DC":             "ac/dc",
	} {
		if got := Fold(in); got != want {
			t.Errorf("Fold(%q) = %q, want %q", in, got, want)
		}
		if again := Fold(want); again != want {
			t.Errorf("Fold is not idempotent: Fold(%q) = %q", want, again)
		}
	}
}

// The index folds with SQLite and a replace chain; the query side folds with
// Fold. They must agree, or a query that Fold cleans up would miss the row.
func TestFoldAgreesWithTheIndex(t *testing.T) {
	database, _ := openTestDB(t)
	var samples []string
	for _, f := range specialFolds {
		samples = append(samples, "x"+f.from+"y")
	}
	for r := rune(0xC0); r <= 0x17F; r++ {
		if r == 0xD7 || r == 0xF7 { // multiplication and division signs
			continue
		}
		samples = append(samples, "x"+string(r)+"y")
	}
	for i, s := range samples {
		addTrack(t, database, fixtureTrack{title: s, artist: fmt.Sprintf("Artist %d", i), album: "Album"})
	}
	for _, s := range samples {
		folded := Fold(s)
		for _, q := range []string{s, folded} {
			if folded == "xy" { // an apostrophe: nothing is left to search for
				continue
			}
			found := false
			for _, tr := range runQuery(t, database, Query{Text: q, Limit: 500}).Items {
				if tr.Title == s {
					found = true
				}
			}
			if !found {
				t.Errorf("searching %q (folds to %q) does not find the title %q", q, folded, s)
			}
		}
	}
}

// Criterion: searching "beyonce" finds "Beyoncé".
func TestSearchIgnoresAccentsAndCase(t *testing.T) {
	database, _ := fixtureDB(t)
	want := []string{"Crazy in Love", "Formation", "Halo", "Single Ladies (Put a Ring on It)"}
	for _, q := range []string{"beyonce", "BEYONCE", "Beyoncé", "beyoncé", "BEYONCÉ", "  beyonce  "} {
		t.Run(q, func(t *testing.T) {
			got := search(t, database, q)
			if !slices.Equal(titleList(got), want) {
				t.Fatalf("search %q = %v, want %v", q, titleList(got), want)
			}
		})
	}

	for q, want := range map[string]string{
		"bjork":     "Jóga",
		"BJÖRK":     "Jóga",
		"aenima":    "Ænima",
		"motorhead": "Ace of Spades",
		"joga":      "Jóga",
	} {
		t.Run(q, func(t *testing.T) {
			got := search(t, database, q)
			if len(got) == 0 || got[0].Title != want {
				t.Fatalf("search %q = %v, want %q first", q, titleList(got), want)
			}
		})
	}
	// Tags without accents are found by a query with them.
	if got := search(t, database, "Café Tacvba"); len(got) == 0 || got[0].Artist != "Cafe Tacvba" {
		t.Errorf("search \"Café Tacvba\" = %v", artistList(got))
	}
	// Apostrophes do not matter, curly or straight.
	for _, q := range []string{"dont stop me now", "don't stop", "don’t stop"} {
		if got := search(t, database, q); len(got) == 0 || got[0].Title != "Don't Stop Me Now" {
			t.Errorf("search %q = %v, want Don't Stop Me Now first", q, titleList(got))
		}
	}
}

// Criterion: a one-character typo in an artist or a title still returns the
// intended item in the top results.
func TestSearchToleratesTypos(t *testing.T) {
	database, _ := fixtureDB(t)
	artists := map[string]string{
		"beyonse":      "Beyoncé", // substitution
		"beyoncee":     "Beyoncé", // insertion
		"byeonce":      "Beyoncé", // transposition
		"bayonse":      "Beyoncé", // two mistakes
		"radiohed":     "Radiohead",
		"radioheed":    "Radiohead",
		"coldplya":     "Coldplay",
		"metalica":     "Metallica",
		"nirvanna":     "Nirvana",
		"fleetwod mac": "Fleetwood Mac",
		"motorhed":     "Motörhead",
		"bjorc":        "Björk",
	}
	for q, artist := range artists {
		t.Run("artist "+q, func(t *testing.T) {
			got := search(t, database, q)
			if len(got) == 0 || got[0].Artist != artist {
				t.Fatalf("search %q = %v, want %q first", q, artistList(got), artist)
			}
			// Every track of that artist comes before anything else.
			n := 0
			for _, f := range searchFixture {
				if f.artist == artist {
					n++
				}
			}
			for i, tr := range got[:min(n, len(got))] {
				if tr.Artist != artist {
					t.Fatalf("search %q: result %d is %q by %q, want only %q before the rest: %v", q, i, tr.Title, tr.Artist, artist, artistList(got))
				}
			}
		})
	}
	titles := map[string]string{
		"bohemian rapsody":       "Bohemian Rhapsody",
		"bohemain rhapsody":      "Bohemian Rhapsody",
		"smells like teen spirt": "Smells Like Teen Spirit",
		"karma polise":           "Karma Police",
		"hotel califronia":       "Hotel California",
		"paranoid andriod":       "Paranoid Android",
		"wondrwall":              "Wonderwall",
		"hallelujha":             "Hallelujah",
		"enter sandmann":         "Enter Sandman",
		"crazy in lov":           "Crazy in Love",
	}
	for q, title := range titles {
		t.Run("title "+q, func(t *testing.T) {
			got := search(t, database, q)
			if len(got) == 0 || got[0].Title != title {
				t.Fatalf("search %q = %v, want %q first", q, titleList(got), title)
			}
		})
	}
}

func TestSearchDoesNotInventMatches(t *testing.T) {
	database, _ := fixtureDB(t)
	// Typos reach nearby names but not unrelated ones.
	for _, q := range []string{"zzzzqqqq", "xyzzyx", "qwxzkv", "Rammstein", "Led Zeppelin", "1234567"} {
		if got := search(t, database, q); len(got) != 0 {
			t.Errorf("search %q = %v, want nothing", q, titleList(got))
		}
	}
	// A word that has an exact match does not also pull in near misses.
	got := search(t, database, "queen")
	if !slices.Equal(titleList(got), []string{"Bohemian Rhapsody", "Don't Stop Me Now", "Killer Queen"}) {
		t.Errorf("search queen = %v", titleList(got))
	}
}

// Criterion: an empty library or a query with no match is an empty list, not
// an error.
func TestSearchOnEmptyLibraryAndNoMatch(t *testing.T) {
	empty, _ := openTestDB(t)
	full, _ := fixtureDB(t)
	for _, q := range []Query{
		{Text: "anything"}, {Text: "beyonce"}, {Text: "a"}, {Text: "ab"}, {Text: "  "},
		{Artist: "nobody"}, {Genre: "polka"}, {Year: 1999}, {Decade: 1990},
		{Text: "x", Artist: "y", Album: "z", Genre: "g", Year: 2000},
		{},
	} {
		for name, database := range map[string]*DB{"empty": empty, "full": full} {
			page, err := database.QueryTracks(withLimit(q, 10))
			if err != nil {
				t.Fatalf("%s library, %+v: %v", name, q, err)
			}
			if page.Items == nil {
				t.Errorf("%s library, %+v: Items is nil", name, q)
			}
			if name == "empty" && (len(page.Items) != 0 || page.Next != nil) {
				t.Errorf("empty library, %+v: %d items, next %v", q, len(page.Items), page.Next)
			}
		}
	}
	for _, q := range []string{"zzzzqqqq", "no such song at all", "Ω", "\U0001F600\U0001F600\U0001F600"} {
		page := runQuery(t, full, Query{Text: q})
		if len(page.Items) != 0 || page.Next != nil {
			t.Errorf("search %q = %v next %v, want an empty page", q, titleList(page.Items), page.Next)
		}
	}
}

func withLimit(q Query, limit int) Query {
	q.Limit = limit
	return q
}

// What a person types is never FTS5 syntax or a LIKE pattern.
func TestSearchTextIsNeverQuerySyntax(t *testing.T) {
	database, _ := fixtureDB(t)
	for _, q := range []string{
		`"`, `""`, `"""`, `'`, `AND`, `OR`, `NOT`, `NEAR(halo queen)`, `title:halo`, `artist:`, `*`, `ha*`, `^halo`,
		`(halo`, `halo)`, `halo -queen`, `-`, `+`, `{`, `}`, `\`, `%`, `_`, `halo"`, `a"b`, `"unterminated`,
		`halo OR queen`, `halo AND NOT queen`, "halo\ttab", "line\nbreak", "\u200b", "é", strings.Repeat("x", 4000),
		strings.Repeat("halo ", 300), `rank`, `track_search`, `MATCH`, `halo; DROP TABLE tracks`,
	} {
		t.Run(q, func(t *testing.T) {
			if _, err := database.QueryTracks(Query{Text: q, Limit: 10}); err != nil {
				t.Fatalf("search %q: %v", q, err)
			}
		})
	}
	// The same words as syntax find nothing, because they are searched for as text.
	for _, q := range []string{`halo OR queen`, `title:halo`, `ha*`, `NEAR(halo queen)`} {
		if got := search(t, database, q); len(got) != 0 {
			t.Errorf("search %q = %v, want nothing", q, titleList(got))
		}
	}
	// Wildcards match themselves only.
	special, _ := openTestDB(t)
	addTrack(t, special, fixtureTrack{title: "100% pure", artist: "Plain", album: "A"})
	addTrack(t, special, fixtureTrack{title: "snake_case", artist: "Plain", album: "A"})
	addTrack(t, special, fixtureTrack{title: "snakeXcase", artist: "Plain", album: "A"})
	for q, want := range map[string][]string{
		"%":          {"100% pure"},
		"_":          {"snake_case"},
		"snake_case": {"snake_case"},
		"e_c":        {"snake_case"},
		"0% p":       {"100% pure"},
		"%%":         nil,
	} {
		if got := titleList(search(t, special, q)); !slices.Equal(got, want) {
			t.Errorf("search %q = %v, want %v", q, got, want)
		}
	}
}

// Stable relevance ordering: how a track matches decides its place, and ties
// are broken by title and then by id, so the order never changes between calls.
func TestSearchRelevanceOrder(t *testing.T) {
	database, _ := openTestDB(t)
	order := []fixtureTrack{
		{"Halo", "Zed", "Zulu", "", 0},            // the title is the query
		{"Halo Effect", "Zed", "Zulu", "", 0},     // the title starts with it
		{"Song", "Halo Band", "Zulu", "", 0},      // the artist starts with it
		{"Song 2", "Zed", "Halo Hits", "", 0},     // the album starts with it
		{"Ave Halo", "Zed", "Zulu", "", 0},        // a word of the title
		{"Song 3", "Zed", "Zulu", "Halo", 0},      // the genre
		{"Unhaloed", "Zed", "Zulu", "", 0},        // inside a word
		{"Halohalo", "Zed", "Zulu", "", 0},        // inside a word, but a title prefix
		{"Song 4", "Zed", "Greatest Halo", "", 0}, // a word of the album
	}
	// Insert in a scrambled order so id order is not the answer.
	scramble := []int{4, 8, 1, 6, 0, 7, 3, 5, 2}
	ids := make([]int64, len(order))
	for _, i := range scramble {
		ids[i] = addTrack(t, database, order[i])
	}
	got := titleList(search(t, database, "halo"))
	want := []string{"Halo", "Halo Effect", "Halohalo", "Song", "Song 2", "Ave Halo", "Song 4", "Unhaloed", "Song 3"}
	if !slices.Equal(got, want) {
		t.Fatalf("search halo =\n %v\nwant\n %v", got, want)
	}
	for range 5 {
		if again := titleList(search(t, database, "halo")); !slices.Equal(again, got) {
			t.Fatalf("the order changed between calls:\n %v\n %v", got, again)
		}
	}

	// Equal matches are ordered by title, ignoring case and accents, then id.
	ties, _ := openTestDB(t)
	first := addTrack(t, ties, fixtureTrack{title: "Zebra Song", artist: "Tie", album: "T"})
	second := addTrack(t, ties, fixtureTrack{title: "Zebra Song", artist: "Tie", album: "T"})
	addTrack(t, ties, fixtureTrack{title: "apple song", artist: "Tie", album: "T"})
	addTrack(t, ties, fixtureTrack{title: "Éclair song", artist: "Tie", album: "T"})
	res := search(t, ties, "tie")
	if !slices.Equal(titleList(res), []string{"apple song", "Éclair song", "Zebra Song", "Zebra Song"}) {
		t.Fatalf("ties = %v", titleList(res))
	}
	if res[2].ID != first || res[3].ID != second {
		t.Errorf("identical titles are ordered %d, %d; want %d, %d", res[2].ID, res[3].ID, first, second)
	}
}

func TestSearchSeveralWords(t *testing.T) {
	database, _ := fixtureDB(t)
	for q, want := range map[string]string{
		"beyonce halo":                   "Halo",
		"halo beyonce":                   "Halo",
		"hotel california":               "Hotel California",
		"california hotel":               "Hotel California",
		"queen rhapsody":                 "Bohemian Rhapsody",
		"u2 one":                         "One",
		"metallica one":                  "One",
		"sandman metallica":              "Enter Sandman",
		"sasha fierce single":            "Single Ladies (Put a Ring on It)",
		"beyonse halo":                   "Halo", // a typo in one word
		"hotel califronia eagles":        "Hotel California",
		"don't stop":                     "Don't Stop Me Now",
		"morning glory wonderwall oasis": "Wonderwall",
	} {
		t.Run(q, func(t *testing.T) {
			got := search(t, database, q)
			if len(got) == 0 || got[0].Title != want {
				t.Fatalf("search %q = %v, want %q first", q, titleList(got), want)
			}
		})
	}
	// Every word has to match.
	if got := search(t, database, "beyonce sandman"); len(got) != 0 {
		t.Errorf("search \"beyonce sandman\" = %v, want nothing", titleList(got))
	}
	if got := search(t, database, "u2 one"); len(got) != 1 || got[0].Artist != "U2" {
		t.Errorf("search \"u2 one\" = %v by %v, want only U2's", titleList(got), artistList(got))
	}
}

func TestSearchShortQueries(t *testing.T) {
	database, _ := fixtureDB(t)
	if got := search(t, database, "u2"); len(got) != 1 || got[0].Artist != "U2" {
		t.Errorf("search u2 = %v by %v", titleList(got), artistList(got))
	}
	got := search(t, database, "q")
	if len(got) < 3 || !slices.Equal(artistList(got[:3]), []string{"Queen", "Queen", "Queen"}) {
		t.Errorf("search q = %v by %v, want the artist that starts with q first", titleList(got), artistList(got))
	}
	for _, tr := range got {
		if !strings.Contains(strings.ToLower(tr.Title+tr.Artist+tr.Album+tr.Genre), "q") {
			t.Errorf("search q returned %q by %q, which has no q", tr.Title, tr.Artist)
		}
	}
	if got := search(t, database, "xx"); len(got) != 0 {
		t.Errorf("search xx = %v, want nothing", titleList(got))
	}
}

// Criterion: results are capped and keyset paged.
func TestSearchPagesWalkEveryResultOnce(t *testing.T) {
	database, _ := openTestDB(t)
	var all []int64
	for i := range 120 {
		all = append(all, addTrack(t, database, fixtureTrack{
			title: fmt.Sprintf("Halo Remix %03d", i), artist: fmt.Sprintf("Artist %d", i%7), album: "Remixes",
		}))
	}
	for i := range 15 {
		all = append(all, addTrack(t, database, fixtureTrack{
			title: fmt.Sprintf("Ave Halo %02d", i), artist: "Other", album: "Misc",
		}))
	}
	whole := runQuery(t, database, Query{Text: "halo", Limit: 500})
	if len(whole.Items) != len(all) || whole.Next != nil {
		t.Fatalf("one big page has %d items, next %v; want %d", len(whole.Items), whole.Next, len(all))
	}
	// Title prefixes come before the words.
	if !strings.HasPrefix(whole.Items[119].Title, "Halo Remix") || !strings.HasPrefix(whole.Items[120].Title, "Ave Halo") {
		t.Fatalf("relevance order is wrong around the boundary: %q then %q", whole.Items[119].Title, whole.Items[120].Title)
	}
	for _, limit := range []int{1, 7, 50, 135, 136, 500} {
		t.Run(fmt.Sprintf("limit %d", limit), func(t *testing.T) {
			got, sizes := walk(t, limit, func(after string) (models.Page[models.Track], error) {
				return database.QueryTracks(Query{Text: "halo", Limit: limit, After: after})
			})
			if !slices.Equal(trackIDs(got), trackIDs(whole.Items)) {
				t.Fatalf("walking %d at a time gave a different list than one page (%d vs %d items)", limit, len(got), len(whole.Items))
			}
			wantPages := (len(all) + limit - 1) / limit
			if len(sizes) != wantPages {
				t.Errorf("%d pages, want %d", len(sizes), wantPages)
			}
		})
	}
	// A page of exactly the remaining items has no cursor.
	p := runQuery(t, database, Query{Text: "halo", Limit: len(all)})
	if p.Next != nil {
		t.Errorf("a page holding every result has a next cursor")
	}
	p = runQuery(t, database, Query{Text: "halo", Limit: len(all) - 1})
	if p.Next == nil || len(p.Items) != len(all)-1 {
		t.Errorf("a page one short of every result: %d items, next %v", len(p.Items), p.Next)
	}
}

// Typo matches page the same way as exact ones, including across the point
// where the list switches from one kind of match to the other.
func TestFuzzyResultsPage(t *testing.T) {
	database, _ := openTestDB(t)
	for i := range 40 {
		addTrack(t, database, fixtureTrack{title: fmt.Sprintf("Song %02d", i), artist: "Beyoncé", album: "A"})
	}
	whole := runQuery(t, database, Query{Text: "beyonse", Limit: 500})
	if len(whole.Items) != 40 {
		t.Fatalf("typo search found %d tracks, want 40", len(whole.Items))
	}
	got, _ := walk(t, 6, func(after string) (models.Page[models.Track], error) {
		return database.QueryTracks(Query{Text: "beyonse", Limit: 6, After: after})
	})
	if !slices.Equal(trackIDs(got), trackIDs(whole.Items)) {
		t.Fatalf("walking a typo search gave %v, want %v", trackIDs(got), trackIDs(whole.Items))
	}
}

// Rows added or removed between two pages never repeat or skip a result.
func TestSearchPagingSurvivesChanges(t *testing.T) {
	database, _ := openTestDB(t)
	var ids []int64
	for i := range 30 {
		ids = append(ids, addTrack(t, database, fixtureTrack{title: fmt.Sprintf("Halo %02d", i), artist: "A", album: "B"}))
	}
	first := runQuery(t, database, Query{Text: "halo", Limit: 10})
	if first.Next == nil {
		t.Fatal("no next cursor")
	}
	// Remove a track that has not been returned yet and one that has, then add
	// one that sorts after the cursor and one that sorts before it.
	if err := database.MarkMissing(t.Context(), []int64{ids[2], ids[15]}, time.Now()); err != nil {
		t.Fatal(err)
	}
	late := addTrack(t, database, fixtureTrack{title: "Halo 99", artist: "A", album: "B"})
	addTrack(t, database, fixtureTrack{title: "Halo 00a", artist: "A", album: "B"})

	seen := map[int64]bool{}
	for _, tr := range first.Items {
		seen[tr.ID] = true
	}
	after := *first.Next
	for range 20 {
		p := runQuery(t, database, Query{Text: "halo", Limit: 10, After: after})
		for _, tr := range p.Items {
			if seen[tr.ID] {
				t.Fatalf("track %d (%q) was returned twice", tr.ID, tr.Title)
			}
			seen[tr.ID] = true
		}
		if p.Next == nil {
			break
		}
		after = *p.Next
	}
	if seen[ids[15]] && !slices.Contains(trackIDs(first.Items), ids[15]) {
		t.Errorf("a track removed before its page was still returned")
	}
	for i, id := range ids {
		if id == ids[2] || id == ids[15] {
			continue
		}
		if !seen[id] {
			t.Errorf("track %d (Halo %02d) was skipped", id, i)
		}
	}
	if !seen[late] {
		t.Errorf("a track added after the cursor was not returned")
	}
}

func TestSearchCursorValidation(t *testing.T) {
	database, _ := fixtureDB(t)
	searchPage := runQuery(t, database, Query{Text: "beyonce", Limit: 2})
	listPage := runQuery(t, database, Query{Limit: 2})
	albums, err := database.ListAlbums("", 2)
	if err != nil || albums.Next == nil || searchPage.Next == nil || listPage.Next == nil {
		t.Fatalf("setup: %v %v %v %v", err, albums.Next, searchPage.Next, listPage.Next)
	}
	for name, q := range map[string]Query{
		"garbage":                  {Text: "beyonce", After: "!!!"},
		"truncated":                {Text: "beyonce", After: (*searchPage.Next)[:len(*searchPage.Next)-3]},
		"huge":                     {Text: "beyonce", After: strings.Repeat("A", 5000)},
		"a list cursor on search":  {Text: "beyonce", After: *listPage.Next},
		"a search cursor on list":  {After: *searchPage.Next},
		"an album cursor":          {Text: "beyonce", After: *albums.Next},
		"an album cursor on list":  {After: *albums.Next},
		"an empty json cursor":     {Text: "beyonce", After: "e30"},
		"a search cursor on genre": {Genre: "R&B", After: *searchPage.Next},
	} {
		t.Run(name, func(t *testing.T) {
			q.Limit = 5
			if _, err := database.QueryTracks(q); !errors.Is(err, ErrInvalidCursor) {
				t.Errorf("err = %v, want ErrInvalidCursor", err)
			}
		})
	}
	for _, limit := range []int{0, -1} {
		if _, err := database.QueryTracks(Query{Text: "beyonce", Limit: limit}); err == nil {
			t.Errorf("limit %d was accepted", limit)
		}
	}
	for name, q := range map[string]Query{
		"negative year":   {Year: -1, Limit: 5},
		"negative decade": {Decade: -10, Limit: 5},
		"nul in text":     {Text: "a\x00b", Limit: 5},
		"bad utf-8":       {Text: "\xff\xfe", Limit: 5},
		"nul in artist":   {Artist: "a\x00b", Limit: 5},
	} {
		if _, err := database.QueryTracks(q); !errors.Is(err, ErrInvalidQuery) {
			t.Errorf("%s: err = %v, want ErrInvalidQuery", name, err)
		}
	}
	// ListTracks still makes and reads the cursors it always did.
	list, err := database.ListTracks("", 3)
	if err != nil || list.Next == nil {
		t.Fatal(err)
	}
	viaQuery := runQuery(t, database, Query{Limit: 3})
	if *list.Next != *viaQuery.Next {
		t.Errorf("ListTracks cursor %q differs from the Query cursor %q", *list.Next, *viaQuery.Next)
	}
}

func TestQueryFilters(t *testing.T) {
	database, _ := fixtureDB(t)
	for name, tc := range map[string]struct {
		q    Query
		want []string // titles, in any order
	}{
		"artist":              {Query{Artist: "queen"}, []string{"Bohemian Rhapsody", "Killer Queen", "Don't Stop Me Now"}},
		"artist case":         {Query{Artist: "QUEEN"}, []string{"Bohemian Rhapsody", "Killer Queen", "Don't Stop Me Now"}},
		"artist accent":       {Query{Artist: "beyonce"}, []string{"Halo", "Crazy in Love", "Formation", "Single Ladies (Put a Ring on It)"}},
		"artist accented":     {Query{Artist: "Björk"}, []string{"Jóga"}},
		"artist part":         {Query{Artist: "fleetwood"}, []string{"Go Your Own Way", "Dreams"}},
		"artist words":        {Query{Artist: "mac fleetwood"}, []string{"Go Your Own Way", "Dreams"}},
		"artist short":        {Query{Artist: "u2"}, []string{"One"}},
		"artist none":         {Query{Artist: "nobody"}, nil},
		"artist is not title": {Query{Artist: "halo"}, nil},
		"album":               {Query{Album: "rumours"}, []string{"Go Your Own Way", "Dreams"}},
		"album words":         {Query{Album: "night opera"}, []string{"Bohemian Rhapsody"}},
		"album accent":        {Query{Album: "aenima"}, []string{"Ænima"}},
		"genre":               {Query{Genre: "metal"}, []string{"Enter Sandman", "One", "Ænima", "Ace of Spades"}},
		"genre symbols":       {Query{Genre: "r&b"}, []string{"Halo", "Crazy in Love", "Formation", "Single Ladies (Put a Ring on It)"}},
		"genre is not album":  {Query{Genre: "jazz"}, []string{"Beyond the Sea"}},
		"year":                {Query{Year: 1991}, []string{"Enter Sandman", "One", "Smells Like Teen Spirit", "Come as You Are"}},
		"decade":              {Query{Decade: 1970}, []string{"Bohemian Rhapsody", "Killer Queen", "Don't Stop Me Now", "Go Your Own Way", "Dreams", "Hotel California"}},
		"decade 2000s":        {Query{Decade: 2000}, []string{"Crazy in Love", "Halo", "Single Ladies (Put a Ring on It)", "Yellow", "Clocks"}},
		"year not in decade":  {Query{Year: 1975, Decade: 1990}, nil},
		"year in decade":      {Query{Year: 1975, Decade: 1970}, []string{"Bohemian Rhapsody"}},
		"all of them": {Query{Artist: "queen", Genre: "rock", Decade: 1970, Album: "jazz"},
			[]string{"Don't Stop Me Now"}},
		"text and artist":  {Query{Text: "love", Artist: "beyonce"}, []string{"Crazy in Love"}},
		"text and year":    {Query{Text: "one", Year: 1991}, []string{"One"}},
		"text and genre":   {Query{Text: "one", Genre: "metal"}, []string{"One"}},
		"text and decade":  {Query{Text: "queen", Decade: 1970}, []string{"Bohemian Rhapsody", "Killer Queen", "Don't Stop Me Now"}},
		"typo and artist":  {Query{Text: "halo", Artist: "beyonse"}, nil}, // filters are not typo tolerant
		"typo text artist": {Query{Text: "halow", Artist: "beyonce"}, []string{"Halo"}},
	} {
		t.Run(name, func(t *testing.T) {
			page := runQuery(t, database, tc.q)
			got := titleList(page.Items)
			if !sameSet(got, tc.want) {
				t.Fatalf("%+v = %v, want %v", tc.q, got, tc.want)
			}
		})
	}
}

func sameSet(a, b []string) bool {
	a, b = slices.Clone(a), slices.Clone(b)
	slices.Sort(a)
	slices.Sort(b)
	return slices.Equal(a, b)
}

// With no text the matches come in id order and page by id, like ListTracks.
func TestQueryFiltersPageByID(t *testing.T) {
	database, ids := fixtureDB(t)
	want := []int64{ids["Halo|Beyoncé"], ids["Crazy in Love|Beyoncé"], ids["Formation|Beyoncé"], ids["Single Ladies (Put a Ring on It)|Beyoncé"]}
	got, sizes := walk(t, 3, func(after string) (models.Page[models.Track], error) {
		return database.QueryTracks(Query{Artist: "beyonce", Limit: 3, After: after})
	})
	if !slices.Equal(trackIDs(got), want) || !slices.Equal(sizes, []int{3, 1}) {
		t.Fatalf("ids %v in pages %v, want %v in [3 1]", trackIDs(got), sizes, want)
	}
	// The unfiltered query is the whole library in id order.
	all, _ := walk(t, 5, func(after string) (models.Page[models.Track], error) {
		return database.QueryTracks(Query{Limit: 5, After: after})
	})
	if len(all) != len(searchFixture) || !slices.IsSorted(trackIDs(all)) {
		t.Fatalf("the unfiltered query returned %d tracks, sorted %v", len(all), slices.IsSorted(trackIDs(all)))
	}
	// A filter on a missing track hides it.
	if err := database.MarkMissing(t.Context(), []int64{want[0]}, time.Now()); err != nil {
		t.Fatal(err)
	}
	if got := runQuery(t, database, Query{Artist: "beyonce"}).Items; len(got) != 3 {
		t.Errorf("%d tracks after one went missing, want 3", len(got))
	}
}

// The columns that a join query reads are the ones every other track query reads.
func TestQualifiedTrackColumnsMatchTrackColumns(t *testing.T) {
	if got := strings.ReplaceAll(qualifiedTrackColumns("t"), "t.", ""); got != trackColumns {
		t.Errorf("qualifiedTrackColumns(\"t\") without its alias is\n %s\nwant\n %s", got, trackColumns)
	}
}

// The filtered listing walks the FTS index in rowid order, so it needs no sort.
func TestFilterQueriesNeedNoSort(t *testing.T) {
	database, _ := fixtureDB(t)
	sp, err := newSpec(Query{Artist: "beyonce", Genre: "r&b", Year: 2008, Limit: 30})
	if err != nil {
		t.Fatal(err)
	}
	text, args := sp.listSQL(0, 31)
	plan := strings.Join(explain(t, database, text, args), "\n")
	if strings.Contains(plan, "TEMP B-TREE") {
		t.Errorf("the filter query sorts:\n%s", plan)
	}
}

// Criterion: adding, changing and deleting a file through a scan updates the
// index. The scan writes with UpsertTracks and MarkMissing; the triggers keep
// the index in step for those and for every other write.
func TestIndexFollowsTheTracksTable(t *testing.T) {
	database, _ := openTestDB(t)
	now := time.Now()
	up := func(path, title, artist string) int64 {
		t.Helper()
		ids, err := database.UpsertTracks(t.Context(), []NewTrack{{Track: models.Track{
			Title: title, Artist: artist, Album: "Album", Genre: "Pop", Year: 2020, Path: path,
		}}}, now)
		if err != nil {
			t.Fatal(err)
		}
		return ids[0]
	}
	indexed := func() []int64 { return indexedIDs(t, database) }
	found := func(text string) bool {
		t.Helper()
		return len(search(t, database, text)) > 0
	}

	// Add.
	id := up("/m/1.mp3", "Zanzibar Dreams", "Quokka")
	if !found("zanzibar") || !found("quokka") || !found("zanzibar dreamz") {
		t.Fatalf("an added track is not found: %v", titleList(search(t, database, "zanzibar")))
	}
	if got := indexed(); !slices.Equal(got, []int64{id}) {
		t.Fatalf("indexed ids = %v, want [%d]", got, id)
	}

	// Change the tags: the old words go, the new ones come, the id stays.
	if got := up("/m/1.mp3", "Walrus Anthem", "Narwhal"); got != id {
		t.Fatalf("an edit changed the id from %d to %d", id, got)
	}
	if found("zanzibar") || found("quokka") {
		t.Errorf("the old tags are still found after an edit")
	}
	if !found("walrus") || !found("narwhal") {
		t.Errorf("the new tags are not found after an edit")
	}
	if got := indexed(); !slices.Equal(got, []int64{id}) {
		t.Fatalf("indexed ids after an edit = %v, want [%d]", got, id)
	}

	// A re-read that changes no tag leaves it findable (and indexed once).
	up("/m/1.mp3", "Walrus Anthem", "Narwhal")
	if !found("walrus") || len(search(t, database, "walrus")) != 1 {
		t.Errorf("an unchanged re-read broke the index")
	}

	// Delete: the scan marks the track missing.
	if err := database.MarkMissing(t.Context(), []int64{id}, now); err != nil {
		t.Fatal(err)
	}
	if found("walrus") || found("narwhal") || found("walrous") {
		t.Errorf("a missing track is still found")
	}
	if got := indexed(); len(got) != 0 {
		t.Errorf("a missing track is still indexed: %v", got)
	}

	// The file comes back unchanged.
	if err := database.RestoreTracks(t.Context(), []int64{id}); err != nil {
		t.Fatal(err)
	}
	if !found("walrus") {
		t.Errorf("a restored track is not found")
	}
	// The file comes back with new tags.
	if err := database.MarkMissing(t.Context(), []int64{id}, now); err != nil {
		t.Fatal(err)
	}
	up("/m/1.mp3", "Otter Waltz", "Narwhal")
	if found("walrus") || !found("otter") {
		t.Errorf("a track that returned with new tags: walrus=%v otter=%v", found("walrus"), found("otter"))
	}

	// A deleted row (another tool, a test) leaves the index too.
	if _, err := database.write.Exec("DELETE FROM tracks WHERE id = ?", id); err != nil {
		t.Fatal(err)
	}
	if found("otter") || len(indexed()) != 0 {
		t.Errorf("a deleted row is still indexed: %v", indexed())
	}

	// InsertTrack and plain SQL inserts are indexed too.
	addTrack(t, database, fixtureTrack{title: "Gecko Song", artist: "Lizard", album: "Reptiles"})
	if _, err := database.write.Exec(`INSERT INTO tracks (title, artist, album, path) VALUES ('Iguana Song', 'Lizard', 'Reptiles', '/m/raw.mp3')`); err != nil {
		t.Fatal(err)
	}
	if !found("gecko") || !found("iguana") || len(indexed()) != 2 {
		t.Errorf("gecko=%v iguana=%v indexed=%v", found("gecko"), found("iguana"), indexed())
	}
	// A track inserted as missing is not indexed.
	if _, err := database.write.Exec(`INSERT INTO tracks (title, artist, album, path, missing_since) VALUES ('Newt Song', 'Lizard', 'Reptiles', '/m/newt.mp3', 5)`); err != nil {
		t.Fatal(err)
	}
	if found("newt") || len(indexed()) != 2 {
		t.Errorf("a track inserted as missing is indexed")
	}
}

func indexedIDs(t testing.TB, database *DB) []int64 {
	t.Helper()
	rows, err := database.read.Query("SELECT rowid FROM track_search ORDER BY rowid")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return ids
}

// Criterion: the migration runs on an existing database without losing rows,
// and backfills the index.
func TestMigrationV9BackfillsTheSearchIndex(t *testing.T) {
	if latestVersion() < 9 {
		t.Fatalf("latestVersion() = %d, want at least 9", latestVersion())
	}
	dir := t.TempDir()
	path := buildFixture(t, dir, 8)
	conn := rawDB(t, path)
	if got := pragmaString(t, conn, "user_version"); got != "8" {
		t.Fatalf("fixture user_version = %q, want 8", got)
	}
	for i, f := range searchFixture {
		if _, err := conn.Exec(`INSERT INTO tracks (title, artist, album, genre, year, path, duration) VALUES (?, ?, ?, ?, ?, ?, 200)`,
			f.title, f.artist, f.album, f.genre, f.year, fmt.Sprintf("/old/%d.mp3", i)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := conn.Exec(`UPDATE tracks SET missing_since = 100 WHERE title = 'Halo'`); err != nil {
		t.Fatal(err)
	}
	before := countRows(t, conn, "SELECT COUNT(*) FROM tracks")
	titlesBefore := queryStrings(t, conn, "SELECT title || '|' || artist || '|' || album || '|' || path FROM tracks ORDER BY id")
	entriesBefore := playlistRows(t, conn)
	if before < len(searchFixture) {
		t.Fatalf("setup: %d tracks", before)
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("New on a version 8 database: %v", err)
	}
	defer database.Close()

	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	bak := rawDB(t, path+".pre-v9.bak")
	if got := pragmaString(t, bak, "user_version"); got != "8" {
		t.Errorf("pre-v9 backup user_version = %q, want 8", got)
	}
	if n := countRows(t, bak, "SELECT COUNT(*) FROM tracks"); n != before {
		t.Errorf("backup holds %d tracks, want %d", n, before)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks"); n != before {
		t.Errorf("%d tracks after the migration, want %d", n, before)
	}
	if got := queryStrings(t, conn, "SELECT title || '|' || artist || '|' || album || '|' || path FROM tracks ORDER BY id"); !slices.Equal(got, titlesBefore) {
		t.Errorf("track rows changed")
	}
	if after := playlistRows(t, conn); !slices.Equal(after, entriesBefore) {
		t.Errorf("playlist entries changed")
	}
	assertNoForeignKeyViolations(t, conn)

	// Every visible track is indexed, and the missing one is not.
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE missing_since IS NULL"); len(indexedIDs(t, database)) != n {
		t.Errorf("%d tracks are indexed, want %d", len(indexedIDs(t, database)), n)
	}
	if got := titleList(search(t, database, "beyonce")); !slices.Equal(got, []string{"Crazy in Love", "Formation", "Single Ladies (Put a Ring on It)"}) {
		t.Errorf("search beyonce after the migration = %v", got)
	}
	if got := search(t, database, "halo"); len(got) != 0 {
		t.Errorf("a missing track is found after the migration: %v", titleList(got))
	}
	if got := search(t, database, "aenima"); len(got) == 0 {
		t.Errorf("search aenima after the migration finds nothing")
	}
	if got := search(t, database, "metalica"); len(got) == 0 || got[0].Artist != "Metallica" {
		t.Errorf("a typo search after the migration = %v", titleList(got))
	}
	// New rows after the migration are indexed too.
	addTrack(t, database, fixtureTrack{title: "After Upgrade", artist: "New", album: "N"})
	if len(search(t, database, "after upgrade")) != 1 {
		t.Errorf("a track added after the migration is not found")
	}
	if got := pragmaString(t, conn, "integrity_check"); got != "ok" {
		t.Errorf("integrity_check = %q", got)
	}
}

func TestFreshDatabaseHasTheSearchIndex(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	var sqlText string
	if err := conn.QueryRow("SELECT sql FROM sqlite_master WHERE name = 'track_search'").Scan(&sqlText); err != nil {
		t.Fatalf("no track_search table: %v", err)
	}
	if !strings.Contains(sqlText, "fts5") || !strings.Contains(sqlText, "trigram") {
		t.Errorf("track_search is %q, want an FTS5 table with the trigram tokenizer", sqlText)
	}
	if got := search(t, database, "anything"); len(got) != 0 {
		t.Errorf("a fresh database finds %v", titleList(got))
	}
	// A tool that opens the file without Tempo's pragmas can still write tracks.
	if _, err := conn.Exec(`INSERT INTO tracks (title, artist, album, path) VALUES ('Raw', 'Tool', 'A', '/raw.mp3')`); err != nil {
		t.Fatalf("a plain connection cannot insert a track: %v", err)
	}
	if len(search(t, database, "raw")) != 1 {
		t.Errorf("a track inserted by a plain connection is not found")
	}
}

// Criterion: search stays fast on a generated library of at least 20,000
// tracks. The test prints what it measures; run it with -v to see the numbers.
//
// Under the race detector SQLite runs about thirty times slower and the time
// budgets do not apply, so the library has 2,000 tracks there and the test
// only checks the results.
func TestSearchSpeedOnA20kLibrary(t *testing.T) {
	n := 20000
	if raceEnabled {
		n = 2000
	}
	database := searchLibrary(t, n)
	if got := countRows(t, database.read, "SELECT COUNT(*) FROM tracks"); got != n {
		t.Fatalf("%d tracks, want %d", got, n)
	}
	cases := []struct {
		name   string
		q      Query
		budget time.Duration
	}{
		{"artist", Query{Text: "Mirelle Voss"}, 80 * time.Millisecond},
		{"accent folded", Query{Text: "beyonce"}, 80 * time.Millisecond},
		{"title words", Query{Text: "silver harbor"}, 80 * time.Millisecond},
		{"artist and title", Query{Text: "mirelle silver"}, 80 * time.Millisecond},
		{"common three letters", Query{Text: "the"}, 150 * time.Millisecond},
		{"one letter", Query{Text: "a"}, 250 * time.Millisecond},
		{"typo", Query{Text: "mirele vos"}, 300 * time.Millisecond},
		{"no match", Query{Text: "qxzvkw"}, 300 * time.Millisecond},
		{"filters", Query{Artist: "mirelle", Decade: 1990}, 80 * time.Millisecond},
		{"text and filters", Query{Text: "silver", Genre: "jazz", Decade: 1990}, 80 * time.Millisecond},
		{"list page", Query{}, 40 * time.Millisecond},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			q := tc.q
			q.Limit = 30
			if _, err := database.QueryTracks(q); err != nil { // warm up
				t.Fatal(err)
			}
			var worst, total time.Duration
			runs := 7
			if raceEnabled {
				runs = 1 // the budgets do not apply under the race detector
			}
			var items int
			for range runs {
				start := time.Now()
				page, err := database.QueryTracks(q)
				d := time.Since(start)
				if err != nil {
					t.Fatal(err)
				}
				items = len(page.Items)
				total += d
				worst = max(worst, d)
			}
			t.Logf("%-22s %2d items  mean %6.1f ms  worst %6.1f ms", tc.name, items, ms(total/time.Duration(runs)), ms(worst))
			if !raceEnabled && worst > tc.budget {
				t.Errorf("worst %v is over the %v budget on %d tracks", worst, tc.budget, n)
			}
		})
	}
	// The results are right on the big library too.
	if got := search(t, database, "beyonce"); len(got) == 0 || got[0].Artist != "Beyoncé" {
		t.Errorf("search beyonce on 20k tracks = %v by %v", titleList(got), artistList(got))
	}
	if got := search(t, database, "beyonse"); len(got) == 0 || got[0].Artist != "Beyoncé" {
		t.Errorf("search beyonse on 20k tracks = %v by %v", titleList(got), artistList(got))
	}
}

func ms(d time.Duration) float64 { return float64(d) / float64(time.Millisecond) }

func BenchmarkSearch(b *testing.B) {
	database := searchLibrary(b, 20000)
	for _, tc := range []struct {
		name string
		q    Query
	}{
		{"artist", Query{Text: "Mirelle Voss"}},
		{"accent folded", Query{Text: "beyonce"}},
		{"title words", Query{Text: "silver harbor"}},
		{"common three letters", Query{Text: "the"}},
		{"one letter", Query{Text: "a"}},
		{"typo", Query{Text: "mirele vos"}},
		{"no match", Query{Text: "qxzvkw"}},
		{"filters", Query{Artist: "mirelle", Decade: 1990}},
		{"text and filters", Query{Text: "silver", Genre: "jazz", Decade: 1990}},
		{"list page", Query{}},
	} {
		b.Run(tc.name, func(b *testing.B) {
			q := tc.q
			q.Limit = 30
			for range b.N {
				if _, err := database.QueryTracks(q); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

// searchLibrary builds a library of n tracks from fixed word lists, so the
// trigram index has realistic overlap between names. About one track in 400 is
// by Beyoncé, and the rest are spread over a few hundred artists.
func searchLibrary(tb testing.TB, n int) *DB {
	tb.Helper()
	database, _ := openTestDB(tb)
	firsts := []string{"Mirelle", "Tomas", "Aurora", "Kasper", "Linnea", "Oskar", "Ines", "Rafael", "Sunniva", "Dmitri", "Helena", "Bruno", "Camille", "Viktor", "Noor", "Elias", "Petra", "Jonas", "Salma", "Anton"}
	lasts := []string{"Voss", "Lindqvist", "Okafor", "Marchetti", "Haugen", "Delacroix", "Brandt", "Nakamura", "Ferreira", "Kowalski", "Lund", "Moreau", "Santoro", "Eriksen", "Vargas", "Holm", "Bianchi", "Dupont", "Sato", "Novak"}
	adjectives := []string{"Silver", "Midnight", "Golden", "Broken", "Quiet", "Electric", "Paper", "Velvet", "Hollow", "Crimson", "Distant", "Fading", "Northern", "Restless", "Gentle", "Burning", "Winter", "Summer", "Lonely", "Wild"}
	nouns := []string{"Harbor", "Garden", "River", "Mirror", "Machine", "Thunder", "Letters", "Window", "Shadow", "Highway", "Lantern", "Ocean", "Carousel", "Orchard", "Echo", "Horizon", "Satellite", "Bridge", "Compass", "Avalanche"}
	extras := []string{"", "", "", " (Live)", " (Remastered)", " Part II", " in the Rain", " for the Night", " and the Sea"}
	genres := []string{"Rock", "Pop", "Jazz", "Metal", "Electronic", "Folk", "Hip Hop", "Classical", "R&B", "Country", "Blues", "Soul"}
	accented := []string{"Björk Ásgeir", "Sigur Rós", "Motörhead", "Café Tacvba", "Mylène Farmer", "Zoë Kravitz", "Ænima Quartet", "Noël Coward"}

	insertSearchLibrary(tb, database, n, func(i int) fixtureTrack {
		artist := firsts[i%len(firsts)] + " " + lasts[(i/len(firsts))%len(lasts)]
		switch {
		case i%400 == 7:
			artist = "Beyoncé"
		case i%250 == 3:
			artist = accented[(i/250)%len(accented)]
		}
		title := adjectives[(i*7)%len(adjectives)] + " " + nouns[(i*11+i/5)%len(nouns)] + extras[i%len(extras)]
		album := adjectives[(i/3)%len(adjectives)] + " " + nouns[(i/7)%len(nouns)] + "s"
		return fixtureTrack{title, artist, album, genres[(i/13)%len(genres)], 1960 + (i/17)%66}
	})
	return database
}

func insertSearchLibrary(tb testing.TB, database *DB, n int, build func(i int) fixtureTrack) {
	tb.Helper()
	err := database.inTx(func(tx *sql.Tx) error {
		stmt, err := tx.Prepare(`INSERT INTO tracks (title, artist, album, genre, year, path, duration) VALUES (?, ?, ?, ?, ?, ?, 200)`)
		if err != nil {
			return err
		}
		defer stmt.Close()
		for i := range n {
			f := build(i)
			if _, err := stmt.Exec(f.title, f.artist, f.album, f.genre, f.year, fmt.Sprintf("/music/%06d.mp3", i)); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		tb.Fatalf("seeding %d tracks: %v", n, err)
	}
}

// Tags are not always valid UTF-8. Such a track is still indexed, still
// found by the part of its tag that is, and does not break a write.
func TestInvalidUTF8TagsAreIndexed(t *testing.T) {
	database, _ := openTestDB(t)
	bad := fixtureTrack{title: "Caf\xe9 Noir", artist: "Bl\xfc Band", album: "Dark \xff Room"}
	id := addTrack(t, database, bad)
	for _, q := range []string{"noir", "band", "dark", "room"} {
		got := search(t, database, q)
		if len(got) != 1 || got[0].ID != id || got[0].Title != bad.title {
			t.Errorf("search %q = %+v, want the track with its tags unchanged", q, got)
		}
	}
	ids, err := database.UpsertTracks(t.Context(), []NewTrack{{Track: models.Track{
		Title: "Caf\xe9 Blanc", Artist: "Bl\xfc Band", Album: "Dark \xff Room", Path: "/music/bad.mp3",
	}}}, time.Now())
	if err != nil || len(ids) != 1 {
		t.Fatalf("UpsertTracks: %v", err)
	}
	if got := search(t, database, "blanc"); len(got) != 1 {
		t.Errorf("search blanc = %+v", got)
	}
	if err := database.MarkMissing(t.Context(), ids, time.Now()); err != nil {
		t.Fatal(err)
	}
	if got := search(t, database, "blanc"); len(got) != 0 {
		t.Errorf("a missing track with a bad tag is found: %+v", got)
	}
}

// Short filter and text words fold like long ones: "mø" finds the artist MØ,
// whose Ø the index and Fold both read as o.
func TestShortWordsIgnoreCaseAndAccents(t *testing.T) {
	database, _ := openTestDB(t)
	addTrack(t, database, fixtureTrack{"Lean On", "MØ", "Peace Is the Mission", "Pop", 2015})
	addTrack(t, database, fixtureTrack{"Kiss", "Prince", "Parade", "Funk", 1986})
	for _, q := range []Query{{Artist: "mø"}, {Artist: "MO"}, {Artist: "mo"}, {Text: "mø"}, {Text: "Mø", Genre: "po"}} {
		if got := titleList(runQuery(t, database, q).Items); !slices.Equal(got, []string{"Lean On"}) {
			t.Errorf("%+v = %v, want [Lean On]", q, got)
		}
	}
}

// A word longer than one index phrase must still match in full, not just its
// first maxPhraseRunes letters.
func TestLongWordsMatchInFull(t *testing.T) {
	database, _ := openTestDB(t)
	prefix := strings.Repeat("a", maxPhraseRunes)
	addTrack(t, database, fixtureTrack{"Long " + prefix + "xyz", "Artist " + prefix + "xyz", "Album", "Rock", 2000})
	for _, q := range []Query{{Text: prefix + "qqq"}, {Artist: prefix + "qqq"}} {
		if got := runQuery(t, database, q).Items; len(got) != 0 {
			t.Errorf("%+v found %v, want nothing: only the first %d letters agree", q, titleList(got), maxPhraseRunes)
		}
	}
	for _, q := range []Query{{Text: prefix + "xyz"}, {Artist: prefix + "xyz"}} {
		if got := runQuery(t, database, q).Items; len(got) != 1 {
			t.Errorf("%+v found %v, want the track", q, titleList(got))
		}
	}
}

// A decade from 1 to 9 is the first decade of the calendar, years 1 to 9, not
// every year; and an upper year bound never takes in a track without a year.
func TestEarlyDecadeAndYearMaxSkipUnknownYears(t *testing.T) {
	database, _ := openTestDB(t)
	addTrack(t, database, fixtureTrack{"No Year", "A", "B", "C", 0})
	addTrack(t, database, fixtureTrack{"Year Five", "A", "B", "C", 5})
	addTrack(t, database, fixtureTrack{"Modern", "A", "B", "C", 1999})
	for _, tc := range []struct {
		q    Query
		want []string
	}{
		{Query{Decade: 5}, []string{"Year Five"}},
		{Query{YearMax: 2000}, []string{"Year Five", "Modern"}},
		{Query{Text: "year", YearMax: 2000}, []string{"Year Five"}},
	} {
		if got := titleList(runQuery(t, database, tc.q).Items); !sameSet(got, tc.want) {
			t.Errorf("%+v = %v, want %v", tc.q, got, tc.want)
		}
	}
}
