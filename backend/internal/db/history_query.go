package db

import (
	"cmp"
	"database/sql"
	"fmt"
	"slices"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// HistoryRow is one line of a user's listening history. For a ranking of tracks
// and for recent plays it names a Track; for a ranking of artists it names an
// Artist. Plays counts the plays it stands for (1 for a recent play) and
// LastPlayed is the start of the latest of them.
type HistoryRow struct {
	Track      *models.LibraryTrack
	Artist     string
	Plays      int
	LastPlayed time.Time
}

// ListeningHistory reads one user's plays from since on (the zero time reads
// them all), at most limit rows. by is "tracks" (most played first), "artists"
// (lead artists, most played first) or "recent" (newest plays first, one row each). Only that
// user's plays are read, tracks that a scan marked missing are left out, and
// every recorded play counts.
func (db *DB) ListeningHistory(userID int64, by string, since time.Time, limit int) ([]HistoryRow, error) {
	limit = max(limit, 1)
	var cut int64
	if !since.IsZero() {
		cut = since.Unix()
	}
	trackCols := libraryColumns
	const from = ` FROM play_events p JOIN tracks t ON t.id = p.track_id
		WHERE p.user_id = ? AND p.started_at >= ? AND t.missing_since IS NULL`

	var query string
	switch by {
	case "tracks":
		query = `SELECT ` + trackCols + `, COUNT(*), MAX(p.started_at)` + from + `
			GROUP BY t.id ORDER BY COUNT(*) DESC, MAX(p.started_at) DESC, t.id LIMIT ?`
	case "artists":
		return db.artistHistory(`SELECT t.artist, COUNT(*), MAX(p.started_at)`+from+` GROUP BY t.artist`, userID, cut, limit)
	case "recent":
		query = `SELECT ` + trackCols + `, 1, p.started_at` + from + `
			ORDER BY p.started_at DESC, p.id DESC LIMIT ?`
	default:
		return nil, fmt.Errorf("history ranking %q is not supported", by)
	}
	rows, err := db.read.Query(query, userID, cut, limit)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (HistoryRow, error) {
		var h HistoryRow
		var last int64
		var t models.LibraryTrack
		err := r.Scan(append(libraryDests(&t), &h.Plays, &last)...)
		h.Track = &t
		h.LastPlayed = time.Unix(last, 0).UTC()
		return h, err
	})
}

// artistHistory ranks the lead artists (see PrimaryArtist) of a user's plays,
// so "A / B" and "A feat. C" count for A as they do in the artist list.
func (db *DB) artistHistory(query string, userID, cut int64, limit int) ([]HistoryRow, error) {
	rows, err := db.read.Query(query, userID, cut)
	if err != nil {
		return nil, err
	}
	type tally struct {
		tag   string
		plays int
		last  int64
	}
	tags, err := collect(rows, func(r *sql.Rows) (tally, error) {
		var t tally
		return t, r.Scan(&t.tag, &t.plays, &t.last)
	})
	if err != nil {
		return nil, err
	}
	byArtist := map[string]tally{}
	for _, t := range tags {
		name := PrimaryArtist(t.tag)
		cur := byArtist[name]
		byArtist[name] = tally{name, cur.plays + t.plays, max(cur.last, t.last)}
	}
	out := make([]HistoryRow, 0, len(byArtist))
	for name, t := range byArtist {
		out = append(out, HistoryRow{Artist: name, Plays: t.plays, LastPlayed: time.Unix(t.last, 0).UTC()})
	}
	slices.SortFunc(out, func(a, b HistoryRow) int {
		return cmp.Or(cmp.Compare(b.Plays, a.Plays), b.LastPlayed.Compare(a.LastPlayed), cmp.Compare(a.Artist, b.Artist))
	})
	return out[:min(len(out), limit)], nil
}
