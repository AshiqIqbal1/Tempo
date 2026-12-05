package db

import (
	"database/sql"
	"errors"
)

// The queries in this file serve the voice command resolver (package voice).
// It looks names up in two steps: the search index finds the tracks that
// contain what was said (NameMatches), and when that is not enough it reads
// every name once and compares them by sound and by edits (NameRows). A
// snapshot of the names stays valid for as long as NameStamp stays the same.

// NameRow is the part of a track that voice matching compares: its names.
type NameRow struct {
	ID                   int64
	Title, Artist, Album string
}

// maxNameMatches bounds what NameMatches reads. A word that is in more than
// this many tracks narrows nothing, and the resolver then looks at the names
// it has.
const maxNameMatches = 5000

// NameMatches returns at most limit tracks that contain every word of text in
// their title, artist, album or genre, in id order. It is the exact stage of
// the text search (see rank): it forgives case, accents and apostrophes but
// not a typo, and it uses the trigram index. Text with no words, or text that
// cannot be searched, matches nothing.
func (db *DB) NameMatches(text string, limit int) ([]NameRow, error) {
	sp, err := newSpec(Query{Text: text, Limit: 1})
	if errors.Is(err, ErrInvalidQuery) || (err == nil && len(sp.words) == 0) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	query, args := sp.selectSQL("t.id, t.title, t.artist, t.album", true, " ORDER BY t.id LIMIT ?", min(max(limit, 1), maxNameMatches))
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return nil, err
	}
	return collect(rows, scanNameRow)
}

func scanNameRow(rows *sql.Rows) (NameRow, error) {
	var r NameRow
	err := rows.Scan(&r.ID, &r.Title, &r.Artist, &r.Album)
	return r, err
}

// NameRows returns the names of every track whose file is present, in id order.
func (db *DB) NameRows() ([]NameRow, error) {
	rows, err := db.read.Query("SELECT id, title, artist, album FROM tracks WHERE " + notMissing + " ORDER BY id")
	if err != nil {
		return nil, err
	}
	return collect(rows, scanNameRow)
}

// NameStamp says which version of the names the library holds. It changes when
// a track is added, goes missing or comes back, and when a scan reads a file
// again, which moves its modification time. Two equal stamps mean the same
// NameRows.
type NameStamp struct {
	Tracks int64
	MaxID  int64
	// Mtimes is the sum of the modification times in milliseconds.
	Mtimes int64
}

// NameStamp returns the stamp of the library as it is now. It reads the track
// table once, which takes a few milliseconds for a hundred thousand tracks.
func (db *DB) NameStamp() (NameStamp, error) {
	var s NameStamp
	err := db.read.QueryRow(`SELECT COUNT(*), COALESCE(MAX(id), 0), COALESCE(SUM(mtime_ns / 1000000), 0)
		FROM tracks WHERE `+notMissing).Scan(&s.Tracks, &s.MaxID, &s.Mtimes)
	return s, err
}

// PlaylistName is a playlist a user can see, with whether they own it. A
// shared system playlist is visible to everyone and owned by no one, so only an
// administrator may change it.
type PlaylistName struct {
	ID     int64
	Name   string
	Owned  bool
	Tracks int // the tracks whose file is present
}

// PlaylistNames lists the playlists a user can see, their own and the shared
// ones, in name order. It never lists another user's playlist.
func (db *DB) PlaylistNames(userID int64) ([]PlaylistName, error) {
	rows, err := db.read.Query(`
		SELECT p.id, p.name, p.owner_id = ?, COUNT(t.id)
		FROM playlists p
		LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
		LEFT JOIN tracks t ON t.id = pt.track_id AND t.`+notMissing+`
		WHERE (p.owner_id = ? OR p.kind = 'system') AND `+notSmart+`
		GROUP BY p.id
		ORDER BY p.name, p.id`, userID, userID)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (PlaylistName, error) {
		var p PlaylistName
		var owned sql.NullBool
		err := r.Scan(&p.ID, &p.Name, &owned, &p.Tracks)
		p.Owned = owned.Valid && owned.Bool
		return p, err
	})
}
