package db

import (
	"errors"
	"slices"
	"testing"
)

// The assistant's library tools read through FindTracks. A search with words
// and the default order runs on the shared query layer, so the tools get the
// same accent and typo tolerance as the app's search box.

func TestFindTracksSearchIgnoresAccentsAndTypos(t *testing.T) {
	database, _ := fixtureDB(t)
	tests := []struct {
		name      string
		words     []string
		wantFirst string
		wantTotal int
	}{
		{"no accent", []string{"beyonce"}, "Crazy in Love", 4},
		{"upper case", []string{"BEYONCE"}, "Crazy in Love", 4},
		{"typo in an artist", []string{"radiohed"}, "Creep", 3},
		{"typo in a title", []string{"bohemian", "rapsody"}, "Bohemian Rhapsody", 1},
		{"accent in a title", []string{"joga"}, "Jóga", 1},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, total, err := database.FindTracks(TrackFilter{Words: tc.words, Limit: 25})
			if err != nil {
				t.Fatal(err)
			}
			if len(got) == 0 || got[0].Title != tc.wantFirst {
				t.Errorf("found %q, want %q first", titles(got), tc.wantFirst)
			}
			if total != tc.wantTotal || len(got) != tc.wantTotal {
				t.Errorf("got %d rows of %d, want %d", len(got), total, tc.wantTotal)
			}
			for _, tr := range got {
				if tr.AlbumID == 0 {
					t.Errorf("%s has no album id", tr.Title)
				}
			}
		})
	}
}

func TestFindTracksSearchLimitKeepsTheTotal(t *testing.T) {
	database, _ := fixtureDB(t)
	got, total, err := database.FindTracks(TrackFilter{Words: []string{"beyonce"}, Limit: 2})
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || total != 4 {
		t.Errorf("got %d rows of %d, want 2 of 4", len(got), total)
	}
}

func TestFindTracksSearchWithFiltersAndYears(t *testing.T) {
	database, _ := fixtureDB(t)
	tests := []struct {
		name string
		f    TrackFilter
		want []string
	}{
		{"artist filter ignores accents", TrackFilter{Words: []string{"love"}, Artist: "beyonce"}, []string{"Crazy in Love"}},
		{"year range", TrackFilter{Words: []string{"beyonce"}, YearMin: 2005, YearMax: 2010}, []string{"Halo", "Single Ladies (Put a Ring on It)"}},
		{"open ended range", TrackFilter{Words: []string{"beyonce"}, YearMin: 2010}, []string{"Formation"}},
		{"genre", TrackFilter{Words: []string{"queen"}, Genre: "rock", YearMax: 1974}, []string{"Killer Queen"}},
		{"nothing matches", TrackFilter{Words: []string{"beyonce"}, Genre: "grunge"}, nil},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, total, err := database.FindTracks(tc.f)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(titles(got), tc.want) || total != len(tc.want) {
				t.Errorf("titles = %q, total %d, want %q", titles(got), total, tc.want)
			}
		})
	}
}

// The other orders keep their own query: they sort by year, title or chance,
// which relevance does not.
func TestFindTracksSearchKeepsTheOtherOrders(t *testing.T) {
	database, _ := fixtureDB(t)
	got, total, err := database.FindTracks(TrackFilter{Words: []string{"queen"}, Sort: "year_asc"})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"Killer Queen", "Bohemian Rhapsody", "Don't Stop Me Now"}; !slices.Equal(titles(got), want) || total != 3 {
		t.Errorf("year_asc = %q of %d, want %q", titles(got), total, want)
	}
}

func TestFindTracksSearchHidesMissingTracks(t *testing.T) {
	database, ids := fixtureDB(t)
	if _, err := database.write.Exec("UPDATE tracks SET missing_since = 1 WHERE id = ?", ids["Halo|Beyoncé"]); err != nil {
		t.Fatal(err)
	}
	got, total, err := database.FindTracks(TrackFilter{Words: []string{"beyonce"}})
	if err != nil || total != 3 || slices.Contains(titles(got), "Halo") {
		t.Errorf("missing track still found: %q, total %d, %v", titles(got), total, err)
	}
}

// Text the index cannot search is a search that finds nothing, not a failure of
// the library.
func TestFindTracksSearchWithUnsearchableTextFindsNothing(t *testing.T) {
	database, _ := fixtureDB(t)
	got, total, err := database.FindTracks(TrackFilter{Words: []string{"be\x00yonce"}})
	if err != nil || len(got) != 0 || total != 0 {
		t.Errorf("FindTracks = %q, %d, %v; want nothing and no error", titles(got), total, err)
	}
}

func TestQueryYearRange(t *testing.T) {
	database, _ := fixtureDB(t)
	page := runQuery(t, database, Query{YearMin: 1990, YearMax: 1993})
	want := []string{"Creep", "Enter Sandman", "One", "Smells Like Teen Spirit", "Come as You Are"}
	if got := titleList(page.Items); !slices.Equal(got, want) {
		t.Errorf("1990 to 1993 = %q, want %q", got, want)
	}
	page = runQuery(t, database, Query{Text: "beyonce", YearMin: 2005, YearMax: 2010})
	if got := titleList(page.Items); !slices.Equal(got, []string{"Halo", "Single Ladies (Put a Ring on It)"}) {
		t.Errorf("beyonce 2005 to 2010 = %q", got)
	}
	if page = runQuery(t, database, Query{YearMin: 2000, YearMax: 1990}); len(page.Items) != 0 {
		t.Errorf("an upside down range found %q", titleList(page.Items))
	}
	for _, q := range []Query{{YearMin: -1, Limit: 5}, {YearMax: -1, Limit: 5}} {
		if _, err := database.QueryTracks(q); !errors.Is(err, ErrInvalidQuery) {
			t.Errorf("QueryTracks(%+v) = %v, want ErrInvalidQuery", q, err)
		}
	}
}
