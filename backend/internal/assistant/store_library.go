package assistant

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// StoreLibrary is the LibraryQuery over the server's database: the track
// index, genre tags and each user's recorded plays.
type StoreLibrary struct {
	store *db.DB
	// Now is the clock that history periods count back from. Tests replace it.
	Now func() time.Time
}

// NewStoreLibrary returns the library query over store.
func NewStoreLibrary(store *db.DB) *StoreLibrary {
	return &StoreLibrary{store: store, Now: time.Now}
}

func (l *StoreLibrary) Capabilities() Capabilities { return Capabilities{Genre: true, History: true} }

func (l *StoreLibrary) Summary(context.Context) (Summary, error) {
	tracks, artists, albums, err := l.store.LibraryCounts()
	return Summary{Tracks: tracks, Artists: artists, Albums: albums}, err
}

func fromModel(t models.LibraryTrack) Track {
	return Track{ID: t.ID, Title: t.Title, Artist: t.Artist, Album: t.Album, AlbumID: t.AlbumID, Year: t.Year, Seconds: int(t.Duration), Genre: t.Genre, Accent: t.Accent}
}

func fromModels(ts []models.LibraryTrack) []Track {
	out := make([]Track, len(ts))
	for i, t := range ts {
		out[i] = fromModel(t)
	}
	return out
}

func (l *StoreLibrary) Search(_ context.Context, p SearchParams) (SearchResult, error) {
	tracks, total, err := l.store.FindTracks(db.TrackFilter{
		Words: strings.Fields(p.Query), Artist: p.Artist, Album: p.Album, Genre: p.Genre,
		YearMin: p.YearMin, YearMax: p.YearMax, Sort: p.Sort, Limit: p.Limit,
	})
	if err != nil {
		return SearchResult{}, err
	}
	return SearchResult{Total: total, Tracks: fromModels(tracks)}, nil
}

func (l *StoreLibrary) Closest(_ context.Context, text string, limit int) ([]Track, error) {
	tracks, err := l.store.ClosestTracks(text, limit)
	if errors.Is(err, db.ErrInvalidQuery) {
		return nil, nil // text that cannot be searched has nothing close
	}
	return fromModels(tracks), err
}

const albumLookupLimit = 6

func (l *StoreLibrary) Album(_ context.Context, p AlbumParams) (AlbumResult, error) {
	id := p.AlbumID
	if id <= 0 {
		albums, err := l.store.FindAlbums(p.Title, p.Artist, albumLookupLimit)
		if err != nil || len(albums) == 0 {
			return AlbumResult{}, err
		}
		pick := albums
		if len(albums) > 1 {
			// "Abbey Road" is one album even though "Abbey Road (Remastered)" also
			// contains it. An exact title settles it when only one album has it.
			var exact []models.AlbumGroup
			for _, a := range albums {
				if strings.EqualFold(a.Album, p.Title) {
					exact = append(exact, a)
				}
			}
			if len(exact) == 1 {
				pick = exact
			}
		}
		if len(pick) > 1 {
			refs := make([]AlbumRef, len(pick))
			for i, a := range pick {
				refs[i] = AlbumRef{ID: a.FirstTrackID, Title: a.Album, Artist: a.Artist, Year: a.Year, TrackCount: a.TrackCount}
			}
			return AlbumResult{Candidates: refs}, nil
		}
		id = pick[0].FirstTrackID
	}
	tracks, err := l.store.AlbumTracks(id, maxAlbumRows+1)
	if err != nil || len(tracks) == 0 {
		return AlbumResult{}, err
	}
	count, year, err := l.store.AlbumSize(id)
	if err != nil {
		return AlbumResult{}, err
	}
	ref := AlbumRef{ID: tracks[0].AlbumID, Title: tracks[0].Album, Artist: tracks[0].Artist, Year: year, TrackCount: count}
	return AlbumResult{Album: &ref, Tracks: fromModels(tracks)}, nil
}

func (l *StoreLibrary) Facets(_ context.Context, kind string, limit int) ([]Facet, error) {
	fs, err := l.store.Facets(kind, limit)
	if err != nil {
		return nil, err
	}
	out := make([]Facet, len(fs))
	for i, f := range fs {
		out[i] = Facet{Name: f.Name, Count: f.Count}
	}
	return out, nil
}

func (l *StoreLibrary) Tracks(_ context.Context, ids []int64) ([]Track, error) {
	tracks, err := l.store.TracksByIDs(ids)
	return fromModels(tracks), err
}

// historyPeriods are how far back each period the model can ask for reaches.
var historyPeriods = map[string]time.Duration{
	"week":  7 * 24 * time.Hour,
	"month": 30 * 24 * time.Hour,
	"year":  365 * 24 * time.Hour,
}

// History reads the plays of one user. A period the tool did not name reads
// all of them. The rows of a ranking by artist carry the artist's name and no
// track.
func (l *StoreLibrary) History(_ context.Context, userID int64, p HistoryParams) (HistoryResult, error) {
	now := l.Now()
	var since time.Time
	if d, ok := historyPeriods[p.Period]; ok {
		since = now.Add(-d)
	}
	rows, err := l.store.ListeningHistory(userID, p.By, since, p.Limit)
	if err != nil {
		return HistoryResult{}, err
	}
	out := HistoryResult{Available: true, Rows: make([]HistoryRow, 0, len(rows))}
	for _, r := range rows {
		hr := HistoryRow{Plays: r.Plays, LastPlayedDaysAgo: max(int(now.Sub(r.LastPlayed)/(24*time.Hour)), 0)}
		if r.Track != nil {
			t := fromModel(*r.Track)
			hr.Track, hr.Artist = &t, t.Artist
		} else {
			hr.Name = r.Artist
		}
		out.Rows = append(out.Rows, hr)
	}
	return out, nil
}
