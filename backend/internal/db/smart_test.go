package db

import (
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// smartNow is the clock every smart playlist test evaluates against.
var smartNow = time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)

func daysAgo(n int) time.Time { return smartNow.AddDate(0, 0, -n) }

func ptr(n int) *int { return &n }

// smartLib is a small library with two listeners. Track ids are in the order
// they are added: creep is 1 and untagged is 7.
type smartLib struct {
	database *DB
	ann, bob models.User
	ids      map[string]int64
}

func addSmartTrack(t *testing.T, database *DB, path, title, artist, album, genre string, year int, added time.Time) int64 {
	t.Helper()
	id, _, err := database.InsertTrack(NewTrack{
		Track:   models.Track{Title: title, Artist: artist, Album: album, Path: path, Year: year, Genre: genre, Duration: 200},
		AddedAt: added,
	})
	if err != nil {
		t.Fatalf("InsertTrack(%q): %v", path, err)
	}
	return id
}

func recordPlay(t *testing.T, database *DB, user models.User, track int64, when time.Time) {
	t.Helper()
	if _, err := database.RecordPlay(NewPlay{UserID: user.ID, TrackID: track, StartedAt: when, PlayedMs: 60000}); err != nil {
		t.Fatalf("RecordPlay(track %d): %v", track, err)
	}
}

// likeTracks puts tracks into the user's playlist called name, creating it.
func likeTracks(t *testing.T, database *DB, user models.User, name string, tracks ...int64) {
	t.Helper()
	pl, err := database.CreatePlaylist(user.ID, name)
	if err != nil {
		t.Fatalf("CreatePlaylist(%q): %v", name, err)
	}
	for _, id := range tracks {
		if err := database.AddTrackToPlaylist(pl, id); err != nil {
			t.Fatal(err)
		}
	}
}

func newSmartLib(t *testing.T) *smartLib {
	t.Helper()
	database, _ := openTestDB(t)
	l := &smartLib{database: database, ids: map[string]int64{}}
	l.ann = mustUser(t, database, "ann", models.RoleUser)
	l.bob = mustUser(t, database, "bob", models.RoleUser)
	add := func(key, title, artist, album, genre string, year, days int) {
		l.ids[key] = addSmartTrack(t, database, "/m/"+key+".mp3", title, artist, album, genre, year, daysAgo(days))
	}
	add("creep", "Creep", "Radiohead", "Pablo Honey", "Alternative Rock", 1993, 40)
	add("karma", "Karma Police", "Radiohead", "OK Computer", "Alternative Rock", 1997, 10)
	add("paranoid", "Paranoid Android", "Radiohead", "OK Computer", "Alternative Rock", 1997, 10)
	add("smells", "Smells Like Teen Spirit", "Nirvana", "Nevermind", "Grunge", 1991, 100)
	add("lights", "Blinding Lights", "The Weeknd", "After Hours", "Synth-pop", 2020, 2)
	add("halo", "Halo", "Beyoncé", "I Am... Sasha Fierce", "Pop", 2008, 3)
	add("untagged", "Untagged", "Nobody", "Singles", "", 0, 1)
	add("gone", "Gone", "Radiohead", "Pablo Honey", "Alternative Rock", 1993, 5)
	if err := database.MarkMissing(t.Context(), []int64{l.ids["gone"]}, smartNow); err != nil {
		t.Fatal(err)
	}

	// ann
	for _, ago := range []time.Duration{48 * time.Hour, 50 * 24 * time.Hour, 51 * 24 * time.Hour} {
		recordPlay(t, database, l.ann, l.ids["creep"], smartNow.Add(-ago))
	}
	recordPlay(t, database, l.ann, l.ids["karma"], daysAgo(5))
	recordPlay(t, database, l.ann, l.ids["smells"], daysAgo(100))
	recordPlay(t, database, l.ann, l.ids["smells"], daysAgo(101))
	recordPlay(t, database, l.ann, l.ids["halo"], smartNow.Add(-time.Hour))
	// A track that has gone missing keeps its plays but must not show.
	recordPlayBeforeMissing(t, database, l)
	// bob
	for range 5 {
		recordPlay(t, database, l.bob, l.ids["lights"], smartNow.Add(-24*time.Hour))
	}
	recordPlay(t, database, l.bob, l.ids["creep"], smartNow.Add(-24*time.Hour))

	likeTracks(t, database, l.ann, "Liked Songs", l.ids["halo"], l.ids["karma"])
	likeTracks(t, database, l.ann, "Road trip", l.ids["creep"], l.ids["lights"])
	likeTracks(t, database, l.bob, "liked songs", l.ids["creep"])
	return l
}

// recordPlayBeforeMissing writes a play of the missing track straight into the
// table, since RecordPlay refuses a track that is missing now.
func recordPlayBeforeMissing(t *testing.T, database *DB, l *smartLib) {
	t.Helper()
	if _, err := database.write.Exec(
		"INSERT INTO play_events (user_id, track_id, started_at, played_ms) VALUES (?, ?, ?, 1000)",
		l.ann.ID, l.ids["gone"], daysAgo(1).Unix()); err != nil {
		t.Fatal(err)
	}
}

func (l *smartLib) names(ids []int64) []string {
	rev := map[int64]string{}
	for k, v := range l.ids {
		rev[v] = k
	}
	out := make([]string, len(ids))
	for i, id := range ids {
		out[i] = rev[id]
	}
	return out
}

func (l *smartLib) want(keys ...string) []int64 {
	out := make([]int64, len(keys))
	for i, k := range keys {
		out[i] = l.ids[k]
	}
	return out
}

func pageIDs(p models.Page[models.Track]) []int64 {
	out := make([]int64, 0, len(p.Items))
	for _, tr := range p.Items {
		out = append(out, tr.ID)
	}
	return out
}

