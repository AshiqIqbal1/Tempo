package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"net/url"
	"path/filepath"
	"runtime"
	"sort"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"modernc.org/sqlite"
	sqlite3 "modernc.org/sqlite/lib"
)

// ErrPlaylistExists is returned by CreatePlaylist when the name is taken.
var ErrPlaylistExists = errors.New("playlist already exists")

// DB is the Tempo database. Every write goes through one connection, so
// writes never contend with each other. Reads use a separate pool and, in WAL
// mode, never wait for a write, so a running scan does not fail API requests.
type DB struct {
	write *sql.DB
	read  *sql.DB
}

const busyTimeout = "busy_timeout(5000)"

func dsn(path string, params url.Values) string {
	return (&url.URL{Scheme: "file", Path: path, RawQuery: params.Encode()}).String()
}

// writerDSN opens the single write connection. Transactions begin with
// BEGIN IMMEDIATE so they take the write lock up front instead of failing
// with SQLITE_BUSY when they upgrade from a read.
func writerDSN(path string) string {
	return dsn(path, url.Values{
		"_pragma": {busyTimeout, "foreign_keys(1)", "synchronous(NORMAL)"},
		"_txlock": {"immediate"},
	})
}

func readerDSN(path string) string {
	return dsn(path, url.Values{"_pragma": {busyTimeout, "query_only(1)"}})
}

// New opens the database at path, creating it if needed, and brings its
// schema up to date (see migrate). It switches the database to WAL mode.
func New(path string) (*DB, error) {
	abs, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	if fstype, err := filesystemType(filepath.Dir(abs)); err == nil && isNetworkFS(fstype) {
		log.Print(networkFSWarning(abs, fstype))
	}

	write, err := sql.Open("sqlite", writerDSN(abs))
	if err != nil {
		return nil, err
	}
	write.SetMaxOpenConns(1)
	write.SetMaxIdleConns(1)
	if err := prepare(context.Background(), write, abs); err != nil {
		write.Close()
		return nil, err
	}

	read, err := sql.Open("sqlite", readerDSN(abs))
	if err != nil {
		write.Close()
		return nil, err
	}
	readers := max(4, runtime.NumCPU())
	read.SetMaxOpenConns(readers)
	read.SetMaxIdleConns(readers)
	if err := read.Ping(); err != nil {
		read.Close()
		write.Close()
		return nil, err
	}
	return &DB{write: write, read: read}, nil
}

// prepare migrates the schema and only then enables WAL, so a failed backup
// or migration leaves the original file exactly as it was.
func prepare(ctx context.Context, write *sql.DB, path string) error {
	conn, err := write.Conn(ctx)
	if err != nil {
		return fmt.Errorf("opening database %s: %w", path, err)
	}
	defer conn.Close()

	// The migration may run in rollback-journal mode, where only FULL
	// guarantees durability across a power cut.
	if _, err := conn.ExecContext(ctx, "PRAGMA synchronous = FULL"); err != nil {
		return fmt.Errorf("opening database %s: %w", path, err)
	}
	if err := migrate(ctx, conn, path, migrations); err != nil {
		return err
	}

	var mode string
	if err := conn.QueryRowContext(ctx, "PRAGMA journal_mode = WAL").Scan(&mode); err != nil {
		return fmt.Errorf("enabling WAL on %s: %w", path, err)
	}
	if mode != "wal" {
		log.Printf("WARNING: could not enable WAL on %s (journal mode is %q); API requests may fail while a scan runs. Keep the database on a local disk.", path, mode)
	}
	_, err = conn.ExecContext(ctx, "PRAGMA synchronous = NORMAL")
	return err
}

// Close closes both connection pools.
func (db *DB) Close() error {
	return errors.Join(db.read.Close(), db.write.Close())
}

func (db *DB) inTx(fn func(tx *sql.Tx) error) error {
	tx, err := db.write.Begin()
	if err != nil {
		return err
	}
	if err := fn(tx); err != nil {
		_ = tx.Rollback()
		return err
	}
	return tx.Commit()
}

