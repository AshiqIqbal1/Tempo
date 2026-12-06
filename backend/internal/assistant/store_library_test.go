package assistant_test

import (
	"context"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func seededStoreLibrary(t *testing.T) (*assistant.StoreLibrary, []int64) {
	t.Helper()
	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	var ids []int64
	for i, r := range []struct {
		title, artist, album string
		year                 int
	}{
		{"Come Together", "The Beatles", "Abbey Road", 1969},
		{"Something", "The Beatles", "Abbey Road", 1969},
		{"Come Together", "The Beatles", "Abbey Road (Remastered)", 2019},
		{"Greatest", "Band A", "Greatest Hits", 2001},
		{"Greatest", "Band B", "Greatest Hits", 2005},
	} {
		id, _, err := store.InsertTrack(db.NewTrack{Track: models.Track{
			Title: r.title, Artist: r.artist, Album: r.album, Year: r.year, Duration: 200,
			Path: filepath.Join("/music", string(rune('a'+i)), r.title+".mp3"),
		}})
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	return assistant.NewStoreLibrary(store), ids
}

func TestStoreLibraryAlbumPicksAnExactTitleOverALongerOne(t *testing.T) {
	lib, ids := seededStoreLibrary(t)
	res, err := lib.Album(context.Background(), assistant.AlbumParams{Title: "abbey road"})
	if err != nil || res.Album == nil {
		t.Fatalf("Album = %+v, %v; want the one album", res, err)
	}
	if res.Album.ID != ids[0] || res.Album.TrackCount != 2 || len(res.Tracks) != 2 {
		t.Errorf("album = %+v with %d tracks, want the two track Abbey Road", res.Album, len(res.Tracks))
	}
}

func TestStoreLibraryAlbumOffersCandidatesWhenTheTitleIsShared(t *testing.T) {
	lib, _ := seededStoreLibrary(t)
	res, err := lib.Album(context.Background(), assistant.AlbumParams{Title: "greatest hits"})
	if err != nil || res.Album != nil || len(res.Candidates) != 2 {
		t.Fatalf("Album = %+v, %v; want two candidates", res, err)
	}
	// An id picks one of them.
	one, err := lib.Album(context.Background(), assistant.AlbumParams{AlbumID: res.Candidates[1].ID})
	if err != nil || one.Album == nil || one.Album.Artist != "Band B" {
		t.Errorf("Album by id = %+v, %v; want Band B's album", one, err)
	}
	if none, _ := lib.Album(context.Background(), assistant.AlbumParams{Title: "nothing like it"}); none.Album != nil || len(none.Candidates) != 0 {
		t.Errorf("Album for an unknown title = %+v", none)
	}
}

func TestStoreLibrarySummaryCountsTheLibrary(t *testing.T) {
	lib, _ := seededStoreLibrary(t)
	sum, err := lib.Summary(context.Background())
	if err != nil || sum.Tracks != 5 {
		t.Errorf("Summary = %+v, %v", sum, err)
	}
}

// Genre tags and plays are recorded, so the assistant offers both.
func TestStoreLibraryOffersGenreAndHistory(t *testing.T) {
	lib, _ := seededStoreLibrary(t)
	if caps := lib.Capabilities(); !caps.Genre || !caps.History {
		t.Errorf("capabilities = %+v, want genre and history", caps)
	}
}

func genreStoreLibrary(t *testing.T) (*assistant.StoreLibrary, *db.DB, []int64) {
	t.Helper()
	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	var ids []int64
	for i, r := range []struct{ title, artist, genre string }{
		{"Smells Like Teen Spirit", "Nirvana", "Grunge"},
		{"Creep", "Radiohead", "Alternative Rock"},
		{"Black", "Pearl Jam", "Hard Rock"},
	} {
		id, _, err := store.InsertTrack(db.NewTrack{Track: models.Track{
			Title: r.title, Artist: r.artist, Album: "A" + r.title, Genre: r.genre, Duration: 200,
			Path: filepath.Join("/music", string(rune('a'+i)), r.title+".mp3"),
		}})
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	return assistant.NewStoreLibrary(store), store, ids
}

func TestStoreLibrarySearchFiltersByGenreAndShowsIt(t *testing.T) {
	lib, _, _ := genreStoreLibrary(t)
	res, err := lib.Search(context.Background(), assistant.SearchParams{Genre: "rock", Sort: "title", Limit: 10})
	if err != nil || res.Total != 2 || len(res.Tracks) != 2 {
		t.Fatalf("Search(genre rock) = %+v, %v; want the two rock tracks", res, err)
	}
	if res.Tracks[0].Genre != "Hard Rock" || res.Tracks[1].Genre != "Alternative Rock" {
		t.Errorf("genres = %q and %q, want them reported", res.Tracks[0].Genre, res.Tracks[1].Genre)
	}
	facets, err := lib.Facets(context.Background(), "genre", 10)
	if err != nil || len(facets) != 3 {
		t.Errorf("Facets(genre) = %+v, %v; want the three genres", facets, err)
	}
}

func TestStoreLibraryHistoryReadsOnlyTheUsersOwnPlays(t *testing.T) {
	lib, store, ids := genreStoreLibrary(t)
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	lib.Now = func() time.Time { return now }
	ann, err := store.CreateUser("ann", "hash", models.RoleUser, now)
	if err != nil {
		t.Fatal(err)
	}
	bob, err := store.CreateUser("bob", "hash", models.RoleUser, now)
	if err != nil {
		t.Fatal(err)
	}
	play := func(user, track int64, ago time.Duration) {
		t.Helper()
		if _, err := store.RecordPlay(db.NewPlay{UserID: user, TrackID: track, StartedAt: now.Add(-ago), PlayedMs: 100000, Source: "web"}); err != nil {
			t.Fatal(err)
		}
	}
	day := 24 * time.Hour
	play(ann.ID, ids[0], 1*day)
	play(ann.ID, ids[0], 2*day)
	play(ann.ID, ids[1], 3*day)
	play(ann.ID, ids[2], 40*day) // older than a month
	play(bob.ID, ids[2], 1*day)
	play(bob.ID, ids[2], 2*day)
	play(bob.ID, ids[2], 3*day)

	ctx := context.Background()
	res, err := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "month", By: "tracks", Limit: 10})
	if err != nil || !res.Available || len(res.Rows) != 2 {
		t.Fatalf("History(month, tracks) = %+v, %v; want two tracks", res, err)
	}
	if top := res.Rows[0]; top.Track == nil || top.Track.Title != "Smells Like Teen Spirit" || top.Plays != 2 || top.LastPlayedDaysAgo != 1 {
		t.Errorf("top row = %+v, want Nirvana's two plays, last one day ago", top)
	}
	if res, _ := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "week", By: "tracks", Limit: 10}); len(res.Rows) != 2 {
		t.Errorf("a week has %d rows, want 2", len(res.Rows))
	}
	if res, _ := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "all", By: "tracks", Limit: 10}); len(res.Rows) != 3 {
		t.Errorf("all time has %d rows, want 3", len(res.Rows))
	}

	artists, err := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "all", By: "artists", Limit: 10})
	if err != nil || len(artists.Rows) != 3 || artists.Rows[0].Name != "Nirvana" || artists.Rows[0].Track != nil || artists.Rows[0].Plays != 2 {
		t.Errorf("History(artists) = %+v, %v; want Nirvana first with no track", artists, err)
	}
	recent, err := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "week", By: "recent", Limit: 10})
	if err != nil || len(recent.Rows) != 3 || recent.Rows[0].Track == nil || recent.Rows[0].Track.Title != "Smells Like Teen Spirit" {
		t.Errorf("History(recent) = %+v, %v; want the latest play first", recent, err)
	}
	// Bob's plays are not Ann's.
	if res, _ := lib.History(ctx, ann.ID, assistant.HistoryParams{Period: "week", By: "tracks", Limit: 10}); res.Rows[0].Track.Title == "Black" {
		t.Errorf("Ann sees Bob's plays: %+v", res.Rows)
	}
}