// allSmart reads every page of a smart playlist, and fails if a track repeats.
func allSmart(t *testing.T, database *DB, q SmartQuery) []int64 {
	t.Helper()
	var out []int64
	seen := map[int64]bool{}
	for pages := 0; ; pages++ {
		if pages > 1000 {
			t.Fatal("paging does not end")
		}
		page, err := database.SmartTracks(q)
		if err != nil {
			t.Fatalf("SmartTracks: %v", err)
		}
		for _, id := range pageIDs(page) {
			if seen[id] {
				t.Fatalf("track %d is listed twice", id)
			}
			seen[id] = true
			out = append(out, id)
		}
		if page.Next == nil {
			return out
		}
		q.After = *page.Next
	}
}

func smartQ(user models.User, rules models.SmartRules) SmartQuery {
	return SmartQuery{Rules: rules, UserID: user.ID, Now: smartNow, Limit: 100, Seed: 7}
}

// Criterion: each rule keeps exactly the tracks it names, alone and combined,
// and a track whose file is missing is never in the result.
func TestSmartRuleEvaluationTable(t *testing.T) {
	l := newSmartLib(t)
	tests := []struct {
		name  string
		rules models.SmartRules
		want  []string
	}{
		{"no rules is every present track", models.SmartRules{}, []string{"creep", "karma", "paranoid", "smells", "lights", "halo", "untagged"}},

		{"artist", models.SmartRules{Artist: "radiohead"}, []string{"creep", "karma", "paranoid"}},
		{"artist ignores accents", models.SmartRules{Artist: "beyonce"}, []string{"halo"}},
		{"artist is a part of the name", models.SmartRules{Artist: "weeknd"}, []string{"lights"}},
		{"album", models.SmartRules{Album: "ok computer"}, []string{"karma", "paranoid"}},
		{"genre ignores case", models.SmartRules{Genre: "ROCK"}, []string{"creep", "karma", "paranoid"}},
		{"a wildcard is a literal", models.SmartRules{Artist: "%"}, nil},
		{"a word too short for the index still matches", models.SmartRules{Genre: "po"}, []string{"lights", "halo"}},
		{"a word the index serves", models.SmartRules{Genre: "pop"}, []string{"lights", "halo"}},

		{"year", models.SmartRules{Year: 1997}, []string{"karma", "paranoid"}},
		{"year range", models.SmartRules{YearMin: 1990, YearMax: 1995}, []string{"creep", "smells"}},
		{"year_min alone", models.SmartRules{YearMin: 2008}, []string{"lights", "halo"}},
		{"year_max alone leaves out an unknown year", models.SmartRules{YearMax: 1993}, []string{"creep", "smells"}},
		{"decade", models.SmartRules{Decade: 1990}, []string{"creep", "karma", "paranoid", "smells"}},
		{"decade 2000", models.SmartRules{Decade: 2000}, []string{"halo"}},
		{"decade 2020", models.SmartRules{Decade: 2020}, []string{"lights"}},
		{"a decade is rounded down to its first year", models.SmartRules{Decade: 1997}, []string{"creep", "karma", "paranoid", "smells"}},
		{"a decade with nothing in it", models.SmartRules{Decade: 1960}, nil},

		{"played in the last 7 days", models.SmartRules{PlayedWithinDays: 7}, []string{"creep", "karma", "halo"}},
		{"played in the last day", models.SmartRules{PlayedWithinDays: 1}, []string{"halo"}},
		{"played in the last 60 days", models.SmartRules{PlayedWithinDays: 60}, []string{"creep", "karma", "halo"}},
		{"played at least twice", models.SmartRules{MinPlays: 2}, []string{"creep", "smells"}},
		{"played at least once", models.SmartRules{MinPlays: 1}, []string{"creep", "karma", "smells", "halo"}},
		{"never played", models.SmartRules{MaxPlays: ptr(0)}, []string{"paranoid", "lights", "untagged"}},
		{"played at most once", models.SmartRules{MaxPlays: ptr(1)}, []string{"karma", "paranoid", "lights", "halo", "untagged"}},
		{"played two or three times", models.SmartRules{MinPlays: 2, MaxPlays: ptr(3)}, []string{"creep", "smells"}},
		{"played exactly twice", models.SmartRules{MinPlays: 2, MaxPlays: ptr(2)}, []string{"smells"}},
		{"liked", models.SmartRules{Liked: true}, []string{"karma", "halo"}},
		{"added in the last 7 days", models.SmartRules{AddedWithinDays: 7}, []string{"lights", "halo", "untagged"}},
		{"added in the last 30 days", models.SmartRules{AddedWithinDays: 30}, []string{"karma", "paranoid", "lights", "halo", "untagged"}},

		{"artist and never played", models.SmartRules{Artist: "radiohead", MaxPlays: ptr(0)}, []string{"paranoid"}},
		{"decade and liked", models.SmartRules{Decade: 1990, Liked: true}, []string{"karma"}},
		{"artist and played this week", models.SmartRules{Artist: "radiohead", PlayedWithinDays: 7}, []string{"creep", "karma"}},
		{"genre, plays and added", models.SmartRules{Genre: "rock", MinPlays: 1, AddedWithinDays: 30}, []string{"karma"}},
		{"rules that cannot both hold", models.SmartRules{Artist: "beyonce", Decade: 1990}, nil},
		{"every kind of rule at once", models.SmartRules{
			Genre: "rock", YearMin: 1990, YearMax: 1999, MinPlays: 1, MaxPlays: ptr(5), PlayedWithinDays: 10,
		}, []string{"creep", "karma"}},
		{"liked and never played", models.SmartRules{Liked: true, MaxPlays: ptr(0)}, nil},
		{"two years that disagree", models.SmartRules{Year: 1997, Decade: 2000}, nil},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			q := smartQ(l.ann, tt.rules)
			got := allSmart(t, l.database, q)
			if want := l.want(tt.want...); !slices.Equal(got, want) {
				t.Errorf("tracks = %v, want %v", l.names(got), tt.want)
			}
			n, err := l.database.CountSmartTracks(q)
			if err != nil || n != len(tt.want) {
				t.Errorf("CountSmartTracks = %d, %v; want %d", n, err, len(tt.want))
			}
		})
	}
}

