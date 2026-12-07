package db

import (
	"database/sql"
	"errors"
	"fmt"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// The queries in this file serve the assistant's library tools. A search with
// words and the default order runs on the shared track query (see Query), so
// it ignores accents and forgives typos. The other orders, and searches with
// only filters, still use the queries here.

// TrackFilter selects tracks. Every field that is set must match.
type TrackFilter struct {
	// Words must each appear in the title, the artist or the album.
	Words         []string
	Artist, Album string // a part of the name
	Genre         string // a part of the genre tag, ignoring case
	YearMin       int    // 0 leaves the range open
	YearMax       int
	// Sort is relevance (the default), year_asc, year_desc, title or random.
	Sort  string
	Limit int // default 25
}

const defaultFindLimit = 25

const albumIDColumn = `(SELECT MIN(a.id) FROM tracks a
	WHERE a.album = t.album AND a.artist = t.artist AND a.missing_since IS NULL)`

func likeFragment(s string) string { return "%" + escapeLike(s) + "%" }

func (f TrackFilter) where() (string, []any) {
	conds := []string{"t.missing_since IS NULL"}
	var args []any
	for _, w := range f.Words {
		p := likeFragment(w)
		conds = append(conds, `(t.title LIKE ? ESCAPE '\' OR t.artist LIKE ? ESCAPE '\' OR t.album LIKE ? ESCAPE '\')`)
		args = append(args, p, p, p)
	}
	if f.Artist != "" {
		conds = append(conds, `t.artist LIKE ? ESCAPE '\'`)
		args = append(args, likeFragment(f.Artist))
	}
	if f.Album != "" {
		conds = append(conds, `t.album LIKE ? ESCAPE '\'`)
		args = append(args, likeFragment(f.Album))
	}
	if f.Genre != "" {
		conds = append(conds, `t.genre LIKE ? ESCAPE '\'`)
		args = append(args, likeFragment(f.Genre))
	}
	if f.YearMin > 0 {
		conds = append(conds, "t.year >= ?")
		args = append(args, f.YearMin)
	}
	if f.YearMax > 0 {
		conds = append(conds, "t.year > 0 AND t.year <= ?")
		args = append(args, f.YearMax)
	}
	return strings.Join(conds, " AND "), args
}

func (f TrackFilter) orderBy() (string, []any) {
	switch f.Sort {
	case "year_asc":
		return "t.year, t.artist, t.album, t.title", nil
	case "year_desc":
		return "t.year DESC, t.artist, t.album, t.title", nil
	case "title":
		return "t.title, t.artist", nil
	case "random":
		return "RANDOM()", nil
	}
	if len(f.Words) > 0 {
		phrase := likeFragment(strings.Join(f.Words, " "))
		return `CASE WHEN t.title LIKE ? ESCAPE '\' THEN 0 WHEN t.artist LIKE ? ESCAPE '\' THEN 1 ELSE 2 END, t.title, t.artist`,
			[]any{phrase, phrase}
	}
	return "t.artist, t.album, t.id", nil
}

// libraryColumns is what a query for the assistant's library rows selects from
// the tracks table named t, in the order scanLibraryTrack reads it. The path is
// left out on purpose, and so is the art hash: a row has the accent of the
// cover, for the cards the app shows, and nothing it could fetch the cover by.
var libraryColumns = `t.id, t.title, t.artist, t.album, t.year, t.genre, t.duration, ` + albumIDColumn + ", " + accentOf("t")

func libraryDests(t *models.LibraryTrack) []any {
	return []any{&t.ID, &t.Title, &t.Artist, &t.Album, &t.Year, &t.Genre, &t.Duration, &t.AlbumID, &t.Accent}
}

func scanLibraryTrack(rows *sql.Rows) (models.LibraryTrack, error) {
	var t models.LibraryTrack
	err := rows.Scan(libraryDests(&t)...)
	return t, err
}

// FindTracks returns the tracks that match f, at most f.Limit of them, and how
// many match in all. It never returns a track whose file is missing, and it
// leaves Path empty: the assistant is never told where a file is.
func (db *DB) FindTracks(f TrackFilter) ([]models.LibraryTrack, int, error) {
	limit := f.Limit
	if limit <= 0 {
		limit = defaultFindLimit
	}
	if text := strings.TrimSpace(strings.Join(f.Words, " ")); text != "" && (f.Sort == "" || f.Sort == "relevance") {
		tracks, total, err := db.rankedLibraryTracks(Query{
			Text: text, Artist: f.Artist, Album: f.Album, Genre: f.Genre,
			YearMin: f.YearMin, YearMax: f.YearMax, Limit: limit,
		})
		if errors.Is(err, ErrInvalidQuery) {
			return nil, 0, nil // text that cannot be searched finds nothing
		}
		return tracks, total, err
	}
	where, args := f.where()
	var total int
	if err := db.read.QueryRow("SELECT COUNT(*) FROM tracks t WHERE "+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	if total == 0 {
		return nil, 0, nil
	}
	order, orderArgs := f.orderBy()
	rows, err := db.read.Query(`
		SELECT `+libraryColumns+`
		FROM tracks t WHERE `+where+` ORDER BY `+order+` LIMIT ?`,
		append(append(args, orderArgs...), limit)...)
	if err != nil {
		return nil, 0, err
	}
	tracks, err := collect(rows, scanLibraryTrack)
	return tracks, total, err
}

// FindAlbums returns the albums whose title and artist contain the given
// text (an empty one matches anything), at most limit of them.
func (db *DB) FindAlbums(title, artist string, limit int) ([]models.AlbumGroup, error) {
	conds := []string{"missing_since IS NULL"}
	var args []any
	if title != "" {
		conds = append(conds, `album LIKE ? ESCAPE '\'`)
		args = append(args, likeFragment(title))
	}
	if artist != "" {
		conds = append(conds, `artist LIKE ? ESCAPE '\'`)
		args = append(args, likeFragment(artist))
	}
	rows, err := db.read.Query(`
		SELECT album, artist, COUNT(*), MAX(year), MIN(id) FROM tracks
		WHERE `+strings.Join(conds, " AND ")+`
		GROUP BY album, artist ORDER BY album, artist LIMIT ?`, append(args, max(limit, 1))...)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (models.AlbumGroup, error) {
		var a models.AlbumGroup
		err := r.Scan(&a.Album, &a.Artist, &a.TrackCount, &a.Year, &a.FirstTrackID)
		return a, err
	})
}

// TracksByIDs returns the tracks with these ids, in the order given. Ids that
// do not exist, and tracks whose file is missing, are left out.
func (db *DB) TracksByIDs(ids []int64) ([]models.LibraryTrack, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	args := make([]any, len(ids))
	for i, id := range ids {
		args[i] = id
	}
	rows, err := db.read.Query(`
		SELECT `+libraryColumns+`
		FROM tracks t WHERE t.missing_since IS NULL AND t.id IN (?`+strings.Repeat(",?", len(ids)-1)+`)`, args...)
	if err != nil {
		return nil, err
	}
	found, err := collect(rows, scanLibraryTrack)
	if err != nil {
		return nil, err
	}
	byID := make(map[int64]models.LibraryTrack, len(found))
	for _, t := range found {
		byID[t.ID] = t
	}
	out := make([]models.LibraryTrack, 0, len(found))
	seen := make(map[int64]bool, len(found))
	for _, id := range ids {
		if t, ok := byID[id]; ok && !seen[id] {
			seen[id] = true
			out = append(out, t)
		}
	}
	return out, nil
}

// Facets lists the values of a field and how many tracks have each, the most
// common first. kind is "artist", "decade" or "genre". Tracks with no genre tag
// are not counted under genre.
func (db *DB) Facets(kind string, limit int) ([]models.FacetCount, error) {
	limit = max(limit, 1)
	var query string
	switch kind {
	case "artist":
		query = `SELECT artist, COUNT(*) FROM tracks WHERE missing_since IS NULL
			GROUP BY artist ORDER BY COUNT(*) DESC, artist LIMIT ?`
	case "genre":
		query = `SELECT genre, COUNT(*) FROM tracks WHERE missing_since IS NULL AND genre <> ''
			GROUP BY genre ORDER BY COUNT(*) DESC, genre LIMIT ?`
	case "decade":
		query = `SELECT (year / 10) * 10, COUNT(*) FROM tracks WHERE missing_since IS NULL AND year > 0
			GROUP BY 1 ORDER BY COUNT(*) DESC, 1 LIMIT ?`
	default:
		return nil, fmt.Errorf("facet kind %q is not supported", kind)
	}
	rows, err := db.read.Query(query, limit)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (models.FacetCount, error) {
		var f models.FacetCount
		if kind == "decade" {
			var decade int
			err := r.Scan(&decade, &f.Count)
			f.Name = fmt.Sprintf("%ds", decade)
			return f, err
		}
		err := r.Scan(&f.Name, &f.Count)
		return f, err
	})
}

