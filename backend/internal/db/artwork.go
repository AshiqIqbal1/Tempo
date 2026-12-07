package db

import (
	"context"
	"database/sql"
	"fmt"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	sqlite3 "modernc.org/sqlite/lib"
)

// Covers are stored once, in the artwork table, under the SHA-256 of the full
// image (see artwork.Hash). A track points at its cover with tracks.art_hash,
// so the ten tracks of an album share one row.

func (t NewTrack) hasArt() bool { return len(t.Art) > 0 || t.ArtRef != "" }

// storeArt sets the cover of a track from t, in the transaction that stores
// the track. A track with Art points at that image, which is stored first
// unless a row with its hash exists already. A track with only ArtRef points
// at an image that is already stored and fails if it is not. A track with
// neither has no cover, whatever it had before.
func storeArt(ctx context.Context, tx *sql.Tx, trackID int64, t NewTrack) error {
	var hash any // nil stores NULL
	switch {
	case len(t.Art) > 0:
		h := artwork.Hash(t.Art)
		var known bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM artwork WHERE hash = ?)", h).Scan(&known); err != nil {
			return err
		}
		if !known {
			info := artwork.Describe(t.Art)
			// A cover with no accent is stored as '' and not NULL, which
			// would mean that nobody has looked yet (see BackfillAccents).
			accent := t.ArtAccent
			if accent == "" {
				accent, _ = artwork.CoverAccent(t.Art, t.Thumbnail)
			}
			if _, err := tx.ExecContext(ctx, `
				INSERT INTO artwork (hash, mime, width, height, full, thumb, accent)
				VALUES (?, ?, ?, ?, ?, COALESCE(?, x''), ?)
			`, h, info.MIME, info.Width, info.Height, t.Art, t.Thumbnail, accent); err != nil {
				return err
			}
		}
		hash = h
	case t.ArtRef != "":
		hash = t.ArtRef
	}
	_, err := tx.ExecContext(ctx, "UPDATE tracks SET art_hash = ? WHERE id = ?", hash, trackID)
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_FOREIGNKEY {
		return fmt.Errorf("track %d refers to artwork %v that is not stored", trackID, hash)
	}
	return err
}

// GetTrackArtwork returns the cover of a track, full size or its thumbnail. It
// returns sql.ErrNoRows if the track does not exist, is missing, has no cover,
// or has no thumbnail.
func (db *DB) GetTrackArtwork(trackID int64, size models.ArtSize) (models.Artwork, error) {
	return db.queryArtwork(`
		SELECT a.hash, a.mime, a.width, a.height, a.`+artColumn(size)+`
		FROM tracks t JOIN artwork a ON a.hash = t.art_hash
		WHERE t.id = ? AND t.`+notMissing, trackID)
}

// GetArtwork returns the stored image with this hash, full size or its
// thumbnail, whether or not any visible track uses it. It returns
// sql.ErrNoRows if there is none, or no thumbnail could be made for it.
func (db *DB) GetArtwork(hash string, size models.ArtSize) (models.Artwork, error) {
	return db.queryArtwork(`
		SELECT hash, mime, width, height, `+artColumn(size)+` FROM artwork WHERE hash = ?`, hash)
}

func artColumn(size models.ArtSize) string {
	if size == models.ArtThumb {
		return "thumb"
	}
	return "full"
}

func (db *DB) queryArtwork(query string, arg any) (models.Artwork, error) {
	var a models.Artwork
	if err := db.read.QueryRow(query, arg).Scan(&a.Hash, &a.MIME, &a.Width, &a.Height, &a.Data); err != nil {
		return models.Artwork{}, err
	}
	if len(a.Data) == 0 {
		return models.Artwork{}, sql.ErrNoRows
	}
	return a, nil
}

// ArtworkHashes returns the hash of every stored image. A scan loads it once,
// so it can tell a cover it has seen from a new one without a query per file.
func (db *DB) ArtworkHashes(ctx context.Context) (map[string]struct{}, error) {
	rows, err := db.read.QueryContext(ctx, "SELECT hash FROM artwork")
	if err != nil {
		return nil, err
	}
	hashes, err := collect(rows, func(rows *sql.Rows) (string, error) {
		var h string
		return h, rows.Scan(&h)
	})
	if err != nil {
		return nil, err
	}
	set := make(map[string]struct{}, len(hashes))
	for _, h := range hashes {
		set[h] = struct{}{}
	}
	return set, nil
}

// PruneArtwork deletes the images no track points at, which is what is left
// when a file's cover changes or goes away, and returns how many it deleted. A
// track that is marked missing still holds its cover, so it comes back with it.
// Call it only when no scan is writing: a scan may have decided not to send an
// image's bytes because the image was stored when it looked.
func (db *DB) PruneArtwork(ctx context.Context) (int, error) {
	res, err := db.write.ExecContext(ctx, `
		DELETE FROM artwork WHERE hash NOT IN (SELECT art_hash FROM tracks WHERE art_hash IS NOT NULL)`)
	if err != nil {
		return 0, err
	}
	n, err := res.RowsAffected()
	return int(n), err
}