// Criterion: the order and the limit shape the list, and a limit never lets
// in a track the rules leave out.
func TestSmartLimitAndOrder(t *testing.T) {
	l := newSmartLib(t)
	tests := []struct {
		name  string
		user  models.User
		rules models.SmartRules
		want  []string
	}{
		{"library order is track id", l.ann, models.SmartRules{}, []string{"creep", "karma", "paranoid", "smells", "lights", "halo", "untagged"}},
		{"recently added, newest first and id breaks a tie", l.ann,
			models.SmartRules{Order: models.SmartOrderRecentlyAdded},
			[]string{"untagged", "lights", "halo", "paranoid", "karma", "creep", "smells"}},
		{"recently added with a limit", l.ann,
			models.SmartRules{Order: models.SmartOrderRecentlyAdded, Limit: 3}, []string{"untagged", "lights", "halo"}},
		{"most played puts the latest play first among equals, then the unplayed by id", l.ann,
			models.SmartRules{Order: models.SmartOrderMostPlayed},
			[]string{"creep", "smells", "halo", "karma", "paranoid", "lights", "untagged"}},
		{"most played with a limit", l.ann,
			models.SmartRules{Order: models.SmartOrderMostPlayed, Limit: 2}, []string{"creep", "smells"}},
		{"most played of what was played", l.ann,
			models.SmartRules{Order: models.SmartOrderMostPlayed, MinPlays: 1}, []string{"creep", "smells", "halo", "karma"}},
		{"most played counts only the reader's plays", l.bob,
			models.SmartRules{Order: models.SmartOrderMostPlayed, MinPlays: 1}, []string{"lights", "creep"}},
		{"a limit keeps the first of the rules, not of the library", l.ann,
			models.SmartRules{Artist: "radiohead", Order: models.SmartOrderRecentlyAdded, Limit: 2}, []string{"paranoid", "karma"}},
		{"a limit larger than the match keeps them all", l.ann,
			models.SmartRules{Artist: "nirvana", Limit: 50}, []string{"smells"}},
		{"never played, newest first", l.ann,
			models.SmartRules{MaxPlays: ptr(0), Order: models.SmartOrderRecentlyAdded}, []string{"untagged", "lights", "paranoid"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			q := smartQ(tt.user, tt.rules)
			if got := allSmart(t, l.database, q); !slices.Equal(got, l.want(tt.want...)) {
				t.Errorf("tracks = %v, want %v", l.names(got), tt.want)
			}
			if n, err := l.database.CountSmartTracks(q); err != nil || n != len(tt.want) {
				t.Errorf("CountSmartTracks = %d, %v; want %d", n, err, len(tt.want))
			}
			// Page size 2 must give the same list as one big page.
			q.Limit = 2
			if got := allSmart(t, l.database, q); !slices.Equal(got, l.want(tt.want...)) {
				t.Errorf("paged by 2: tracks = %v, want %v", l.names(got), tt.want)
			}
		})
	}
}

// Criterion: a random order is a shuffle that holds while a client pages
// through it, never repeats a track, and respects the limit.
func TestSmartRandomOrder(t *testing.T) {
	l := newSmartLib(t)
	rules := models.SmartRules{Order: models.SmartOrderRandom, Limit: 5}
	q := smartQ(l.ann, rules)
	q.Limit = 2

	first := allSmart(t, l.database, q)
	if len(first) != 5 {
		t.Fatalf("a random playlist with limit 5 lists %d tracks: %v", len(first), l.names(first))
	}
	if again := allSmart(t, l.database, q); !slices.Equal(first, again) {
		t.Errorf("the same seed gave two orders: %v and %v", l.names(first), l.names(again))
	}
	// Every track is one the rules allow: nothing missing, nothing twice.
	present := map[int64]bool{}
	for _, k := range []string{"creep", "karma", "paranoid", "smells", "lights", "halo", "untagged"} {
		present[l.ids[k]] = true
	}
	for _, id := range first {
		if !present[id] {
			t.Errorf("track %d is not in the library", id)
		}
	}

	orders := map[string]bool{}
	for seed := uint64(1); seed <= 40; seed++ {
		q.Seed = seed
		orders[fmt.Sprint(allSmart(t, l.database, q))] = true
	}
	if len(orders) < 5 {
		t.Errorf("40 seeds gave only %d different shuffles", len(orders))
	}

	// With no seed given the server picks one and the cursor carries it, so a
	// walk through the pages is still one shuffle.
	q.Seed = 0
	q.Limit = 3
	q.Rules.Limit = 0
	walk := allSmart(t, l.database, q)
	if len(walk) != 7 {
		t.Errorf("walk of an unlimited random playlist lists %d tracks, want 7", len(walk))
	}
	// Two reads from the start are two shuffles; across many reads, not all equal.
	starts := map[int64]bool{}
	q.Limit = 1
	for range 60 {
		page, err := l.database.SmartTracks(q)
		if err != nil || len(page.Items) != 1 {
			t.Fatalf("SmartTracks = %+v, %v", page, err)
		}
		starts[page.Items[0].ID] = true
	}
	if len(starts) < 3 {
		t.Errorf("60 reads began with only %d different tracks; the order is not random", len(starts))
	}
}

