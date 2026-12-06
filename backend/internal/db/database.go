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
	"time"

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
	return db.inTxCtx(context.Background(), fn)
}

// inTxCtx runs fn in one write transaction. Canceling ctx rolls it back.
func (db *DB) inTxCtx(ctx context.Context, fn func(tx *sql.Tx) error) error {
	tx, err := db.write.BeginTx(ctx, nil)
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

// trackColumns is what a track query selects, in the order scanTrack reads it.
// trackColumnsOf is the same for a query that names the tracks table by alias.
//
// The last column is the accent of the track's cover, looked up by the track's
// art_hash (see accentIndexed).
const trackColumns = "id, title, artist, album, path, year, genre, duration, COALESCE(art_hash, ''), " +
	"COALESCE((SELECT ak.accent FROM artwork ak " + accentIndexed + " WHERE ak.hash = art_hash), '')"

func trackColumnsOf(alias string) string {
	return alias + ".id, " + alias + ".title, " + alias + ".artist, " + alias + ".album, " +
		alias + ".path, " + alias + ".year, " + alias + ".genre, " + alias + ".duration, COALESCE(" + alias + ".art_hash, ''), " +
		accentOf(alias)
}

// accentIndexed makes a lookup of a cover's accent use idx_artwork_accent, which
// holds the accent beside the hash, so it never reads the row of the cover
// itself. SQLite would pick the primary key index of the hash instead, and
// that lookup reads the row, in which the accent follows the cover and its
// thumbnail, so it walks every page of both to get to it: on 5,000 tracks with
// covers of 300 KB that is 570 ms against 5 ms. The index is made by migration
// 12, which runs before any query does.
const accentIndexed = "INDEXED BY idx_artwork_accent"

// accentOf is the SQL for the accent of the cover of the track that the table
// alias stands for, or an empty string when it has none.
func accentOf(alias string) string {
	return "COALESCE((SELECT ak.accent FROM artwork ak " + accentIndexed + " WHERE ak.hash = " + alias + ".art_hash), '')"
}

// trackDests are the places scanTrack and its relatives read a row of
// trackColumns into.
func trackDests(t *models.Track) []any {
	return []any{&t.ID, &t.Title, &t.Artist, &t.Album, &t.Path, &t.Year, &t.Genre, &t.Duration, &t.ArtHash, &t.Accent}
}

func scanTrack(rows *sql.Rows) (models.Track, error) {
	var t models.Track
	err := rows.Scan(trackDests(&t)...)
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
//
// Art is the full image and Thumbnail its thumbnail. Both are stored only if
// no image with the hash of Art is stored yet, so a caller that knows the image
// is stored can leave Thumbnail out. It can also leave Art out and name the
// image in ArtRef; the write fails if that image is not stored.
//
// ArtAccent is the accent of Art (see artwork.CoverAccent) when the caller has
// worked it out already, as the scanner does beside the thumbnail. Empty leaves
// it to the database. It is used only when Art is stored, and the accent of an
// image that is stored is never changed.
//
// Size and MtimeNs describe the file when it was read (its length in bytes and
// modification time in nanoseconds since the Unix epoch); a scan compares them
// with the file to decide whether to read it again.
//
// AddedAt is when the track joined the library, for the "added in the last N
// days" rule and the order by date added. The zero time means now (InsertTrack)
// or the scan's time (UpsertTracks). It is only read for a row that is new: a
// track that is stored keeps the date it has.
type NewTrack struct {
	models.Track
	Art, Thumbnail []byte
	ArtAccent      string
	ArtRef         string
	Playlists      []string
	Size, MtimeNs  int64
	AddedAt        time.Time
}

// addedAt is the time to store as the date a new track was added: its own
// AddedAt, or fallback when it has none.
func (t NewTrack) addedAt(fallback time.Time) int64 {
	if t.AddedAt.IsZero() {
		return fallback.Unix()
	}
	return t.AddedAt.Unix()
}

// notMissing keeps a query to tracks whose file a scan can still find. A
// missing track is hidden from every list, search and stream, but its row, its
// id and its playlist entries are kept.
const notMissing = "missing_since IS NULL"

// InsertTrack stores t unless a track with the same path already exists. The
// track, its art and its entries in t.Playlists (created if missing) are
// written in one transaction, so a track is never stored without them. It
// returns the id of the track stored at that path and whether this call
// created it.
func (db *DB) InsertTrack(t NewTrack) (id int64, created bool, err error) {
	now := time.Now()
	err = db.inTx(func(tx *sql.Tx) error {
		switch err := tx.QueryRow("SELECT id FROM tracks WHERE path = ?", t.Path).Scan(&id); {
		case err == nil:
			return nil // already stored
		case !errors.Is(err, sql.ErrNoRows):
			return err
		}
		if err := tx.QueryRow(`
			INSERT INTO tracks (title, artist, album, path, year, genre, duration, size, mtime_ns, scanned_at, added_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			RETURNING id
		`, t.Title, t.Artist, t.Album, t.Path, t.Year, t.Genre, t.Duration, t.Size, t.MtimeNs, now.Unix(), t.addedAt(now)).Scan(&id); err != nil {
			return err
		}
		if t.hasArt() {
			if err := storeArt(context.Background(), tx, id, t); err != nil {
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
		SELECT `+trackColumns+`
		FROM tracks
		WHERE `+notMissing+`
		ORDER BY id
		LIMIT ? OFFSET ?
	`, limit, offset)
}

func (db *DB) GetRandomTracks(limit int) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT `+trackColumns+`
		FROM tracks
		WHERE `+notMissing+`
		ORDER BY RANDOM()
		LIMIT ?
	`, limit)
}

func (db *DB) GetTrack(id int64) (*models.Track, error) {
	var track models.Track
	err := db.read.QueryRow(`
		SELECT `+trackColumns+`
		FROM tracks
		WHERE id = ? AND `+notMissing+`
	`, id).Scan(trackDests(&track)...)
	if err != nil {
		return nil, err
	}
	return &track, nil
}

// CreatePlaylist creates a playlist owned by a user and returns its id. It
// returns ErrPlaylistExists if that user already has a playlist with that
// exact name, and a foreign key error if there is no such user.
func (db *DB) CreatePlaylist(ownerID int64, name string) (int64, error) {
	var id int64
	err := db.write.QueryRow("INSERT INTO playlists (name, owner_id) VALUES (?, ?) RETURNING id", name, ownerID).Scan(&id)
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_UNIQUE {
		return 0, ErrPlaylistExists
	}
	if err != nil {
		return 0, err
	}
	return id, nil
}

// ensurePlaylist returns the id of the system playlist with that name,
// creating it if it does not exist. Scans fill system playlists; a playlist a
// user made with the same name is a different playlist.
func ensurePlaylist(tx *sql.Tx, name string) (int64, error) {
	var id int64
	err := tx.QueryRow("SELECT id FROM playlists WHERE name = ? AND kind = 'system'", name).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		err = tx.QueryRow("INSERT INTO playlists (name, kind) VALUES (?, 'system') RETURNING id", name).Scan(&id)
	}
	return id, err
}

// notSmart keeps a query over playlists p to the ordinary ones. A smart
// playlist has no entries of its own, so the lists that read entries (and the
// voice and assistant lookups built on them) must not offer it as an empty one.
const notSmart = "NOT EXISTS (SELECT 1 FROM smart_playlists sp WHERE sp.playlist_id = p.id)"

// GetPlaylists returns the playlists a user can see: the ones they own and the
// shared system playlists, in name order. A playlist that has no owner and is
// not a system playlist (the single-user releases made those, and the first
// admin adopts them) is visible to no one. Smart playlists are left out; see
// ListSmartPlaylists.
func (db *DB) GetPlaylists(userID int64) ([]models.Playlist, error) {
	rows, err := db.read.Query(`
		SELECT p.id, p.name, COUNT(t.id) as track_count
		FROM playlists p
		LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
		LEFT JOIN tracks t ON t.id = pt.track_id AND t.`+notMissing+`
		WHERE (p.owner_id = ? OR p.kind = 'system') AND `+notSmart+`
		GROUP BY p.id
		ORDER BY p.name, p.id
	`, userID)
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
		SELECT `+trackColumnsOf("t")+`
		FROM tracks t
		JOIN playlist_tracks pt ON t.id = pt.track_id
		WHERE pt.playlist_id = ? AND t.`+notMissing+`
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

// GetArtists returns the artists with at least five tracks, for the released
// app. ListArtists is the paginated list with every artist.
func (db *DB) GetArtists() ([]models.ArtistGroup, error) {
	counts, err := db.artistCounts()
	if err != nil {
		return nil, err
	}
	var artists []models.ArtistGroup
	for name, n := range counts {
		if n >= 5 {
			artists = append(artists, models.ArtistGroup{Artist: name, TrackCount: n})
		}
	}
	sort.Slice(artists, func(i, j int) bool { return artists[i].Artist < artists[j].Artist })
	return db.withPhotos(artists)
}

func (db *DB) GetAlbums() ([]models.AlbumGroup, error) {
	rows, err := db.read.Query(`
		SELECT album, artist, COUNT(*) as track_count, MAX(year) as year, MIN(id) as first_track_id
		FROM tracks
		WHERE ` + notMissing + `
		GROUP BY album, artist
		ORDER BY album
	`)
	if err != nil {
		return nil, err
	}
	albums, err := collect(rows, func(rows *sql.Rows) (models.AlbumGroup, error) {
		var a models.AlbumGroup
		err := rows.Scan(&a.Album, &a.Artist, &a.TrackCount, &a.Year, &a.FirstTrackID)
		return a, err
	})
	if err != nil {
		return nil, err
	}
	return albums, db.setAlbumAccents(albums)
}

// albumAccentsSQL is the query for the accents of the covers of the tracks
// with these n ids: one row (id, accent) for each that has a cover with one.
// Like the track lists, it reads the accent from idx_artwork_accent alone.
func albumAccentsSQL(n int) string {
	return `SELECT t.id, ak.accent FROM tracks t JOIN artwork ak ` + accentIndexed + ` ON ak.hash = t.art_hash
		WHERE ak.accent <> '' AND t.id IN (?` + strings.Repeat(",?", n-1) + ")"
}

// setAlbumAccents sets the Accent of each album to the accent of the cover of
// its first track. It is a query of its own, for the albums of one page, so the
// grouped queries that list albums keep reading the track index in order.
func (db *DB) setAlbumAccents(albums []models.AlbumGroup) error {
	byFirst := make(map[int64][]int, len(albums))
	ids := make([]int64, 0, len(albums))
	for i, a := range albums {
		if _, seen := byFirst[a.FirstTrackID]; !seen {
			ids = append(ids, a.FirstTrackID)
		}
		byFirst[a.FirstTrackID] = append(byFirst[a.FirstTrackID], i)
	}
	for len(ids) > 0 {
		n := min(len(ids), idsPerStatement)
		args := make([]any, n)
		for i, id := range ids[:n] {
			args[i] = id
		}
		rows, err := db.read.Query(albumAccentsSQL(n), args...)
		if err != nil {
			return err
		}
		type found struct {
			id     int64
			accent string
		}
		accents, err := collect(rows, func(rows *sql.Rows) (found, error) {
			var f found
			return f, rows.Scan(&f.id, &f.accent)
		})
		if err != nil {
			return err
		}
		for _, f := range accents {
			for _, i := range byFirst[f.id] {
				albums[i].Accent = f.accent
			}
		}
		ids = ids[n:]
	}
	return nil
}

func (db *DB) GetTracksByArtist(artist string) ([]models.Track, error) {
	names, err := db.artistTags(artist)
	if err != nil {
		return nil, err
	}
	var tracks []models.Track
	if len(names) == 0 {
		return tracks, nil
	}
	tags := make([]any, len(names))
	for i, name := range names {
		tags[i] = name
	}
	return db.queryTracks(`
		SELECT `+trackColumns+`
		FROM tracks WHERE `+notMissing+` AND artist IN (?`+strings.Repeat(",?", len(tags)-1)+`) ORDER BY album, title
	`, tags...)
}

func (db *DB) GetTracksByAlbum(album, artist string) ([]models.Track, error) {
	return db.queryTracks(`
		SELECT `+trackColumns+`
		FROM tracks WHERE `+notMissing+` AND album = ? AND artist = ? ORDER BY id
	`, album, artist)
}

// GetPlaylistByName returns the system playlist with this name, or sql.ErrNoRows.
func (db *DB) GetPlaylistByName(name string) (*models.Playlist, error) {
	var p models.Playlist
	err := db.read.QueryRow(`
		SELECT p.id, p.name, COUNT(t.id)
		FROM playlists p
		LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
		LEFT JOIN tracks t ON t.id = pt.track_id AND t.`+notMissing+`
		WHERE p.name = ? AND p.kind = 'system'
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

// PlaylistAccess reports whether a playlist the user can see is one of the
// shared system playlists. It returns sql.ErrNoRows when the playlist does not
// exist and when it is someone else's, so a caller cannot tell the two apart.
func (db *DB) PlaylistAccess(id, userID int64) (system bool, err error) {
	err = db.read.QueryRow(
		"SELECT kind = 'system' FROM playlists WHERE id = ? AND (owner_id = ? OR kind = 'system')", id, userID,
	).Scan(&system)
	return system, err
}

func (db *DB) TrackExists(id int64) (bool, error) {
	var exists bool
	err := db.read.QueryRow("SELECT EXISTS(SELECT 1 FROM tracks WHERE id = ? AND "+notMissing+")", id).Scan(&exists)
	return exists, err
}