func sqliteCode(err error) int {
	var e *sqlite.Error
	if errors.As(err, &e) {
		return e.Code()
	}
	return 0
}

// collect reads every row with scan and reports an error that ends the
// iteration early, so a partial result is never returned as a success.
func collect[T any](rows *sql.Rows, scan func(*sql.Rows) (T, error)) ([]T, error) {
	defer rows.Close()
	var out []T
	for rows.Next() {
		v, err := scan(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func scanTrack(rows *sql.Rows) (models.Track, error) {
	var t models.Track
	err := rows.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.Path, &t.Year, &t.Duration)
	return t, err
}

func (db *DB) queryTracks(query string, args ...any) ([]models.Track, error) {
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return nil, err
	}
	return collect(rows, scanTrack)
}

// NewTrack is a track to store together with its cover art (Art is nil if it
// has none) and the names of the playlists it joins.
type NewTrack struct {
	models.Track
	Art, Thumbnail []byte
	Playlists      []string
}

// HasTrack reports whether a track with this path is stored.
func (db *DB) HasTrack(path string) (bool, error) {
	var stored bool
	err := db.read.QueryRow("SELECT EXISTS (SELECT 1 FROM tracks WHERE path = ?)", path).Scan(&stored)
	return stored, err
}

// InsertTrack stores t unless a track with the same path already exists. The
// track, its art and its entries in t.Playlists (created if missing) are
// written in one transaction, so a track is never stored without them. It
// returns the id of the track stored at that path and whether this call
// created it.
func (db *DB) InsertTrack(t NewTrack) (id int64, created bool, err error) {
	err = db.inTx(func(tx *sql.Tx) error {
		switch err := tx.QueryRow("SELECT id FROM tracks WHERE path = ?", t.Path).Scan(&id); {
		case err == nil:
			return nil // already stored
		case !errors.Is(err, sql.ErrNoRows):
			return err
		}
		if err := tx.QueryRow(`
			INSERT INTO tracks (title, artist, album, path, year, duration)
			VALUES (?, ?, ?, ?, ?, ?)
			RETURNING id
		`, t.Title, t.Artist, t.Album, t.Path, t.Year, t.Duration).Scan(&id); err != nil {
			return err
		}
		if t.Art != nil {
			if _, err := tx.Exec(`
				INSERT OR IGNORE INTO art (track_id, data, thumbnail)
				VALUES (?, ?, ?)
			`, id, t.Art, t.Thumbnail); err != nil {
				return err
			}
		}
		for _, name := range t.Playlists {
			playlistID, err := ensurePlaylist(tx, name)
			if err != nil {
				return err
			}
			if err := appendToPlaylist(tx, playlistID, id); err != nil {
				return err
			}
		}
		created = true
		return nil
	})
	if err != nil {
		return 0, false, err
	}
	return id, created, nil
}

func (db *DB) GetTracks(limit int, offset int) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks
		ORDER BY id
		LIMIT ? OFFSET ?
	`, limit, offset)
}

func (db *DB) GetRandomTracks(limit int) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks
		ORDER BY RANDOM()
		LIMIT ?
	`, limit)
}

func (db *DB) SearchTracks(query string, limit int) ([]models.Track, error) {
	q := "%" + escapeLike(query) + "%"
	prefix := escapeLike(query) + "%"
	return db.queryTracks(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks
		WHERE title LIKE ? ESCAPE '\' OR artist LIKE ? ESCAPE '\' OR album LIKE ? ESCAPE '\'
		ORDER BY
			CASE WHEN title LIKE ? ESCAPE '\' THEN 0
			     WHEN artist LIKE ? ESCAPE '\' THEN 1
			     ELSE 2 END,
			title
		LIMIT ?
	`, q, q, q, prefix, prefix, limit)
}

func (db *DB) GetTrack(id int64) (*models.Track, error) {
	var track models.Track
	err := db.read.QueryRow(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks
		WHERE id = ?
	`, id).Scan(&track.ID, &track.Title, &track.Artist, &track.Album, &track.Path, &track.Year, &track.Duration)
	if err != nil {
		return nil, err
	}
	return &track, nil
}