// Criterion: the rules use the shared query layer, so a library that holds
// accents and odd tags is filtered the way the track list filters it.
func TestSmartRulesShareTheTrackQueryFilters(t *testing.T) {
	l := newSmartLib(t)
	for _, tt := range []struct {
		name  string
		rules models.SmartRules
		query Query
	}{
		{"artist", models.SmartRules{Artist: "radiohead"}, Query{Artist: "radiohead"}},
		{"accented artist", models.SmartRules{Artist: "beyonce"}, Query{Artist: "beyonce"}},
		{"album and genre", models.SmartRules{Album: "computer", Genre: "rock"}, Query{Album: "computer", Genre: "rock"}},
		{"decade", models.SmartRules{Decade: 1990}, Query{Decade: 1990}},
		{"year", models.SmartRules{Year: 1997}, Query{Year: 1997}},
		{"range", models.SmartRules{YearMin: 1991, YearMax: 2008}, Query{YearMin: 1991, YearMax: 2008}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			tt.query.Limit = 100
			page, err := l.database.QueryTracks(tt.query)
			if err != nil {
				t.Fatal(err)
			}
			got := allSmart(t, l.database, smartQ(l.ann, tt.rules))
			if want := pageIDs(page); !slices.Equal(got, want) {
				t.Errorf("smart playlist = %v, track query = %v", l.names(got), l.names(want))
			}
		})
	}
}

// Criterion: one user never sees or evaluates another user's plays or likes.
func TestSmartPlaylistsAreEvaluatedPerUser(t *testing.T) {
	l := newSmartLib(t)
	carol := mustUser(t, l.database, "carol", models.RoleUser)
	for _, tt := range []struct {
		name  string
		user  models.User
		rules models.SmartRules
		want  []string
	}{
		{"ann played", l.ann, models.SmartRules{MinPlays: 1}, []string{"creep", "karma", "smells", "halo"}},
		{"bob played", l.bob, models.SmartRules{MinPlays: 1}, []string{"creep", "lights"}},
		{"carol played nothing", carol, models.SmartRules{MinPlays: 1}, nil},
		{"carol has played none of them", carol, models.SmartRules{MaxPlays: ptr(0)},
			[]string{"creep", "karma", "paranoid", "smells", "lights", "halo", "untagged"}},
		{"bob played this week", l.bob, models.SmartRules{PlayedWithinDays: 7}, []string{"creep", "lights"}},
		{"ann liked", l.ann, models.SmartRules{Liked: true}, []string{"karma", "halo"}},
		{"bob liked, from a playlist spelled in lower case", l.bob, models.SmartRules{Liked: true}, []string{"creep"}},
		{"carol liked", carol, models.SmartRules{Liked: true}, nil},
		{"bob never played", l.bob, models.SmartRules{MaxPlays: ptr(0)}, []string{"karma", "paranoid", "smells", "halo", "untagged"}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			got := allSmart(t, l.database, smartQ(tt.user, tt.rules))
			if !slices.Equal(got, l.want(tt.want...)) {
				t.Errorf("tracks = %v, want %v", l.names(got), tt.want)
			}
		})
	}
}

