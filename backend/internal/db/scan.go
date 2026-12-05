package db

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

// ScanEntry is what the database knows about the file at one path: the row's
// id, the size and modification time the file had when it was last read, and
// whether a scan has marked the track missing.
type ScanEntry struct {
	ID      int64
	Size    int64
	MtimeNs int64
	Missing bool
}

// ScanIndex returns every stored track by path, including missing ones. A scan
// loads it once and compares it with the files it walks, so an unchanged file
// costs no query.
func (db *DB) ScanIndex(ctx context.Context) (map[string]ScanEntry, error) {
	rows, err := db.read.QueryContext(ctx, "SELECT path, id, size, mtime_ns, missing_since IS NOT NULL FROM tracks")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	index := map[string]ScanEntry{}
	for rows.Next() {
		var path string
		var e ScanEntry
		if err := rows.Scan(&path, &e.ID, &e.Size, &e.MtimeNs, &e.Missing); err != nil {
			return nil, err
		}
		index[path] = e
	}
	return index, rows.Err()
}

// UpsertTracks stores tracks in one transaction and returns their ids in the
// same order. A path that is already stored keeps its row and id and takes the
// new tags (genre included), duration, size, mtime and cover, and a track that was missing is
// restored. A track whose file has no cover loses the cover it had. A track
// whose row is new joins the playlists named in Playlists (created if missing).
// A stored track never rejoins or leaves one, because people add tracks to
// those playlists and remove them by hand.
// Canceling ctx rolls the whole batch back.
func (db *DB) UpsertTracks(ctx context.Context, tracks []NewTrack, scannedAt time.Time) ([]int64, error) {
	ids := make([]int64, len(tracks))
	err := db.inTxCtx(ctx, func(tx *sql.Tx) error {
		playlists := map[string]int64{}
		for i, t := range tracks {
			if err := ctx.Err(); err != nil {
				return err
			}
			// Look the path up first. INSERT ... ON CONFLICT DO UPDATE would
			// give the same row, but it burns an id from the AUTOINCREMENT
			// sequence on every update.
			var id int64
			err := tx.QueryRowContext(ctx, "SELECT id FROM tracks WHERE path = ?", t.Path).Scan(&id)
			switch {
			case err == nil:
				if _, err := tx.ExecContext(ctx, `
					UPDATE tracks SET
						title = ?, artist = ?, album = ?, year = ?, genre = ?, duration = ?,
						size = ?, mtime_ns = ?, scanned_at = ?, missing_since = NULL
					WHERE id = ?
				`, t.Title, t.Artist, t.Album, t.Year, t.Genre, t.Duration, t.Size, t.MtimeNs, scannedAt.Unix(), id); err != nil {
					return err
				}
			case errors.Is(err, sql.ErrNoRows):
				if err := tx.QueryRowContext(ctx, `
					INSERT INTO tracks (title, artist, album, path, year, genre, duration, size, mtime_ns, scanned_at)
					VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
					RETURNING id
				`, t.Title, t.Artist, t.Album, t.Path, t.Year, t.Genre, t.Duration, t.Size, t.MtimeNs, scannedAt.Unix()).Scan(&id); err != nil {
					return err
				}
			default:
				return err
			}
			ids[i] = id
			existed := err == nil

			if t.Art != nil {
				if _, err := tx.ExecContext(ctx, `
					INSERT INTO art (track_id, data, thumbnail) VALUES (?, ?, ?)
					ON CONFLICT (track_id) DO UPDATE SET data = excluded.data, thumbnail = excluded.thumbnail
				`, id, t.Art, t.Thumbnail); err != nil {
					return err
				}
			} else if _, err := tx.ExecContext(ctx, "DELETE FROM art WHERE track_id = ?", id); err != nil {
				return err
			}

			if existed {
				continue
			}
			for _, name := range t.Playlists {
				playlistID, ok := playlists[name]
				if !ok {
					var err error
					if playlistID, err = ensurePlaylist(tx, name); err != nil {
						return err
					}
					playlists[name] = playlistID
				}
				if err := appendToPlaylist(tx, playlistID, id); err != nil {
					return err
				}
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return ids, nil
}

// idsPerStatement keeps an IN list well below SQLite's limit on variables.
const idsPerStatement = 500

// MarkMissing marks the tracks with these ids as missing since at, in one
// transaction. Tracks already missing keep their original time.
func (db *DB) MarkMissing(ctx context.Context, ids []int64, at time.Time) error {
	return db.updateByID(ctx, ids, "UPDATE tracks SET missing_since = ? WHERE missing_since IS NULL AND id IN ", at.Unix())
}

// RestoreTracks clears the missing mark of the tracks with these ids. It is for
// a file that returned exactly as it was, so there is nothing to read again.
func (db *DB) RestoreTracks(ctx context.Context, ids []int64) error {
	return db.updateByID(ctx, ids, "UPDATE tracks SET missing_since = NULL WHERE missing_since IS NOT NULL AND id IN ")
}

// updateByID runs prefix followed by an IN list of ids, in chunks, all in one
// transaction. args come before the ids.
func (db *DB) updateByID(ctx context.Context, ids []int64, prefix string, args ...any) error {
	if len(ids) == 0 {
		return nil
	}
	return db.inTxCtx(ctx, func(tx *sql.Tx) error {
		for len(ids) > 0 {
			n := min(len(ids), idsPerStatement)
			chunkArgs := append([]any(nil), args...)
			for _, id := range ids[:n] {
				chunkArgs = append(chunkArgs, id)
			}
			list := "(?" + strings.Repeat(",?", n-1) + ")"
			if _, err := tx.ExecContext(ctx, prefix+list, chunkArgs...); err != nil {
				return err
			}
			ids = ids[n:]
		}
		return nil
	})
}
