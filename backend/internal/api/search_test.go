package api

import (
	"fmt"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// searchEnv returns an environment holding a few tracks that the search tests
// ask about.
func searchEnv(t *testing.T) *testEnv {
	t.Helper()
	e := newEnv(t)
	for _, tr := range []models.Track{
		{Title: "Halo", Artist: "Beyoncé", Album: "I Am... Sasha Fierce", Genre: "R&B", Year: 2008},
		{Title: "Crazy in Love", Artist: "Beyoncé", Album: "Dangerously in Love", Genre: "R&B", Year: 2003},
		{Title: "Formation", Artist: "Beyoncé", Album: "Lemonade", Genre: "R&B", Year: 2016},
		{Title: "Bohemian Rhapsody", Artist: "Queen", Album: "A Night at the Opera", Genre: "Rock", Year: 1975},
		{Title: "Killer Queen", Artist: "Queen", Album: "Sheer Heart Attack", Genre: "Rock", Year: 1974},
		{Title: "Creep", Artist: "Radiohead", Album: "Pablo Honey", Genre: "Alternative", Year: 1993},
		{Title: "Karma Police", Artist: "Radiohead", Album: "OK Computer", Genre: "Alternative", Year: 1997},
		{Title: "Jóga", Artist: "Björk", Album: "Homogenic", Genre: "Electronic", Year: 1997},
	} {
		e.addTrack(tr)
	}
	return e
}

func orderedTitles(items []map[string]any) []string {
	var out []string
	for _, it := range items {
		out = append(out, it["title"].(string))
	}
	return out
}

// Criterion: searching "beyonce" finds "Beyoncé", on both search routes.
func TestSearchFindsAccentedNamesWithoutAccents(t *testing.T) {
	e := searchEnv(t)
	want := []string{"Crazy in Love", "Formation", "Halo"}
	for _, q := range []string{"beyonce", "BEYONCE", "Beyoncé"} {
		if got := orderedTitles(e.getPage("/api/v1/tracks/search?q=" + url.QueryEscape(q)).Items); !slices.Equal(got, want) {
			t.Errorf("/api/v1/tracks/search?q=%s = %v, want %v", q, got, want)
		}
		if got := orderedTitles(decodeTracks(t, e.get("/tracks/search?q="+url.QueryEscape(q)))); !slices.Equal(got, want) {
			t.Errorf("/tracks/search?q=%s = %v, want %v", q, got, want)
		}
	}
	if got := orderedTitles(e.getPage("/api/v1/tracks/search?q=bjork").Items); !slices.Equal(got, []string{"Jóga"}) {
		t.Errorf("search bjork = %v", got)
	}
}

// Criterion: a one-character typo still returns the intended item at the top.
func TestSearchToleratesTyposOverHTTP(t *testing.T) {
	e := searchEnv(t)
	for q, want := range map[string]string{
		"beyonse":          "Beyoncé",
		"radiohed":         "Radiohead",
		"bohemian rapsody": "Bohemian Rhapsody",
		"karma polise":     "Karma Police",
	} {
		items := e.getPage("/api/v1/tracks/search?q=" + url.QueryEscape(q)).Items
		if len(items) == 0 || (items[0]["artist"] != want && items[0]["title"] != want) {
			t.Errorf("search %q = %v, want %q first", q, orderedTitles(items), want)
		}
		legacy := decodeTracks(t, e.get("/tracks/search?q="+url.QueryEscape(q)))
		if len(legacy) == 0 || (legacy[0]["artist"] != want && legacy[0]["title"] != want) {
			t.Errorf("legacy search %q = %v, want %q first", q, orderedTitles(legacy), want)
		}
	}
}

// Criterion: an empty library or a query with no match is an empty list.
func TestSearchWithNothingToFindIsAnEmptyList(t *testing.T) {
	const empty = `{"items":[],"next":null}`
	for name, e := range map[string]*testEnv{"empty library": newEnv(t), "full library": searchEnv(t)} {
		for _, target := range []string{
			"/api/v1/tracks/search?q=zzzzqqqq",
			"/api/v1/tracks/search?q=" + url.QueryEscape(`"`),
			"/api/v1/tracks/search?q=" + url.QueryEscape("halo OR queen"),
			"/api/v1/tracks/search?genre=polka",
			"/api/v1/tracks/search?q=halo&year=1900",
			"/api/v1/tracks?artist=nobody",
			"/api/v1/tracks?decade=1920",
		} {
			rec := e.get(target)
			if rec.Code != http.StatusOK {
				t.Errorf("%s: GET %s = %d, body %s", name, target, rec.Code, rec.Body.String())
				continue
			}
			if name == "empty library" || strings.Contains(target, "zzzz") {
				if got := strings.TrimSpace(rec.Body.String()); got != empty {
					t.Errorf("%s: GET %s = %s, want %s", name, target, got, empty)
				}
			}
		}
		if got := strings.TrimSpace(e.get("/tracks/search?q=zzzzqqqq").Body.String()); got != "[]" {
			t.Errorf("%s: legacy search with no match = %s, want []", name, got)
		}
	}
	// No query and no filter is not a search.
	if got := strings.TrimSpace(searchEnv(t).get("/api/v1/tracks/search").Body.String()); got != empty {
		t.Errorf("a search with no criteria = %s, want %s", got, empty)
	}
}

// Criterion: results are capped and keyset paged.
func TestSearchPagesWithKeysets(t *testing.T) {
	e := newEnv(t)
	for i := range 55 {
		e.addTrack(models.Track{Title: fmt.Sprintf("Halo %02d", i), Artist: "A", Album: "B"})
	}
	e.addTrack(models.Track{Title: "Other", Artist: "Halo Band", Album: "B"})

	whole := e.getPage("/api/v1/tracks/search?q=halo&limit=500")
	if len(whole.Items) != 56 || whole.Next != nil {
		t.Fatalf("one big page: %d items, next %v; want 56 and none", len(whole.Items), whole.Next)
	}
	// Ordering by relevance: the artist that starts with the query comes
	// after the 55 titles that do, because those match the title.
	items, sizes := e.walkPages("/api/v1/tracks/search?q=halo", 20)
	if !slices.Equal(ids(items), ids(whole.Items)) || !slices.Equal(sizes, []int{20, 20, 16}) {
		t.Fatalf("walking 20 at a time: sizes %v, same list as one page: %v", sizes, slices.Equal(ids(items), ids(whole.Items)))
	}
	// The default page is 100 and the cap is 500, as on every v1 list.
	for target, want := range map[string]int{
		"/api/v1/tracks/search?q=halo":                 30,
		"/api/v1/tracks/search?q=halo&limit=10":        10,
		"/api/v1/tracks/search?q=halo&limit=100000000": 56,
	} {
		if n := len(e.getPage(target).Items); n != want {
			t.Errorf("GET %s returned %d items, want %d", target, n, want)
		}
	}
	// The legacy search keeps its shape and its default of 30.
	if n := len(decodeTracks(t, e.get("/tracks/search?q=halo"))); n != 30 {
		t.Errorf("legacy search returned %d, want 30", n)
	}
	if e.getPage("/api/v1/tracks/search?q=halo&limit=10").Next == nil {
		t.Error("a page with more behind it has no next cursor")
	}
}

func TestListAndSearchTakeTheSameFilters(t *testing.T) {
	e := searchEnv(t)
	for target, want := range map[string][]string{
		"/api/v1/tracks?artist=beyonce":                          {"Halo", "Crazy in Love", "Formation"}, // id order
		"/api/v1/tracks?genre=rock":                              {"Bohemian Rhapsody", "Killer Queen"},
		"/api/v1/tracks?album=ok+computer":                       {"Karma Police"},
		"/api/v1/tracks?year=1997":                               {"Karma Police", "Jóga"},
		"/api/v1/tracks?decade=1990":                             {"Creep", "Karma Police", "Jóga"},
		"/api/v1/tracks?decade=1990s":                            {"Creep", "Karma Police", "Jóga"},
		"/api/v1/tracks?decade=1997":                             {"Creep", "Karma Police", "Jóga"},
		"/api/v1/tracks?genre=alternative&decade=1990&year=1993": {"Creep"},
		"/api/v1/tracks/search?genre=rock&decade=1970":           {"Bohemian Rhapsody", "Killer Queen"},
		"/api/v1/tracks/search?q=queen&year=1974":                {"Killer Queen"},
		"/api/v1/tracks/search?q=love&artist=beyonce":            {"Crazy in Love"},
		"/api/v1/tracks?q=creap":                                 {"Creep"},
		"/api/v1/tracks?q=beyonse&genre=r%26b&decade=2000":       {"Crazy in Love", "Halo"},
	} {
		got := orderedTitles(e.getPage(target).Items)
		if !sameTitles(got, want) {
			t.Errorf("GET %s = %v, want %v", target, got, want)
		}
	}
	// A list with filters is in id order and pages like the plain list.
	items, sizes := e.walkPages("/api/v1/tracks?artist=beyonce", 2)
	if got := orderedTitles(items); !slices.Equal(got, []string{"Halo", "Crazy in Love", "Formation"}) || !slices.Equal(sizes, []int{2, 1}) {
		t.Errorf("walking the Beyoncé tracks 2 at a time: %v in pages %v", got, sizes)
	}
	// The plain list is untouched.
	if n := len(e.getPage("/api/v1/tracks").Items); n != 8 {
		t.Errorf("/api/v1/tracks returned %d tracks, want 8", n)
	}
}

func sameTitles(a, b []string) bool {
	a, b = slices.Clone(a), slices.Clone(b)
	slices.Sort(a)
	slices.Sort(b)
	return slices.Equal(a, b)
}

func TestSearchRejectsBadParameters(t *testing.T) {
	e := searchEnv(t)
	cursor := *e.getPage("/api/v1/tracks/search?q=beyonce&limit=1").Next
	listCursor := *e.getPage("/api/v1/tracks?limit=1").Next
	for _, target := range []string{
		"/api/v1/tracks/search?q=a&year=abc",
		"/api/v1/tracks/search?q=a&year=-5",
		"/api/v1/tracks/search?q=a&year=0",
		"/api/v1/tracks/search?q=a&year=10000",
		"/api/v1/tracks/search?q=a&year=1.5",
		"/api/v1/tracks/search?q=a&decade=abc",
		"/api/v1/tracks/search?q=a&decade=-10",
		"/api/v1/tracks?decade=nineties",
		"/api/v1/tracks/search?q=a&limit=0",
		"/api/v1/tracks/search?q=a&limit=abc",
		"/api/v1/tracks/search?q=a&after=!!!",
		"/api/v1/tracks/search?q=beyonce&after=" + url.QueryEscape(listCursor),
		"/api/v1/tracks?after=" + url.QueryEscape(cursor),
		"/api/v1/tracks/search?q=%FF%FE",
		"/api/v1/tracks/search?q=a%00b",
		"/api/v1/tracks?artist=%FF",
		"/api/v1/tracks?genre=a%00",
		"/tracks/search?q=%FF%FE",
	} {
		t.Run(target, func(t *testing.T) {
			assertError(t, e.get(target), http.StatusBadRequest, "bad_request")
		})
	}
	// An empty value is the same as leaving the filter out.
	if n := len(e.getPage("/api/v1/tracks?artist=&album=&genre=&q=&year=&decade=").Items); n != 8 {
		t.Errorf("empty filters returned %d tracks, want all 8", n)
	}
}

func TestSearchRoutesNeedASession(t *testing.T) {
	e := searchEnv(t)
	for _, target := range []string{"/api/v1/tracks/search?q=halo", "/api/v1/tracks?artist=queen", "/tracks/search?q=halo"} {
		assertError(t, e.get(target, anonymous...), http.StatusUnauthorized, "unauthorized")
	}
}