// Only the playlist named Liked Songs counts as liked, and only the reader's.
func TestLikedMeansTheReadersLikedSongsPlaylist(t *testing.T) {
	l := newSmartLib(t)
	// A shared playlist with that name does not count, and neither does a smart one.
	if _, err := l.database.write.Exec("INSERT INTO playlists (name, kind) VALUES ('Liked Songs', 'system')"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.database.CreateSmartPlaylist(l.ann.ID, "Liked", models.SmartRules{Decade: 1990}); err != nil {
		t.Fatal(err)
	}
	got := allSmart(t, l.database, smartQ(l.ann, models.SmartRules{Liked: true}))
	if want := l.want("karma", "halo"); !slices.Equal(got, want) {
		t.Errorf("liked = %v, want %v", l.names(got), l.names(want))
	}
}

// Criterion: a track whose file is missing is never listed or counted, and
// comes back with the file.
func TestSmartPlaylistsHideMissingTracks(t *testing.T) {
	l := newSmartLib(t)
	rules := models.SmartRules{Artist: "radiohead", Order: models.SmartOrderMostPlayed}
	q := smartQ(l.ann, rules)
	if got := allSmart(t, l.database, q); !slices.Equal(got, l.want("creep", "karma", "paranoid")) {
		t.Fatalf("before: %v", l.names(got))
	}
	if err := l.database.MarkMissing(t.Context(), []int64{l.ids["creep"]}, smartNow); err != nil {
		t.Fatal(err)
	}
	if got := allSmart(t, l.database, q); !slices.Equal(got, l.want("karma", "paranoid")) {
		t.Errorf("after creep went missing: %v", l.names(got))
	}
	if n, _ := l.database.CountSmartTracks(q); n != 2 {
		t.Errorf("count = %d, want 2", n)
	}
	// The missing track is out of every order and every play rule too.
	for _, r := range []models.SmartRules{
		{MinPlays: 1}, {PlayedWithinDays: 90}, {Liked: true, MaxPlays: ptr(9)},
		{Order: models.SmartOrderRandom}, {Order: models.SmartOrderRecentlyAdded}, {Decade: 1990},
	} {
		for _, id := range allSmart(t, l.database, smartQ(l.ann, r)) {
			if id == l.ids["creep"] || id == l.ids["gone"] {
				t.Errorf("rules %+v list the missing track %d", r, id)
			}
		}
	}
	if err := l.database.RestoreTracks(t.Context(), []int64{l.ids["creep"]}); err != nil {
		t.Fatal(err)
	}
	if got := allSmart(t, l.database, q); !slices.Equal(got, l.want("creep", "karma", "paranoid")) {
		t.Errorf("after creep returned: %v", l.names(got))
	}
}

// Criterion: an empty library gives empty lists, not errors.
func TestSmartPlaylistsOfAnEmptyLibrary(t *testing.T) {
	database, _ := openTestDB(t)
	user := mustUser(t, database, "ann", models.RoleUser)
	for _, rules := range []models.SmartRules{
		{}, {Artist: "x"}, {Decade: 1990}, {MinPlays: 1}, {MaxPlays: ptr(0)}, {Liked: true},
		{PlayedWithinDays: 7}, {AddedWithinDays: 7}, {Order: models.SmartOrderRandom, Limit: 5},
		{Order: models.SmartOrderMostPlayed}, {Order: models.SmartOrderRecentlyAdded, Limit: 100},
	} {
		q := smartQ(user, rules)
		page, err := database.SmartTracks(q)
		if err != nil || page.Items == nil || len(page.Items) != 0 || page.Next != nil {
			t.Errorf("rules %+v: page = %+v, %v; want an empty page", rules, page, err)
		}
		if n, err := database.CountSmartTracks(q); err != nil || n != 0 {
			t.Errorf("rules %+v: count = %d, %v", rules, n, err)
		}
	}
	if d, err := database.DecadeCounts(); err != nil || len(d) != 0 {
		t.Errorf("DecadeCounts = %v, %v", d, err)
	}
}

// Criterion: pages follow the list envelope: a cursor from one page opens the
// next, the last page has no cursor, and a cursor from elsewhere is refused.
func TestSmartPagingAndCursors(t *testing.T) {
	database, _ := openTestDB(t)
	user := mustUser(t, database, "ann", models.RoleUser)
	var want []int64
	for i := range 25 {
		want = append(want, addSmartTrack(t, database, fmt.Sprintf("/m/%02d.mp3", i), fmt.Sprintf("T%02d", i), "A", "B", "", 2001, daysAgo(i)))
	}
	q := smartQ(user, models.SmartRules{})
	q.Limit = 10
	var sizes []int
	var all []int64
	for {
		page, err := database.SmartTracks(q)
		if err != nil {
			t.Fatal(err)
		}
		sizes = append(sizes, len(page.Items))
		all = append(all, pageIDs(page)...)
		if page.Next == nil {
			break
		}
		q.After = *page.Next
	}
	if !slices.Equal(sizes, []int{10, 10, 5}) || !slices.Equal(all, want) {
		t.Errorf("page sizes %v, tracks %v", sizes, all)
	}

	// A limit in the rules cuts the list; the pages end exactly there.
	q = smartQ(user, models.SmartRules{Limit: 12})
	q.Limit = 10
	sizes, all = nil, nil
	for {
		page, err := database.SmartTracks(q)
		if err != nil {
			t.Fatal(err)
		}
		sizes = append(sizes, len(page.Items))
		all = append(all, pageIDs(page)...)
		if page.Next == nil {
			break
		}
		q.After = *page.Next
	}
	if !slices.Equal(sizes, []int{10, 2}) || !slices.Equal(all, want[:12]) {
		t.Errorf("limited: page sizes %v, tracks %v", sizes, all)
	}

	// A page exactly as big as the list has no next page.
	q = smartQ(user, models.SmartRules{Limit: 10})
	q.Limit = 10
	if page, _ := database.SmartTracks(q); len(page.Items) != 10 || page.Next != nil {
		t.Errorf("a page that holds the whole list: %d items, next %v", len(page.Items), page.Next)
	}

	for name, after := range map[string]string{
		"not a cursor":     "!!!",
		"empty json":       "e30",
		"a track cursor":   encodeCursor(cursorTracks, nil, 3),
		"a negative place": encodeCursor(cursorSmart, nil, -1, 0),
		"too many numbers": encodeCursor(cursorSmart, nil, 1, 2, 3),
	} {
		q := smartQ(user, models.SmartRules{})
		q.After = after
		if _, err := database.SmartTracks(q); !errors.Is(err, ErrInvalidCursor) {
			t.Errorf("%s: error = %v, want ErrInvalidCursor", name, err)
		}
	}
	q = smartQ(user, models.SmartRules{})
	q.Limit = 0
	if _, err := database.SmartTracks(q); err == nil {
		t.Error("a page limit of 0 was accepted")
	}
	// A cursor made by a smart playlist does not open an ordinary list.
	page, _ := database.SmartTracks(SmartQuery{UserID: user.ID, Now: smartNow, Limit: 5})
	if page.Next == nil {
		t.Fatal("no next cursor")
	}
	if _, err := database.ListTracks(*page.Next, 5); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("a smart cursor opened the track list: %v", err)
	}
}

// Criterion: folders confine a playlist to the tracks under them; none given
// means no confinement, and an empty list of folders means nothing.
func TestSmartFolders(t *testing.T) {
	database, _ := openTestDB(t)
	user := mustUser(t, database, "ann", models.RoleUser)
	add := func(path string) int64 {
		return addSmartTrack(t, database, path, path, "Author", "Book", "Audiobook", 2020, daysAgo(1))
	}
	ch2 := add("/m/Books/Piranesi/02 Two.mp3")
	ch1 := add("/m/Books/Piranesi/01 One.mp3")
	extra := add("/m/Books/PiranesiExtra/x.mp3")
	hail := add("/m/Books/Hail Mary/01.mp3")
	song := add("/m/Music/song.mp3")

	run := func(folders []string) []int64 {
		q := smartQ(user, models.SmartRules{Order: models.SmartOrderPath})
		q.Folders = folders
		return allSmart(t, database, q)
	}
	for name, tt := range map[string]struct {
		folders []string
		want    []int64
	}{
		"one folder, in path order": {[]string{"/m/Books/Piranesi"}, []int64{ch1, ch2}},
		"a trailing separator":      {[]string{"/m/Books/Piranesi/"}, []int64{ch1, ch2}},
		"two folders":               {[]string{"/m/Books/Piranesi", "/m/Books/Hail Mary"}, []int64{hail, ch1, ch2}},
		"a folder that is a prefix": {[]string{"/m/Books/PiranesiExtra"}, []int64{extra}},
		"the parent":                {[]string{"/m/Books"}, []int64{hail, ch1, ch2, extra}},
		"no folders at all":         {[]string{}, nil},
		"a folder with nothing":     {[]string{"/m/Nothing"}, nil},
		"no confinement":            {nil, []int64{hail, ch1, ch2, extra, song}},
	} {
		if got := run(tt.folders); !slices.Equal(got, tt.want) {
			t.Errorf("%s: got %v, want %v", name, got, tt.want)
		}
	}
	// Folders combine with the other rules.
	q := smartQ(user, models.SmartRules{Artist: "nobody", Order: models.SmartOrderPath})
	q.Folders = []string{"/m/Books"}
	if got := allSmart(t, database, q); len(got) != 0 {
		t.Errorf("folders and artist: %v", got)
	}
	// A LIKE wildcard in a folder name is a plain character.
	q = smartQ(user, models.SmartRules{})
	q.Folders = []string{"/m/%"}
	if got := allSmart(t, database, q); len(got) != 0 {
		t.Errorf("a wildcard folder matched %v", got)
	}
}

