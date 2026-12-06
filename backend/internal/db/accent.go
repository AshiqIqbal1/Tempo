package db

import (
	"context"
	"database/sql"
	"errors"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
)

// accentBatch is how many covers BackfillAccents looks for at a time. The
// number only sets how often it asks for more work; a cover is one write of its
// own, so a batch never holds the write connection.
const accentBatch = 50

// BackfillAccents works out the accent of every stored cover that has none yet
// (artwork.accent is NULL), which is every cover that was stored before
// migration 12, and returns how many covers it looked at. It is meant to run
// once in the background after the server starts: the migration itself leaves
// the covers alone, so that starting a large library does not wait for the
// decoding of every thumbnail.
//
// The accent comes from the thumbnail when that decodes and from the full cover
// otherwise (see artwork.CoverAccent), the same as for a cover that a scan
// stores now. A cover with no accent, or that is not an image, is stored as an
// empty string, which is done, so the next run does not look at it again. A
// cover that a scan stores while this runs already has its accent and is not
// touched.
//
// Each cover is written on its own, so a scan or a request that writes waits at
// most for one cover. Canceling ctx stops it between two covers and returns the
// error of ctx with the count so far; the covers that are done stay done, and a
// later run takes up the rest.
func (db *DB) BackfillAccents(ctx context.Context) (int, error) {
	return db.backfillAccents(ctx, accentBatch, nil)
}

// backfillAccents is BackfillAccents with its batch size, and a function to
// call after each batch, for tests.
func (db *DB) backfillAccents(ctx context.Context, batch int, afterBatch func()) (int, error) {
	done := 0
	last := ""
	for {
		if err := ctx.Err(); err != nil {
			return done, err
		}
		// The index on (hash, accent) answers this without reading any cover.
		rows, err := db.read.QueryContext(ctx,
			"SELECT hash FROM artwork WHERE accent IS NULL AND hash > ? ORDER BY hash LIMIT ?", last, batch)
		if err != nil {
			return done, err
		}
		hashes, err := collect(rows, func(rows *sql.Rows) (string, error) {
			var h string
			return h, rows.Scan(&h)
		})
		if err != nil {
			return done, err
		}
		if len(hashes) == 0 {
			return done, nil
		}
		for _, hash := range hashes {
			if err := ctx.Err(); err != nil {
				return done, err
			}
			accent, err := db.coverAccent(ctx, hash)
			if err != nil {
				return done, err
			}
			// Only a cover that is still waiting is written, so an accent that
			// a scan stored in the meantime stays, and so does the one of a
			// cover that was pruned: there is no row to update.
			if _, err := db.write.ExecContext(ctx,
				"UPDATE artwork SET accent = ? WHERE hash = ? AND accent IS NULL", accent, hash); err != nil {
				return done, err
			}
			done++
		}
		last = hashes[len(hashes)-1]
		if afterBatch != nil {
			afterBatch()
		}
	}
}

// coverAccent reads the accent of a stored cover: "" when it has none. It reads
// the thumbnail, and the cover only when the thumbnail does not decode, so most
// covers cost a thumbnail's worth of memory and decoding.
func (db *DB) coverAccent(ctx context.Context, hash string) (string, error) {
	var thumb []byte
	err := db.read.QueryRowContext(ctx, "SELECT thumb FROM artwork WHERE hash = ?", hash).Scan(&thumb)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil // pruned since the list was read
	}
	if err != nil {
		return "", err
	}
	if accent, decoded := artwork.ThumbAccent(thumb); decoded {
		return accent, nil
	}
	var full []byte
	if err := db.read.QueryRowContext(ctx, "SELECT full FROM artwork WHERE hash = ?", hash).Scan(&full); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return "", err
	}
	accent, _ := artwork.Accent(full)
	return accent, nil
}