// LibraryCounts returns how many tracks, artists and albums the library holds.
func (db *DB) LibraryCounts() (tracks, artists, albums int, err error) {
	err = db.read.QueryRow(`
		SELECT COUNT(*), COUNT(DISTINCT artist),
		       (SELECT COUNT(*) FROM (SELECT 1 FROM tracks WHERE missing_since IS NULL GROUP BY album, artist))
		FROM tracks WHERE missing_since IS NULL`).Scan(&tracks, &artists, &albums)
	return
}

// AlbumTracks returns the tracks of the album that track trackID belongs to, at
// most limit of them, in the order they were added. Missing tracks are left
// out, and an id that is not a track gives nothing.
func (db *DB) AlbumTracks(trackID int64, limit int) ([]models.LibraryTrack, error) {
	rows, err := db.read.Query(`
		SELECT `+libraryColumns+`
		FROM tracks t
		JOIN tracks x ON x.id = ? AND x.album = t.album AND x.artist = t.artist
		WHERE t.missing_since IS NULL ORDER BY t.id LIMIT ?`, trackID, max(limit, 1))
	if err != nil {
		return nil, err
	}
	return collect(rows, scanLibraryTrack)
}

// AlbumSize returns how many tracks the album of track trackID holds and the
// latest year among them, counting the same tracks AlbumTracks lists.
func (db *DB) AlbumSize(trackID int64) (count, year int, err error) {
	err = db.read.QueryRow(`
		SELECT COUNT(*), COALESCE(MAX(t.year), 0)
		FROM tracks t
		JOIN tracks x ON x.id = ? AND x.album = t.album AND x.artist = t.artist
		WHERE t.missing_since IS NULL`, trackID).Scan(&count, &year)
	return
}