// Criterion: decades are found in the library, each with its track count,
// ignoring tracks with no year, a year that is not a year and missing files.
func TestDecadeCounts(t *testing.T) {
	l := newSmartLib(t)
	addSmartTrack(t, l.database, "/m/odd.mp3", "Odd", "X", "Y", "", 12, daysAgo(1))
	got, err := l.database.DecadeCounts()
	if err != nil {
		t.Fatal(err)
	}
	want := []DecadeCount{{1990, 4}, {2000, 1}, {2020, 1}}
	if !slices.Equal(got, want) {
		t.Errorf("DecadeCounts = %v, want %v", got, want)
	}
	// The count is what the rule gives.
	for _, d := range got {
		n, err := l.database.CountSmartTracks(smartQ(l.ann, models.SmartRules{Decade: d.Decade}))
		if err != nil || n != d.Count {
			t.Errorf("decade %d: count %d, rule gives %d, %v", d.Decade, d.Count, n, err)
		}
	}
}

// Criterion: a user's smart playlists are stored with their rules, owned,
// named like other playlists, renamed, edited and deleted by their owner only.
func TestStoredSmartPlaylists(t *testing.T) {
	l := newSmartLib(t)
	db := l.database
	rules := models.SmartRules{Decade: 1990, MaxPlays: ptr(0), Order: models.SmartOrderRecentlyAdded, Limit: 20}
	id, err := db.CreateSmartPlaylist(l.ann.ID, "Unheard 90s", rules)
	if err != nil || id <= 0 {
		t.Fatalf("CreateSmartPlaylist = %d, %v", id, err)
	}
	got, err := db.GetSmartPlaylist(id, l.ann.ID)
	if err != nil || got.ID != id || got.Name != "Unheard 90s" || got.Rules.Decade != 1990 ||
		got.Rules.MaxPlays == nil || *got.Rules.MaxPlays != 0 || got.Rules.Order != models.SmartOrderRecentlyAdded || got.Rules.Limit != 20 {
		t.Fatalf("GetSmartPlaylist = %+v, %v", got, err)
	}
	if r, err := db.PlaylistRules(id); err != nil || r == nil || r.Decade != 1990 {
		t.Errorf("PlaylistRules = %+v, %v", r, err)
	}

	// The name is unique among the owner's playlists, smart or not.
	if _, err := db.CreateSmartPlaylist(l.ann.ID, "Unheard 90s", rules); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("a second smart playlist with that name: %v", err)
	}
	if _, err := db.CreateSmartPlaylist(l.ann.ID, "Road trip", rules); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("a smart playlist named like an ordinary one: %v", err)
	}
	if _, err := db.CreatePlaylist(l.ann.ID, "Unheard 90s"); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("an ordinary playlist named like a smart one: %v", err)
	}
	// Another user may use the name.
	bobID, err := db.CreateSmartPlaylist(l.bob.ID, "Unheard 90s", models.SmartRules{Artist: "nirvana"})
	if err != nil {
		t.Fatalf("bob's playlist with the same name: %v", err)
	}

	// Lists show only the owner's.
	if mine, err := db.ListSmartPlaylists(l.ann.ID); err != nil || len(mine) != 1 || mine[0].ID != id {
		t.Errorf("ann's smart playlists = %+v, %v", mine, err)
	}
	if theirs, err := db.ListSmartPlaylists(l.bob.ID); err != nil || len(theirs) != 1 || theirs[0].ID != bobID {
		t.Errorf("bob's smart playlists = %+v, %v", theirs, err)
	}
	// Nobody else can read or change it.
	if _, err := db.GetSmartPlaylist(id, l.bob.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("bob read ann's playlist: %v", err)
	}
	newName := "Other"
	if err := db.UpdateSmartPlaylist(id, l.bob.ID, &newName, nil); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("bob renamed ann's playlist: %v", err)
	}
	// An ordinary playlist is not a smart one.
	ordinary, _ := db.CreatePlaylist(l.ann.ID, "Plain")
	if _, err := db.GetSmartPlaylist(ordinary, l.ann.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("an ordinary playlist read as smart: %v", err)
	}
	if err := db.UpdateSmartPlaylist(ordinary, l.ann.ID, &newName, nil); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("an ordinary playlist updated as smart: %v", err)
	}
	if r, err := db.PlaylistRules(ordinary); err != nil || r != nil {
		t.Errorf("PlaylistRules of an ordinary playlist = %+v, %v; want nil", r, err)
	}

	// Rename and edit, together and apart.
	if err := db.UpdateSmartPlaylist(id, l.ann.ID, &newName, nil); err != nil {
		t.Fatal(err)
	}
	got, _ = db.GetSmartPlaylist(id, l.ann.ID)
	if got.Name != "Other" || got.Rules.Decade != 1990 {
		t.Errorf("after rename: %+v", got)
	}
	edited := models.SmartRules{Artist: "radiohead"}
	if err := db.UpdateSmartPlaylist(id, l.ann.ID, nil, &edited); err != nil {
		t.Fatal(err)
	}
	got, _ = db.GetSmartPlaylist(id, l.ann.ID)
	if got.Name != "Other" || got.Rules.Artist != "radiohead" || got.Rules.Decade != 0 || got.Rules.MaxPlays != nil {
		t.Errorf("after edit: %+v", got)
	}
	if err := db.UpdateSmartPlaylist(id, l.ann.ID, nil, nil); err != nil {
		t.Errorf("an update that changes nothing: %v", err)
	}
	clash := "Road trip"
	if err := db.UpdateSmartPlaylist(id, l.ann.ID, &clash, nil); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("rename onto an existing name: %v", err)
	}
	if got, _ = db.GetSmartPlaylist(id, l.ann.ID); got.Name != "Other" {
		t.Errorf("a failed rename changed the name to %q", got.Name)
	}

	// Smart playlists are not ordinary ones: the ordinary lists leave them out.
	plain, err := db.GetPlaylists(l.ann.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range plain {
		if p.ID == id {
			t.Errorf("GetPlaylists lists the smart playlist %+v", p)
		}
	}
	names, err := db.PlaylistNames(l.ann.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range names {
		if p.ID == id {
			t.Errorf("PlaylistNames lists the smart playlist %+v", p)
		}
	}

	// Deleting it removes the rules too, and nothing else.
	if err := db.DeletePlaylist(id); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, rawFromDB(t, db), "SELECT COUNT(*) FROM smart_playlists WHERE playlist_id = ?", id); n != 0 {
		t.Errorf("%d rule rows left after delete", n)
	}
	if _, err := db.GetSmartPlaylist(bobID, l.bob.ID); err != nil {
		t.Errorf("bob's playlist after ann's delete: %v", err)
	}
}

