package assistant

import "context"

// LibraryQuery is everything the assistant reads from the music library. The
// service and the tools depend on this and on nothing else, so the query layer
// behind it can change (full text search, genre tags, play history) without
// touching them.
//
// Every method returns only tracks that are present on disk, and none of them
// takes or returns a file path.
type LibraryQuery interface {
	// Capabilities says what the library can answer today.
	Capabilities() Capabilities
	// Summary is a count of what the library holds, for the system prompt.
	Summary(ctx context.Context) (Summary, error)
	// Search finds tracks. Total is the number of matches, Tracks at most Limit
	// of them.
	Search(ctx context.Context, p SearchParams) (SearchResult, error)
	// Closest returns the tracks that come nearest to text, at most limit of
	// them and best first, for when a search found nothing: any word of text may
	// match, loosely. It is a guess at what was meant, never a match, and the
	// caller must say so. Text that cannot be searched has no close tracks.
	Closest(ctx context.Context, text string, limit int) ([]Track, error)
	// Album finds an album by id or title. A title that fits several albums
	// returns them as Candidates, with no tracks.
	Album(ctx context.Context, p AlbumParams) (AlbumResult, error)
	// Facets lists the values of a field ("artist", "decade" or, when the library
	// has genres, "genre") with their counts, most common first.
	Facets(ctx context.Context, kind string, limit int) ([]Facet, error)
	// Tracks returns the tracks that exist among ids, in the order of ids.
	Tracks(ctx context.Context, ids []int64) ([]Track, error)
	// History reads one user's listening history. When it is not recorded it
	// returns a result with Available false and a Note, and no error.
	History(ctx context.Context, userID int64, p HistoryParams) (HistoryResult, error)
}

// Capabilities is what the library can do beyond the basics. The assistant
// offers a tool argument only when the library can serve it.
type Capabilities struct {
	// Genre is true when tracks have genre tags that Search can filter on.
	Genre bool
	// History is true when plays are recorded.
	History bool
}

// Track is a track as the assistant sees it.
type Track struct {
	ID      int64
	Title   string
	Artist  string
	Album   string
	AlbumID int64
	Year    int
	Seconds int
	Genre   string
	// Accent is the dominant colour of the track's cover as "#RRGGBB", or empty.
	// It goes to the app on the cards and never to the model.
	Accent string
}

// Summary counts the library.
type Summary struct {
	Tracks, Artists, Albums int
}

// SearchParams are the filters of a search. All of them are optional and they
// combine with AND.
type SearchParams struct {
	Query            string
	Artist, Album    string
	Genre            string
	YearMin, YearMax int
	// Sort is "relevance", "year_asc", "year_desc", "title" or "random".
	Sort  string
	Limit int
}

// SearchResult is the answer to a search.
type SearchResult struct {
	Total  int
	Tracks []Track
}

// AlbumParams name an album by id, or by title and, to tell apart albums that
// share one, artist.
type AlbumParams struct {
	AlbumID       int64
	Title, Artist string
}

// AlbumRef is an album.
type AlbumRef struct {
	ID         int64
	Title      string
	Artist     string
	Year       int
	TrackCount int
}

// AlbumResult is the answer to an album lookup: one album with its tracks in
// order, or several candidates, or nothing.
type AlbumResult struct {
	Album      *AlbumRef
	Tracks     []Track
	Candidates []AlbumRef
}

// Facet is a value of a field, with how many tracks have it.
type Facet struct {
	Name  string
	Count int
}

// HistoryParams say what to read from the listening history.
type HistoryParams struct {
	// Period is "week", "month", "year" or "all".
	Period string
	// By is "tracks", "artists" or "recent".
	By    string
	Limit int
}

// HistoryRow is one line of the history. Track is set when the row is a track
// and Name when it is an artist.
type HistoryRow struct {
	Track             *Track
	Name              string
	Artist            string
	Plays             int
	LastPlayedDaysAgo int
}

// HistoryResult is the answer to a history lookup.
type HistoryResult struct {
	// Available is false when plays are not recorded; Note says so.
	Available bool
	Note      string
	Rows      []HistoryRow
}
