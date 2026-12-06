package voice

import (
	"context"
	"fmt"
	"sync"
	"sync/atomic"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Library is what the resolver reads. Every method returns only tracks whose
// file is present, and none takes or returns a file path.
type Library interface {
	// Matches returns the tracks that have every word of text in their title,
	// artist, album or genre, by the search index. It forgives case, accents and
	// apostrophes, and it does not find a typo or another spelling.
	Matches(ctx context.Context, text string) ([]Row, error)
	// Names returns the names of every track, and a version that changes when
	// they do.
	Names(ctx context.Context) (Snapshot, error)
	// Playlists lists the playlists a user can see: their own and the shared ones.
	Playlists(ctx context.Context, userID int64) ([]Playlist, error)
	// Songs returns the tracks with these ids.
	Songs(ctx context.Context, ids []int64) ([]Card, error)
	// AlbumTracks, ArtistTracks and PlaylistTracks return at most limit tracks
	// in the order they are played, and how many there are in all.
	AlbumTracks(ctx context.Context, album, artist string, limit int) ([]Card, int, error)
	ArtistTracks(ctx context.Context, artist string, limit int) ([]Card, int, error)
	PlaylistTracks(ctx context.Context, id int64, limit int) ([]Card, int, error)
}

// Row is the names of one track.
type Row struct {
	ID                   int64
	Title, Artist, Album string
}

// Snapshot is the names of the whole library at one version.
type Snapshot struct {
	Version string
	Rows    []Row
}

// Playlist is a playlist a user can see. Owned is false for a shared one.
type Playlist struct {
	ID     int64
	Name   string
	Owned  bool
	Tracks int
}

// StoreLibrary is the Library over the server's database.
type StoreLibrary struct {
	store *db.DB

	mu    sync.Mutex
	stamp db.NameStamp
	snap  *Snapshot
	reads atomic.Int64
}

// NewStoreLibrary returns the library of a database.
func NewStoreLibrary(store *db.DB) *StoreLibrary { return &StoreLibrary{store: store} }

func fromNameRows(rows []db.NameRow) []Row {
	out := make([]Row, len(rows))
	for i, r := range rows {
		out[i] = Row{ID: r.ID, Title: r.Title, Artist: r.Artist, Album: r.Album}
	}
	return out
}

func (l *StoreLibrary) Matches(_ context.Context, text string) ([]Row, error) {
	rows, err := l.store.NameMatches(text, 5000)
	return fromNameRows(rows), err
}

// Names reads the names of the library when they have changed since the last
// call, and returns the ones it kept when they have not. Telling takes one
// query over the track table.
func (l *StoreLibrary) Names(context.Context) (Snapshot, error) {
	stamp, err := l.store.NameStamp()
	if err != nil {
		return Snapshot{}, err
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.snap != nil && l.stamp == stamp {
		return *l.snap, nil
	}
	rows, err := l.store.NameRows()
	if err != nil {
		return Snapshot{}, err
	}
	l.reads.Add(1)
	l.stamp = stamp
	l.snap = &Snapshot{Version: fmt.Sprintf("%d.%d.%d", stamp.Tracks, stamp.MaxID, stamp.Mtimes), Rows: fromNameRows(rows)}
	return *l.snap, nil
}

// snapshotReads is how many times the names were read from the database, for tests.
func (l *StoreLibrary) snapshotReads() int64 { return l.reads.Load() }

func (l *StoreLibrary) Playlists(_ context.Context, userID int64) ([]Playlist, error) {
	names, err := l.store.PlaylistNames(userID)
	if err != nil {
		return nil, err
	}
	out := make([]Playlist, len(names))
	for i, p := range names {
		out[i] = Playlist{ID: p.ID, Name: p.Name, Owned: p.Owned, Tracks: p.Tracks}
	}
	return out, nil
}

func (l *StoreLibrary) Songs(_ context.Context, ids []int64) ([]Card, error) {
	tracks, err := l.store.TracksByIDs(ids)
	if err != nil {
		return nil, err
	}
	out := make([]Card, len(tracks))
	for i, t := range tracks {
		out[i] = Card{ID: t.ID, Title: t.Title, Artist: t.Artist, Album: t.Album, Year: t.Year, Seconds: int(t.Duration), Accent: t.Accent}
	}
	return out, nil
}

func cards(tracks []models.Track, limit int) ([]Card, int) {
	total := len(tracks)
	out := make([]Card, 0, min(total, limit))
	for _, t := range tracks[:min(total, limit)] {
		out = append(out, Card{ID: t.ID, Title: t.Title, Artist: t.Artist, Album: t.Album, Year: t.Year, Seconds: int(t.Duration), Accent: t.Accent})
	}
	return out, total
}

func (l *StoreLibrary) AlbumTracks(_ context.Context, album, artist string, limit int) ([]Card, int, error) {
	tracks, err := l.store.GetTracksByAlbum(album, artist)
	out, total := cards(tracks, limit)
	return out, total, err
}

func (l *StoreLibrary) ArtistTracks(_ context.Context, artist string, limit int) ([]Card, int, error) {
	tracks, err := l.store.GetTracksByArtist(artist)
	out, total := cards(tracks, limit)
	return out, total, err
}

func (l *StoreLibrary) PlaylistTracks(_ context.Context, id int64, limit int) ([]Card, int, error) {
	tracks, err := l.store.GetPlaylistTracks(id, limit, 0)
	out, _ := cards(tracks, limit)
	return out, len(out), err
}