// rawFromDB is a read handle on the database a DB wraps, for counting rows.
func rawFromDB(t *testing.T, database *DB) *sql.DB {
	t.Helper()
	return database.read
}

// Deleting an account deletes the smart playlists it owns.
func TestDeletingAUserDeletesTheirSmartPlaylists(t *testing.T) {
	l := newSmartLib(t)
	if _, err := l.database.CreateSmartPlaylist(l.bob.ID, "Mine", models.SmartRules{}); err != nil {
		t.Fatal(err)
	}
	if err := l.database.DeleteUser(l.bob.ID); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, rawFromDB(t, l.database), "SELECT COUNT(*) FROM smart_playlists"); n != 0 {
		t.Errorf("%d smart playlists left after their owner was deleted", n)
	}
}

// A user with no rule rows of their own: PlaylistRules is nil for a
// playlist that does not exist, so the caller decides what that means.
func TestPlaylistRulesOfNothing(t *testing.T) {
	database, _ := openTestDB(t)
	if r, err := database.PlaylistRules(999); err != nil || r != nil {
		t.Errorf("PlaylistRules(999) = %+v, %v", r, err)
	}
}

// Criterion: the audiobook folders are an admin setting, empty until set,
// kept in the order given, and replaced whole.
func TestAudiobookFoldersSetting(t *testing.T) {
	database, _ := openTestDB(t)
	got, err := database.AudiobookFolders()
	if err != nil || got == nil || len(got) != 0 {
		t.Fatalf("AudiobookFolders on a new database = %#v, %v; want an empty list", got, err)
	}
	if err := database.SetAudiobookFolders([]string{"Piranesi", "Books/Hail Mary"}); err != nil {
		t.Fatal(err)
	}
	if got, _ := database.AudiobookFolders(); !slices.Equal(got, []string{"Piranesi", "Books/Hail Mary"}) {
		t.Errorf("AudiobookFolders = %v", got)
	}
	if err := database.SetAudiobookFolders([]string{"Other"}); err != nil {
		t.Fatal(err)
	}
	if got, _ := database.AudiobookFolders(); !slices.Equal(got, []string{"Other"}) {
		t.Errorf("after replacing: %v", got)
	}
	if err := database.SetAudiobookFolders(nil); err != nil {
		t.Fatal(err)
	}
	if got, err := database.AudiobookFolders(); err != nil || got == nil || len(got) != 0 {
		t.Errorf("after clearing = %#v, %v; want an empty list", got, err)
	}
}

// A track joins the library at a time of its own: a scan stamps it with the
// scan's time, and a later scan that reads the file again keeps that time.
func TestAddedAtIsSetOnInsertAndKeptOnUpdate(t *testing.T) {
	database, _ := openTestDB(t)
	first := smartNow.Add(-72 * time.Hour)
	nt := track("/m/a.mp3")
	ids, err := database.UpsertTracks(t.Context(), []NewTrack{nt}, first)
	if err != nil {
		t.Fatal(err)
	}
	read := func() int64 {
		var at int64
		if err := database.read.QueryRow("SELECT added_at FROM tracks WHERE id = ?", ids[0]).Scan(&at); err != nil {
			t.Fatal(err)
		}
		return at
	}
	if got := read(); got != first.Unix() {
		t.Errorf("added_at = %d, want the scan time %d", got, first.Unix())
	}
	nt.Title = "Retagged"
	if _, err := database.UpsertTracks(t.Context(), []NewTrack{nt}, smartNow); err != nil {
		t.Fatal(err)
	}
	if got := read(); got != first.Unix() {
		t.Errorf("a re-read moved added_at to %d, want %d", got, first.Unix())
	}
	// An explicit time wins; InsertTrack without one uses now.
	explicit := track("/m/b.mp3")
	explicit.AddedAt = smartNow.Add(-24 * time.Hour)
	id, _, err := database.InsertTrack(explicit)
	if err != nil {
		t.Fatal(err)
	}
	var at int64
	database.read.QueryRow("SELECT added_at FROM tracks WHERE id = ?", id).Scan(&at)
	if at != explicit.AddedAt.Unix() {
		t.Errorf("explicit added_at = %d, want %d", at, explicit.AddedAt.Unix())
	}
	now := time.Now()
	id, _, _ = database.InsertTrack(track("/m/c.mp3"))
	database.read.QueryRow("SELECT added_at FROM tracks WHERE id = ?", id).Scan(&at)
	if d := now.Unix() - at; d < -2 || d > 2 {
		t.Errorf("added_at of a plain insert = %d, want about now (%d)", at, now.Unix())
	}
}