func TestStoreLibraryHistoryIsEmptyForAUserWhoPlayedNothing(t *testing.T) {
	lib, store, _ := genreStoreLibrary(t)
	ann, err := store.CreateUser("ann", "hash", models.RoleUser, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	res, err := lib.History(context.Background(), ann.ID, assistant.HistoryParams{Period: "all", By: "tracks", Limit: 10})
	if err != nil || !res.Available || len(res.Rows) != 0 {
		t.Errorf("History = %+v, %v; want an available, empty result", res, err)
	}
}

// The tools search through the shared query layer, so a name typed without its
// accents, or with a slip of the keys, still finds the track.
func TestStoreLibrarySearchIgnoresAccentsAndTypos(t *testing.T) {
	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	for i, r := range []struct{ title, artist, album string }{
		{"Halo", "Beyoncé", "I Am... Sasha Fierce"},
		{"Karma Police", "Radiohead", "OK Computer"},
		{"Paranoid Android", "Radiohead", "OK Computer"},
	} {
		if _, _, err := store.InsertTrack(db.NewTrack{Track: models.Track{
			Title: r.title, Artist: r.artist, Album: r.album, Duration: 200,
			Path: filepath.Join("/music", string(rune('a'+i)), r.title+".mp3"),
		}}); err != nil {
			t.Fatal(err)
		}
	}
	lib := assistant.NewStoreLibrary(store)
	for _, tc := range []struct {
		query     string
		wantFirst string
		wantTotal int
	}{
		{"beyonce", "Halo", 1},
		{"radiohed karma", "Karma Police", 1},
		{"paranoyd", "Paranoid Android", 1},
		{"radiohead", "Karma Police", 2},
	} {
		res, err := lib.Search(context.Background(), assistant.SearchParams{Query: tc.query, Sort: "relevance", Limit: 10})
		if err != nil || res.Total != tc.wantTotal || len(res.Tracks) == 0 || res.Tracks[0].Title != tc.wantFirst {
			t.Errorf("Search(%q) = %+v, %v; want %d match, %q first", tc.query, res, err, tc.wantTotal, tc.wantFirst)
		}
	}
	res, err := lib.Search(context.Background(), assistant.SearchParams{Query: "zzzzqqqq", Sort: "relevance", Limit: 10})
	if err != nil || res.Total != 0 || len(res.Tracks) != 0 {
		t.Errorf("Search(nothing) = %+v, %v; want no matches", res, err)
	}
}

// When a search finds nothing, the closest tracks are the ones that share a
// word with it, as tracks of the library with their ids and album ids.
func TestStoreLibraryClosestFindsTracksThatShareAWord(t *testing.T) {
	lib, ids := seededStoreLibrary(t)
	ctx := context.Background()

	res, err := lib.Search(ctx, assistant.SearchParams{Query: "Come Together Kun Faya Kun", Sort: "relevance", Limit: 10})
	if err != nil || res.Total != 0 {
		t.Fatalf("the exact search finds %+v, %v: the test needs a query it cannot answer", res, err)
	}
	got, err := lib.Closest(ctx, "Come Together Kun Faya Kun", 5)
	if err != nil || len(got) != 2 {
		t.Fatalf("Closest = %+v, %v; want the two Come Together tracks", got, err)
	}
	for _, tr := range got {
		if tr.Title != "Come Together" || tr.Artist != "The Beatles" || tr.AlbumID == 0 {
			t.Errorf("track = %+v, want Come Together with an album id", tr)
		}
	}
	if got[0].ID != ids[0] && got[0].ID != ids[2] {
		t.Errorf("ids = %d and %d, want the two Come Together ids %d and %d", got[0].ID, got[1].ID, ids[0], ids[2])
	}
	if none, err := lib.Closest(ctx, "Kun Faya Kun", 5); err != nil || len(none) != 0 {
		t.Errorf("Closest(unrelated) = %+v, %v; want none", none, err)
	}
}

// Text that cannot be searched has no close matches. It is not an error: the
// model is told nothing is close.
func TestStoreLibraryClosestTakesTextItCannotSearchAsNothingClose(t *testing.T) {
	lib, _ := seededStoreLibrary(t)
	for _, text := range []string{"come\x00together", "come\xfftogether"} {
		if got, err := lib.Closest(context.Background(), text, 5); err != nil || len(got) != 0 {
			t.Errorf("Closest(%q) = %+v, %v; want nothing and no error", text, got, err)
		}
	}
}

func TestStoreLibraryAlbumCountsEveryTrackOfALongAlbum(t *testing.T) {
	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	var first int64
	for i := 0; i < 150; i++ {
		id, _, err := store.InsertTrack(db.NewTrack{Track: models.Track{
			Title: fmt.Sprintf("Part %d", i+1), Artist: "Choir", Album: "Complete Works", Duration: 60,
			Path: fmt.Sprintf("/music/works/%03d.mp3", i),
		}})
		if err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			first = id
		}
	}
	res, err := assistant.NewStoreLibrary(store).Album(context.Background(), assistant.AlbumParams{AlbumID: first})
	if err != nil || res.Album == nil {
		t.Fatalf("Album = %+v, %v", res, err)
	}
	if res.Album.TrackCount != 150 {
		t.Errorf("track_count = %d, want all 150 tracks of the album", res.Album.TrackCount)
	}
}
