package db

import (
	"database/sql"
	"fmt"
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
// (most played first) or "recent" (newest plays first, one row each). Only that
// user's plays are read, tracks that a scan marked missing are left out, and
// every recorded play counts.
func (db *DB) ListeningHistory(userID int64, by string, since time.Time, limit int) ([]HistoryRow, error) {
	limit = max(limit, 1)
	var cut int64
	if !since.IsZero() {
		cut = since.Unix()
	}
	const trackCols = `t.id, t.title, t.artist, t.album, t.year, t.genre, t.duration, ` + albumIDColumn
	const from = ` FROM play_events p JOIN tracks t ON t.id = p.track_id
		WHERE p.user_id = ? AND p.started_at >= ? AND t.missing_since IS NULL`

	var query string
	switch by {
	case "tracks":
		query = `SELECT ` + trackCols + `, COUNT(*), MAX(p.started_at)` + from + `
			GROUP BY t.id ORDER BY COUNT(*) DESC, MAX(p.started_at) DESC, t.id LIMIT ?`
	case "artists":
		query = `SELECT t.artist, COUNT(*), MAX(p.started_at)` + from + `
			GROUP BY t.artist ORDER BY COUNT(*) DESC, MAX(p.started_at) DESC, t.artist LIMIT ?`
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
		var err error
		if by == "artists" {
			err = r.Scan(&h.Artist, &h.Plays, &last)
		} else {
			var t models.LibraryTrack
			err = r.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.Year, &t.Genre, &t.Duration, &t.AlbumID, &h.Plays, &last)
			h.Track = &t
		}
		h.LastPlayed = time.Unix(last, 0).UTC()
		return h, err
	})
}