func (db *DB) GetArt(trackID int64) ([]byte, error) {
	var data []byte
	err := db.read.QueryRow("SELECT data FROM art WHERE track_id = ?", trackID).Scan(&data)
	if err != nil {
		return nil, err
	}
	return data, nil
}

func (db *DB) GetThumbnail(trackID int64) ([]byte, error) {
	var thumbnail []byte
	err := db.read.QueryRow("SELECT thumbnail FROM art WHERE track_id = ?", trackID).Scan(&thumbnail)
	if err != nil {
		return nil, err
	}
	return thumbnail, nil
}

// CreatePlaylist creates a playlist and returns its id. It returns
// ErrPlaylistExists if a playlist with that exact name exists.
func (db *DB) CreatePlaylist(name string) (int64, error) {
	var id int64
	err := db.write.QueryRow("INSERT INTO playlists (name) VALUES (?) RETURNING id", name).Scan(&id)
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_UNIQUE {
		return 0, ErrPlaylistExists
	}
	if err != nil {
		return 0, err
	}
	return id, nil
}

// ensurePlaylist returns the id of the playlist with that name, creating it
// if it does not exist.
func ensurePlaylist(tx *sql.Tx, name string) (int64, error) {
	var id int64
	err := tx.QueryRow("SELECT id FROM playlists WHERE name = ?", name).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		err = tx.QueryRow("INSERT INTO playlists (name) VALUES (?) RETURNING id", name).Scan(&id)
	}
	return id, err
}

func (db *DB) GetPlaylists() ([]models.Playlist, error) {
	rows, err := db.read.Query(`
		SELECT p.id, p.name, COUNT(pt.track_id) as track_count
		FROM playlists p
		LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
		GROUP BY p.id
		ORDER BY p.name
	`)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(rows *sql.Rows) (models.Playlist, error) {
		var p models.Playlist
		err := rows.Scan(&p.ID, &p.Name, &p.TrackCount)
		return p, err
	})
}