// Criterion: a database from the release before this one keeps every row, and
// the tracks in it get a date they were added (the file's date when the scan
// stored one, else the scan's), plus the new tables and indexes.
func TestMigrationV10AddsSmartPlaylistTables(t *testing.T) {
	if latestVersion() < 10 {
		t.Fatalf("latestVersion() = %d, want at least 10", latestVersion())
	}
	dir := t.TempDir()
	path := buildFixture(t, dir, 9)
	conn := rawDB(t, path)
	if _, err := conn.Exec(`INSERT INTO users (username, password_hash, role, created_at) VALUES ('listener', 'hash', 'user', 1)`); err != nil {
		t.Fatal(err)
	}
	// One track with a real file time, one the last migration left to be read again.
	if _, err := conn.Exec(`UPDATE tracks SET mtime_ns = 1600000000000000000, scanned_at = 1700000000 WHERE id = (SELECT MIN(id) FROM tracks)`); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Exec(`UPDATE tracks SET mtime_ns = 0, scanned_at = 1700000500 WHERE id = (SELECT MAX(id) FROM tracks)`); err != nil {
		t.Fatal(err)
	}
	var firstID, lastID int64
	conn.QueryRow("SELECT MIN(id), MAX(id) FROM tracks").Scan(&firstID, &lastID)
	tracksBefore := countRows(t, conn, "SELECT COUNT(*) FROM tracks")
	entriesBefore := playlistRows(t, conn)
	titlesBefore := queryStrings(t, conn, "SELECT title FROM tracks ORDER BY id")
	if tracksBefore < 2 {
		t.Fatalf("the fixture has %d tracks", tracksBefore)
	}

	database, err := New(path)
	if err != nil {
		t.Fatalf("New on a v9 database: %v", err)
	}
	defer database.Close()

	if got := pragmaString(t, conn, "user_version"); got != strconv.Itoa(latestVersion()) {
		t.Errorf("user_version = %q, want %d", got, latestVersion())
	}
	if got := pragmaString(t, rawDB(t, path+".pre-v10.bak"), "user_version"); got != "9" {
		t.Errorf("pre-v10 backup user_version = %q, want 9", got)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks"); n != tracksBefore {
		t.Errorf("%d tracks after the migration, want %d", n, tracksBefore)
	}
	if got := queryStrings(t, conn, "SELECT title FROM tracks ORDER BY id"); !slices.Equal(got, titlesBefore) {
		t.Errorf("track titles changed")
	}
	if after := playlistRows(t, conn); !slices.Equal(after, entriesBefore) {
		t.Errorf("playlist entries changed")
	}
	var at int64
	conn.QueryRow("SELECT added_at FROM tracks WHERE id = ?", firstID).Scan(&at)
	if at != 1600000000 {
		t.Errorf("a track with a file time got added_at %d, want 1600000000", at)
	}
	conn.QueryRow("SELECT added_at FROM tracks WHERE id = ?", lastID).Scan(&at)
	if at != 1700000500 {
		t.Errorf("a track without one got added_at %d, want its scan time 1700000500", at)
	}
	// A track the fixture never scanned has neither time: its date is unknown,
	// which is 0, so it sorts as the oldest and is never "recent".
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE added_at = 0"); n != tracksBefore-2 {
		t.Errorf("%d tracks have added_at 0, want the %d that were never scanned", n, tracksBefore-2)
	}
	if got := columnNames(t, conn, "smart_playlists"); !slices.Equal(got, []string{"playlist_id", "rules"}) {
		t.Errorf("smart_playlists columns = %v", got)
	}
	if got := columnNames(t, conn, "settings"); !slices.Equal(got, []string{"key", "value"}) {
		t.Errorf("settings columns = %v", got)
	}
	for _, idx := range []string{"idx_play_events_user_track", "idx_tracks_year", "idx_tracks_added"} {
		if n := countRows(t, conn, "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = ?", idx); n != 1 {
			t.Errorf("index %s is missing", idx)
		}
	}
	assertNoForeignKeyViolations(t, conn)

	// The migrated database evaluates a smart playlist.
	user, _, err := database.GetUserCredentials("listener")
	if err != nil {
		t.Fatal(err)
	}
	if n, err := database.CountSmartTracks(SmartQuery{UserID: user.ID, Now: time.Now(), Limit: 10}); err != nil || n != tracksBefore {
		t.Errorf("CountSmartTracks on a migrated database = %d, %v; want %d", n, err, tracksBefore)
	}
}

func TestFreshDatabaseHasTheSmartPlaylistSchema(t *testing.T) {
	_, path := openTestDB(t)
	conn := rawDB(t, path)
	if !slices.Contains(columnNames(t, conn, "tracks"), "added_at") {
		t.Errorf("tracks has no added_at; columns are %v", columnNames(t, conn, "tracks"))
	}
	if got := columnNames(t, conn, "smart_playlists"); len(got) != 2 {
		t.Errorf("smart_playlists columns = %v", got)
	}
}
