package db

import (
	"slices"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func addGenreTrack(t *testing.T, database *DB, path, title, artist, genre string) int64 {
	t.Helper()
	nt := genreTrack(path, genre)
	nt.Title, nt.Artist = title, artist
	id, _, err := database.InsertTrack(nt)
	if err != nil {
		t.Fatal(err)
	}
	return id
}

// The assistant filters by genre, shows it, and lists the genres that exist.
func TestFindTracksFiltersByGenreAndReportsIt(t *testing.T) {
	database, _ := openTestDB(t)
	addGenreTrack(t, database, "/m/1.mp3", "Smells Like Teen Spirit", "Nirvana", "Grunge")
	addGenreTrack(t, database, "/m/2.mp3", "Creep", "Radiohead", "Alternative Rock")
	addGenreTrack(t, database, "/m/3.mp3", "Black", "Pearl Jam", "Hard Rock")
	addGenreTrack(t, database, "/m/4.mp3", "Untagged", "Nobody", "")

	got, total, err := database.FindTracks(TrackFilter{Genre: "rock", Sort: "title"})
	if err != nil || total != 2 || !slices.Equal(titles(got), []string{"Black", "Creep"}) {
		t.Fatalf("FindTracks(genre rock) = %v (%d), %v; want the two rock tracks", titles(got), total, err)
	}
	if got[0].Genre != "Hard Rock" || got[1].Genre != "Alternative Rock" {
		t.Errorf("genres = %q and %q, want them reported", got[0].Genre, got[1].Genre)
	}
	if got, _, _ := database.FindTracks(TrackFilter{Genre: "GRUNGE"}); len(got) != 1 || got[0].Title != "Smells Like Teen Spirit" {
		t.Errorf("FindTracks(GRUNGE) = %v, want a case-insensitive match", titles(got))
	}
	// A wildcard in the text is a literal.
	if got, _, _ := database.FindTracks(TrackFilter{Genre: "%"}); len(got) != 0 {
		t.Errorf("FindTracks(genre %%) matched %d tracks", len(got))
	}

	facets, err := database.Facets("genre", 10)
	if err != nil || len(facets) != 3 {
		t.Fatalf("Facets(genre) = %+v, %v; want the 3 genres that are set, not the empty one", facets, err)
	}
	for _, f := range facets {
		if f.Name == "" || f.Count != 1 {
			t.Errorf("genre facet %+v", f)
		}
	}
}

type historySetup struct {
	database      *DB
	ann, bob      models.User
	a, b, c, gone int64
	now           time.Time
}

// ann played a (3 times), b (once), c (twice) and gone (once); bob played c five times.
// a and b are by X, c and gone by Y.
func historyFixture(t *testing.T) historySetup {
	t.Helper()
	database, _ := openTestDB(t)
	h := historySetup{database: database, now: playedAt}
	h.ann = mustUser(t, database, "ann", models.RoleUser)
	h.bob = mustUser(t, database, "bob", models.RoleUser)
	h.a = addGenreTrack(t, database, "/m/a.mp3", "Alpha", "X", "")
	h.b = addGenreTrack(t, database, "/m/b.mp3", "Beta", "X", "")
	h.c = addGenreTrack(t, database, "/m/c.mp3", "Gamma", "Y", "")
	h.gone = addGenreTrack(t, database, "/m/gone.mp3", "Delta", "Y", "")
	play := func(user models.User, track int64, ago time.Duration) {
		t.Helper()
		if _, err := database.RecordPlay(NewPlay{UserID: user.ID, TrackID: track, StartedAt: h.now.Add(-ago), PlayedMs: 60000}); err != nil {
			t.Fatal(err)
		}
	}
	day := 24 * time.Hour
	play(h.ann, h.a, 1*time.Hour)
	play(h.ann, h.a, 2*day)
	play(h.ann, h.a, 40*day)
	play(h.ann, h.b, 3*day)
	play(h.ann, h.c, 5*day)
	play(h.ann, h.c, 50*day)
	play(h.ann, h.gone, 4*day)
	for i := 0; i < 5; i++ {
		play(h.bob, h.c, time.Duration(i+1)*time.Hour)
	}
	return h
}

func TestListeningHistoryRanksTheUsersOwnPlaysOnly(t *testing.T) {
	h := historyFixture(t)
	if _, err := h.database.write.Exec("UPDATE tracks SET missing_since = 1 WHERE id = ?", h.gone); err != nil {
		t.Fatal(err)
	}

	rows, err := h.database.ListeningHistory(h.ann.ID, "tracks", time.Time{}, 10)
	if err != nil {
		t.Fatal(err)
	}
	type got struct {
		id    int64
		plays int
	}
	var have []got
	for _, r := range rows {
		have = append(have, got{r.Track.ID, r.Plays})
	}
	// ann only (bob's five plays of c are not hers), and not the track a scan marked missing.
	want := []got{{h.a, 3}, {h.c, 2}, {h.b, 1}}
	if !slices.Equal(have, want) {
		t.Errorf("by tracks = %+v, want %+v", have, want)
	}
	if !rows[0].LastPlayed.Equal(h.now.Add(-time.Hour)) {
		t.Errorf("last played of the top track = %v, want its most recent play", rows[0].LastPlayed)
	}

	if rows, _ := h.database.ListeningHistory(h.bob.ID, "tracks", time.Time{}, 10); len(rows) != 1 || rows[0].Plays != 5 {
		t.Errorf("bob's history = %+v, want his five plays of one track", rows)
	}
}

func TestListeningHistoryByArtistAndRecent(t *testing.T) {
	h := historyFixture(t)
	rows, err := h.database.ListeningHistory(h.ann.ID, "artists", time.Time{}, 10)
	if err != nil || len(rows) != 2 {
		t.Fatalf("by artists = %+v, %v", rows, err)
	}
	// X: a three times and b once. Y: c twice and gone once.
	if rows[0].Artist != "X" || rows[0].Plays != 4 || rows[1].Artist != "Y" || rows[1].Plays != 3 || rows[0].Track != nil {
		t.Errorf("by artists = %+v", rows)
	}

	recent, err := h.database.ListeningHistory(h.ann.ID, "recent", time.Time{}, 3)
	if err != nil || len(recent) != 3 {
		t.Fatalf("recent = %+v, %v", recent, err)
	}
	var order []int64
	for _, r := range recent {
		order = append(order, r.Track.ID)
		if r.Plays != 1 {
			t.Errorf("a recent row stands for one play, got %d", r.Plays)
		}
	}
	// newest first: a (1h), a (2d), b (3d)
	if !slices.Equal(order, []int64{h.a, h.a, h.b}) {
		t.Errorf("recent order = %v, want the newest plays first", order)
	}
}

func TestListeningHistoryHonoursThePeriod(t *testing.T) {
	h := historyFixture(t)
	week, _ := h.database.ListeningHistory(h.ann.ID, "tracks", h.now.Add(-7*24*time.Hour), 10)
	have := map[int64]int{}
	for _, r := range week {
		have[r.Track.ID] = r.Plays
	}
	// within a week: a twice, b once, c once, gone once (the 40 and 50 day old plays are out)
	if have[h.a] != 2 || have[h.b] != 1 || have[h.c] != 1 {
		t.Errorf("last week = %v", have)
	}
	if _, err := h.database.ListeningHistory(h.ann.ID, "decades", time.Time{}, 10); err == nil {
		t.Error("an unknown ranking was accepted")
	}
}

// The artist ranking counts plays under the lead artist, as the artist list
// does: "X / Z" and "X feat. W" are plays of X.
func TestListeningHistoryByArtistUsesTheLeadArtist(t *testing.T) {
	h := historyFixture(t)
	duet := addGenreTrack(t, h.database, "/m/duet.mp3", "Duet", "X / Z", "")
	feat := addGenreTrack(t, h.database, "/m/feat.mp3", "Feat", "X feat. W", "")
	for _, id := range []int64{duet, feat} {
		if _, err := h.database.RecordPlay(NewPlay{UserID: h.ann.ID, TrackID: id, StartedAt: h.now.Add(-time.Minute), PlayedMs: 60000}); err != nil {
			t.Fatal(err)
		}
	}
	rows, err := h.database.ListeningHistory(h.ann.ID, "artists", time.Time{}, 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 2 || rows[0].Artist != "X" || rows[0].Plays != 6 || !rows[0].LastPlayed.Equal(h.now.Add(-time.Minute)) {
		t.Errorf("by artists = %+v, want X first with 6 plays, last a minute ago", rows)
	}
	if one, _ := h.database.ListeningHistory(h.ann.ID, "artists", time.Time{}, 1); len(one) != 1 || one[0].Artist != "X" {
		t.Errorf("limit 1 = %+v, want only X", one)
	}
}