func (db *DB) GetPlaylistTracks(playlistID int64, limit, offset int) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT t.id, t.title, t.artist, t.album, t.path, t.year, t.duration
		FROM tracks t
		JOIN playlist_tracks pt ON t.id = pt.track_id
		WHERE pt.playlist_id = ?
		ORDER BY pt.position
		LIMIT ? OFFSET ?
	`, playlistID, limit, offset)
}

// AddTrackToPlaylist appends a track to a playlist. Adding a track that is
// already in the playlist does nothing. It returns an error wrapping
// sql.ErrNoRows if the playlist or the track does not exist.
func (db *DB) AddTrackToPlaylist(playlistID, trackID int64) error {
	return db.inTx(func(tx *sql.Tx) error {
		return appendToPlaylist(tx, playlistID, trackID)
	})
}

func appendToPlaylist(tx *sql.Tx, playlistID, trackID int64) error {
	var next int64
	if err := tx.QueryRow(
		"SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_tracks WHERE playlist_id = ?", playlistID,
	).Scan(&next); err != nil {
		return err
	}
	_, err := tx.Exec(`
		INSERT INTO playlist_tracks (playlist_id, track_id, position)
		VALUES (?, ?, ?)
		ON CONFLICT (playlist_id, track_id) DO NOTHING
	`, playlistID, trackID, next)
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_FOREIGNKEY {
		return fmt.Errorf("adding track %d to playlist %d: %w", trackID, playlistID, sql.ErrNoRows)
	}
	return err
}

func (db *DB) RemoveTrackFromPlaylist(playlistID, trackID int64) error {
	_, err := db.write.Exec("DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?", playlistID, trackID)
	return err
}

// DeletePlaylist deletes a playlist; its entries go with it (ON DELETE CASCADE).
func (db *DB) DeletePlaylist(playlistID int64) error {
	_, err := db.write.Exec("DELETE FROM playlists WHERE id = ?", playlistID)
	return err
}

func (db *DB) GetArtists() ([]models.ArtistGroup, error) {
	rows, err := db.read.Query("SELECT artist, COUNT(*) FROM tracks GROUP BY artist")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	counts := map[string]int{}
	for rows.Next() {
		var tag string
		var n int
		if err := rows.Scan(&tag, &n); err != nil {
			return nil, err
		}
		counts[PrimaryArtist(tag)] += n
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	var artists []models.ArtistGroup
	for name, n := range counts {
		if n >= 5 {
			artists = append(artists, models.ArtistGroup{Artist: name, TrackCount: n})
		}
	}
	sort.Slice(artists, func(i, j int) bool { return artists[i].Artist < artists[j].Artist })
	return artists, nil
}

func (db *DB) GetAlbums() ([]models.AlbumGroup, error) {
	rows, err := db.read.Query(`
		SELECT album, artist, COUNT(*) as track_count, MAX(year) as year, MIN(id) as first_track_id
		FROM tracks
		GROUP BY album, artist
		ORDER BY album
	`)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(rows *sql.Rows) (models.AlbumGroup, error) {
		var a models.AlbumGroup
		err := rows.Scan(&a.Album, &a.Artist, &a.TrackCount, &a.Year, &a.FirstTrackID)
		return a, err
	})
}

func (db *DB) GetTracksByArtist(artist string) ([]models.Track, error) {
	tagRows, err := db.read.Query("SELECT DISTINCT artist FROM tracks")
	if err != nil {
		return nil, err
	}
	var tags []any
	for tagRows.Next() {
		var tag string
		if err := tagRows.Scan(&tag); err != nil {
			tagRows.Close()
			return nil, err
		}
		if PrimaryArtist(tag) == artist {
			tags = append(tags, tag)
		}
	}
	tagRows.Close()
	if err := tagRows.Err(); err != nil {
		return nil, err
	}
	var tracks []models.Track
	if len(tags) == 0 {
		return tracks, nil
	}
	rows, err := db.read.Query(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks WHERE artist IN (?`+strings.Repeat(",?", len(tags)-1)+`) ORDER BY album, title
	`, tags...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var t models.Track
		if err := rows.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.Path, &t.Year, &t.Duration); err != nil {
			return nil, err
		}
		tracks = append(tracks, t)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return tracks, nil
}

func (db *DB) GetTracksByAlbum(album, artist string) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT id, title, artist, album, path, year, duration
		FROM tracks WHERE album = ? AND artist = ? ORDER BY id
	`, album, artist)
}

func (db *DB) GetPlaylistByName(name string) (*models.Playlist, error) {
	var p models.Playlist
	err := db.read.QueryRow(`
		SELECT p.id, p.name, COUNT(pt.track_id)
		FROM playlists p
		LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
		WHERE p.name = ?
		GROUP BY p.id
	`, name).Scan(&p.ID, &p.Name, &p.TrackCount)
	if err != nil {
		return nil, err
	}
	return &p, nil
}

// escapeLike escapes LIKE wildcards so user text matches literally; use it
// with ESCAPE '\'.
func escapeLike(s string) string {
	return likeEscaper.Replace(s)
}

var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

func (db *DB) PlaylistExists(id int64) (bool, error) {
	var exists bool
	err := db.read.QueryRow("SELECT EXISTS(SELECT 1 FROM playlists WHERE id = ?)", id).Scan(&exists)
	return exists, err
}

func (db *DB) TrackExists(id int64) (bool, error) {
	var exists bool
	err := db.read.QueryRow("SELECT EXISTS(SELECT 1 FROM tracks WHERE id = ?)", id).Scan(&exists)
	return exists, err
}
