package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"log/slog"
	"os"
	"path/filepath"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
)

// A migration moves the schema from version-1 to version. PRAGMA
// user_version records the last migration applied; a database created before
// migrations existed is version 0. To change the schema, append a migration.
// Never edit one that has shipped.
type migration struct {
	version int
	name    string
	up      func(ctx context.Context, tx *sql.Tx) error
	// after, if set, runs once the migration has committed, outside any
	// transaction, for work SQLite does not allow inside one (VACUUM). The
	// schema is already current when it runs, so it can only log a failure.
	after func(ctx context.Context, conn *sql.Conn, path string)
}

var migrations = []migration{
	{1, "foreign keys on playlist entries, orphan entries removed", migrateV1, nil},
	{2, "indexes for artist, album and playlist track lists", migrateV2, nil},
	{3, "waveform peaks per track", migrateV3, nil},
	{4, "accounts, sessions, invites and playlist ownership", migrateV4, nil},
	{5, "scan state on tracks: size, mtime, scanned_at, missing_since", migrateV5, nil},
	{6, "genre on tracks and the play_events table", migrateV6, nil},
	{7, "each cover stored once, by content hash", migrateV7, reclaimArtSpace},
	{8, "chat conversations, messages and model usage", migrateV8, nil},
	{9, "full-text index of track title, artist, album and genre", migrateV9, nil},
	{10, "when each track was added, smart playlists and settings", migrateV10, nil},
	{11, "artist photo records", migrateV11, nil},
	{12, "accent colour of each cover", migrateV12, nil},
	{13, "two-step verification: authenticator secrets, backup codes and sign-in challenges", migrateV13, nil},
}

func latestVersion() int { return migrations[len(migrations)-1].version }

// migrate brings the database at path up to the last of ms. Before the first
// pending migration it copies the database to <path>.pre-v<N>.bak, unless the
// database is still empty. Each migration runs in its own transaction, so a
// failure (a full disk, say) leaves the database at the previous version.
// conn must be the only connection writing to the database.
func migrate(ctx context.Context, conn *sql.Conn, path string, ms []migration) error {
	current, err := userVersion(ctx, conn)
	if err != nil {
		return fmt.Errorf("reading schema version of %s: %w", path, err)
	}
	latest := ms[len(ms)-1].version
	if current > latest {
		return fmt.Errorf("database %s has schema version %d, but this server supports versions up to %d; run a newer Tempo release or restore a backup", path, current, latest)
	}
	var pending []migration
	for _, m := range ms {
		if m.version > current {
			pending = append(pending, m)
		}
	}
	if len(pending) == 0 {
		return nil
	}

	empty, err := isEmpty(ctx, conn)
	if err != nil {
		return fmt.Errorf("inspecting %s: %w", path, err)
	}
	if !empty {
		dest := fmt.Sprintf("%s.pre-v%d.bak", path, pending[0].version)
		if err := backup(ctx, conn, dest); err != nil {
			return fmt.Errorf("writing backup %s before migration %d: %w (the database was not changed)", dest, pending[0].version, err)
		}
		log.Printf("database: backed up %s to %s", path, dest)
	}

	for _, m := range pending {
		if err := apply(ctx, conn, m); err != nil {
			return fmt.Errorf("migration %d (%s) of %s failed: %w (the database was left at version %d)", m.version, m.name, path, err, current)
		}
		current = m.version
		log.Printf("database: applied migration %d (%s)", m.version, m.name)
		if m.after != nil {
			m.after(ctx, conn, path)
		}
	}
	return nil
}

func userVersion(ctx context.Context, q interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}) (int, error) {
	var v int
	err := q.QueryRowContext(ctx, "PRAGMA user_version").Scan(&v)
	return v, err
}

func isEmpty(ctx context.Context, conn *sql.Conn) (bool, error) {
	var n int
	err := conn.QueryRowContext(ctx,
		"SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
	).Scan(&n)
	return n == 0, err
}

// backup writes a consistent copy of the database to dest. It writes to a
// temporary file first and renames it into place only once the copy is
// complete and synced, so dest is never a partial file.
func backup(ctx context.Context, conn *sql.Conn, dest string) error {
	tmp := dest + ".tmp"
	if err := os.Remove(tmp); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	err := func() error {
		if _, err := conn.ExecContext(ctx, "VACUUM INTO ?", tmp); err != nil {
			return err
		}
		// VACUUM INTO does not sync its output.
		f, err := os.Open(tmp)
		if err != nil {
			return err
		}
		if err := f.Sync(); err != nil {
			f.Close()
			return err
		}
		if err := f.Close(); err != nil {
			return err
		}
		return os.Rename(tmp, dest)
	}()
	if err != nil {
		_ = os.Remove(tmp)
		return err
	}
	// Best effort: persist the rename. Some filesystems cannot sync a directory.
	if d, err := os.Open(filepath.Dir(dest)); err == nil {
		_ = d.Sync()
		d.Close()
	}
	return nil
}

func apply(ctx context.Context, conn *sql.Conn, m migration) (err error) {
	// Rebuilding a table needs foreign keys off (the pragma is ignored inside
	// a transaction); they are checked explicitly before the commit.
	if _, err := conn.ExecContext(ctx, "PRAGMA foreign_keys = OFF"); err != nil {
		return err
	}
	defer func() {
		if _, ferr := conn.ExecContext(ctx, "PRAGMA foreign_keys = ON"); ferr != nil && err == nil {
			err = ferr
		}
	}()

	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	// Another process may have applied it while this one waited for the lock.
	if v, err := userVersion(ctx, tx); err != nil || v >= m.version {
		return err
	}
	if err := m.up(ctx, tx); err != nil {
		return err
	}
	if err := foreignKeyCheck(ctx, tx); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version = %d", m.version)); err != nil {
		return err
	}
	return tx.Commit()
}

func foreignKeyCheck(ctx context.Context, tx *sql.Tx) error {
	rows, err := tx.QueryContext(ctx, "PRAGMA foreign_key_check")
	if err != nil {
		return err
	}
	violations, err := collect(rows, func(rows *sql.Rows) (string, error) {
		var table, parent string
		var rowid sql.NullInt64
		var fkid int
		err := rows.Scan(&table, &rowid, &parent, &fkid)
		return fmt.Sprintf("%s row %d references a missing %s row", table, rowid.Int64, parent), err
	})
	if err != nil {
		return err
	}
	if len(violations) > 0 {
		return fmt.Errorf("foreign key check found %d violations, first: %s", len(violations), violations[0])
	}
	return nil
}

func execAll(ctx context.Context, tx *sql.Tx, stmts ...string) error {
	for _, s := range stmts {
		if _, err := tx.ExecContext(ctx, s); err != nil {
			return fmt.Errorf("%w: %s", err, strings.Join(strings.Fields(s), " "))
		}
	}
	return nil
}

// migrateV1 adopts the schema that releases before migrations created (and
// creates it on a fresh database), then rebuilds playlist_tracks with foreign
// keys. Rows whose playlist or track does not exist are dropped: the stale
// LastInsertId bug wrote entries under playlist ids that were really track
// ids, and the API accepted ids that did not exist.
func migrateV1(ctx context.Context, tx *sql.Tx) error {
	err := execAll(ctx, tx,
		`CREATE TABLE IF NOT EXISTS tracks (
			id       INTEGER PRIMARY KEY AUTOINCREMENT,
			title    TEXT NOT NULL,
			artist   TEXT NOT NULL,
			album    TEXT NOT NULL,
			path     TEXT NOT NULL UNIQUE,
			year     INTEGER NOT NULL DEFAULT 0,
			duration REAL NOT NULL DEFAULT 0
		)`,
		`CREATE TABLE IF NOT EXISTS art (
			track_id  INTEGER PRIMARY KEY,
			data      BLOB,
			thumbnail BLOB
		)`,
		`CREATE TABLE IF NOT EXISTS playlists (
			id   INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL UNIQUE
		)`,
		`CREATE TABLE IF NOT EXISTS playlist_tracks (
			playlist_id INTEGER NOT NULL,
			track_id    INTEGER NOT NULL,
			position    INTEGER NOT NULL,
			PRIMARY KEY (playlist_id, track_id)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title COLLATE NOCASE)`,
		`CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist COLLATE NOCASE)`,
		`CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album COLLATE NOCASE)`,
	)
	if err != nil {
		return err
	}

	var before int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM playlist_tracks").Scan(&before); err != nil {
		return err
	}
	err = execAll(ctx, tx,
		`CREATE TABLE playlist_tracks_v1 (
			playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
			track_id    INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
			position    INTEGER NOT NULL,
			PRIMARY KEY (playlist_id, track_id)
		)`,
		`INSERT INTO playlist_tracks_v1 (playlist_id, track_id, position)
			SELECT playlist_id, track_id, position FROM playlist_tracks
			WHERE playlist_id IN (SELECT id FROM playlists)
			  AND track_id IN (SELECT id FROM tracks)`,
		`DROP TABLE playlist_tracks`,
		`ALTER TABLE playlist_tracks_v1 RENAME TO playlist_tracks`,
	)
	if err != nil {
		return err
	}
	var after int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM playlist_tracks").Scan(&after); err != nil {
		return err
	}
	if removed := before - after; removed > 0 {
		log.Printf("database: migration 1 drops %d playlist entries whose playlist or track does not exist", removed)
	}
	return nil
}

// migrateV2 replaces the NOCASE indexes on tracks(artist) and tracks(album).
// The queries compare with the default collation, so SQLite could not use
// them and scanned the table. The new indexes serve the track lists of an
// artist, an album and a playlist in sort order, so none of them needs a
// temporary B-tree for ORDER BY.
func migrateV2(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`DROP INDEX IF EXISTS idx_tracks_artist`,
		`DROP INDEX IF EXISTS idx_tracks_album`,
		`CREATE INDEX idx_tracks_artist ON tracks(artist, album, title)`,
		`CREATE INDEX idx_tracks_album_artist ON tracks(album, artist)`,
		`CREATE INDEX idx_playlist_tracks_position ON playlist_tracks(playlist_id, position, track_id)`,
	)
}

// migrateV3 adds the waveform analysis of each track. A row exists once a
// track has been analysed, whether or not it succeeded, and is removed with
// its track.
func migrateV3(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`CREATE TABLE waveforms (
			track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
			size     INTEGER NOT NULL,
			mtime    INTEGER NOT NULL,
			peaks    BLOB,
			failure  TEXT NOT NULL DEFAULT ''
		)`,
	)
}

// migrateV4 adds accounts and moves playlists to the ownership model.
//
// Timestamps are Unix seconds. A session stores only the SHA-256 of its token,
// and an invite only the SHA-256 of its code. Deleting a user deletes their
// sessions, invites and playlists (and with them the playlist entries); the
// library itself is shared and never touched.
//
// Playlists are rebuilt because UNIQUE(name) must become UNIQUE(owner_id,
// name) and SQLite cannot drop a constraint. Every existing playlist keeps its
// id and entries and starts without an owner: the first admin created adopts
// the ones of kind 'user' (see CreateFirstAdmin). The auto playlists that
// scans create become kind 'system', which have no owner and are unique by
// name (NULLs never collide in a UNIQUE constraint, hence the partial index).
func migrateV4(ctx context.Context, tx *sql.Tx) error {
	// AUTOINCREMENT remembers the highest id ever used, even of deleted rows;
	// the rebuilt table must not hand those ids out again.
	var seq sql.NullInt64
	if err := tx.QueryRowContext(ctx, "SELECT seq FROM sqlite_sequence WHERE name = 'playlists'").Scan(&seq); err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}

	err := execAll(ctx, tx,
		`CREATE TABLE users (
			id            INTEGER PRIMARY KEY AUTOINCREMENT,
			username      TEXT NOT NULL UNIQUE COLLATE NOCASE,
			password_hash TEXT NOT NULL,
			role          TEXT NOT NULL CHECK (role IN ('admin', 'user')),
			created_at    INTEGER NOT NULL,
			disabled_at   INTEGER
		)`,
		`CREATE TABLE sessions (
			token_hash   BLOB PRIMARY KEY CHECK (length(token_hash) = 32),
			user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at   INTEGER NOT NULL,
			last_used_at INTEGER NOT NULL,
			expires_at   INTEGER NOT NULL,
			device_name  TEXT NOT NULL DEFAULT ''
		)`,
		`CREATE INDEX idx_sessions_user ON sessions(user_id)`,
		`CREATE INDEX idx_sessions_expires ON sessions(expires_at)`,
		`CREATE TABLE invites (
			id         INTEGER PRIMARY KEY AUTOINCREMENT,
			code_hash  BLOB NOT NULL UNIQUE CHECK (length(code_hash) = 32),
			role       TEXT NOT NULL CHECK (role IN ('admin', 'user')),
			created_by INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at INTEGER NOT NULL,
			expires_at INTEGER NOT NULL
		)`,
		`CREATE TABLE playlists_v2 (
			id       INTEGER PRIMARY KEY AUTOINCREMENT,
			name     TEXT NOT NULL,
			owner_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
			kind     TEXT NOT NULL DEFAULT 'user' CHECK (kind IN ('user', 'system')),
			UNIQUE (owner_id, name)
		)`,
		`INSERT INTO playlists_v2 (id, name, owner_id, kind)
			SELECT id, name, NULL,
			       CASE WHEN name IN ('2021-2026', 'Audiobooks') THEN 'system' ELSE 'user' END
			FROM playlists`,
		`DROP TABLE playlists`,
		`ALTER TABLE playlists_v2 RENAME TO playlists`,
		`CREATE UNIQUE INDEX idx_playlists_system_name ON playlists(name) WHERE owner_id IS NULL`,
		`CREATE INDEX idx_playlists_owner ON playlists(owner_id)`,
	)
	if err != nil {
		return err
	}
	if seq.Valid {
		if _, err := tx.ExecContext(ctx, "UPDATE sqlite_sequence SET seq = MAX(seq, ?) WHERE name = 'playlists'", seq.Int64); err != nil {
			return err
		}
	}
	return nil
}

// migrateV5 adds what an incremental scan needs to know about each track. size
// and mtime_ns describe the file as it was when it was last read, so a scan can
// skip a file that has not changed. Rows from before this migration get zeros,
// which never match a real file, so the first scan reads each of them once.
// scanned_at is the Unix time of that read. missing_since is the Unix time at
// which a scan stopped finding the file (NULL while the file exists). A track
// that is missing is hidden but kept, so its playlist entries survive and come
// back with the file.
func migrateV5(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`ALTER TABLE tracks ADD COLUMN size INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE tracks ADD COLUMN mtime_ns INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE tracks ADD COLUMN scanned_at INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE tracks ADD COLUMN missing_since INTEGER`,
	)
}

// migrateV6 adds the genre of each track and the history of what each user
// played.
//
// genre is the genre tag as the last scan read it, and empty when the file
// has none. Rows from before this migration start empty and a scan fills them
// in, but a scan skips a file whose size and mtime_ns match what it stored. So
// the migration zeroes mtime_ns (which no real file has), and the first scan
// after the upgrade reads each file once, as it did after migration 5.
//
// A play_events row is one play: who played which track, when it started
// (Unix seconds), for how many milliseconds, and where it came from (an album,
// a playlist, a search; free text, empty when unknown). Deleting a user or a
// track deletes their plays. A track that a scan marks missing keeps its
// plays, because the row stays.
func migrateV6(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`ALTER TABLE tracks ADD COLUMN genre TEXT NOT NULL DEFAULT ''`,
		`UPDATE tracks SET mtime_ns = 0`,
		`CREATE TABLE play_events (
			id         INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			track_id   INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
			started_at INTEGER NOT NULL,
			played_ms  INTEGER NOT NULL CHECK (played_ms >= 0),
			source     TEXT NOT NULL DEFAULT ''
		)`,
		`CREATE INDEX idx_play_events_user_started ON play_events(user_id, started_at)`,
		`CREATE INDEX idx_play_events_track ON play_events(track_id)`,
	)
}

// migrateV7 stores each cover once. Until now every track held its own copy of
// its cover and thumbnail in the art table, so a ten-track album kept ten
// copies of the same picture (99.9% of a 526 MB database). Covers now live in
// artwork, keyed by the SHA-256 of the full image, and tracks point at them
// with art_hash.
//
// Every art row becomes a reference to the stored image with the same bytes,
// so each track resolves to exactly the image it had. A thumbnail the size the
// generator would make today is kept as it is. One that is not (the old code
// squashed every cover into 256x256) is made again from the cover, which is why
// only covers that are not square cost any decoding here. A cover that does not
// decode keeps the thumbnail it had. Rows without an image, and rows of tracks
// that no longer exist, are dropped with the table. Tracks left without a cover
// are marked for the next scan to read again, because the scanner before this
// migration silently dropped covers it could not decode, PNG among them.
//
// The space the old rows used becomes free pages inside the file; reclaimArtSpace
// gives it back once this has committed.
func migrateV7(ctx context.Context, tx *sql.Tx) error {
	err := execAll(ctx, tx,
		`CREATE TABLE artwork (
			hash   TEXT PRIMARY KEY,
			mime   TEXT NOT NULL,
			width  INTEGER NOT NULL DEFAULT 0,
			height INTEGER NOT NULL DEFAULT 0,
			full   BLOB NOT NULL,
			thumb  BLOB NOT NULL DEFAULT x''
		)`,
		`ALTER TABLE tracks ADD COLUMN art_hash TEXT REFERENCES artwork(hash)`,
		`CREATE INDEX idx_tracks_art_hash ON tracks(art_hash) WHERE art_hash IS NOT NULL`,
	)
	if err != nil {
		return err
	}

	// The ids first, then one row at a time, so the blobs are never all in
	// memory and no read cursor is open while the tables change.
	rows, err := tx.QueryContext(ctx, `
		SELECT a.track_id FROM art a JOIN tracks t ON t.id = a.track_id ORDER BY a.track_id`)
	if err != nil {
		return err
	}
	ids, err := collect(rows, func(rows *sql.Rows) (int64, error) {
		var id int64
		return id, rows.Scan(&id)
	})
	if err != nil {
		return err
	}

	stored := map[string]bool{}
	for _, id := range ids {
		if err := ctx.Err(); err != nil {
			return err
		}
		var data, thumb []byte
		if err := tx.QueryRowContext(ctx, "SELECT data, thumbnail FROM art WHERE track_id = ?", id).Scan(&data, &thumb); err != nil {
			return err
		}
		if len(data) == 0 {
			continue
		}
		hash := artwork.Hash(data)
		if !stored[hash] {
			info := artwork.Describe(data)
			if _, err := tx.ExecContext(ctx, `
				INSERT INTO artwork (hash, mime, width, height, full, thumb) VALUES (?, ?, ?, ?, ?, COALESCE(?, x''))
			`, hash, info.MIME, info.Width, info.Height, data, migratedThumbnail(data, thumb, info)); err != nil {
				return err
			}
			stored[hash] = true
		}
		if _, err := tx.ExecContext(ctx, "UPDATE tracks SET art_hash = ? WHERE id = ?", hash, id); err != nil {
			return err
		}
	}
	return execAll(ctx, tx,
		`DROP TABLE art`,
		// No real file has a zero mtime_ns, so the next scan reads these tracks
		// once more. The scanner before this release could not decode PNG or GIF
		// covers and stored such a track without one; this finds them. Tracks
		// that have a cover are not read again (a database that comes from
		// before migration 6 reads every track once anyway, for its genre).
		`UPDATE tracks SET mtime_ns = 0 WHERE art_hash IS NULL`,
	)
}

// migratedThumbnail returns the thumbnail to store for a cover: the old one if
// it is the size a new one would be, else a new one if the cover decodes, else
// the old one (nil if there was none).
func migratedThumbnail(data, old []byte, info artwork.Info) []byte {
	if info.Width < 1 || info.Height < 1 {
		return old
	}
	if len(old) > 0 {
		w, h := artwork.ThumbSize(info.Width, info.Height)
		if got := artwork.Describe(old); got.Width == w && got.Height == h {
			return old
		}
	}
	if thumb, err := artwork.Thumbnail(data); err == nil {
		return thumb
	}
	return old
}

// vacuumMinFree is the least free space inside the database file that makes a
// VACUUM worth its time after a migration.
const vacuumMinFree = 1 << 20

var (
	// diskFree reports the free bytes on the volume of a folder. Tests replace it.
	diskFree = freeDiskBytes
	// vacuum compacts the database. Tests replace it.
	vacuum = func(ctx context.Context, conn *sql.Conn) error {
		if _, err := conn.ExecContext(ctx, "VACUUM"); err != nil {
			return err
		}
		// In WAL mode the compacted file only shrinks once the log is folded
		// back into it. Outside WAL mode this does nothing.
		_, err := conn.ExecContext(ctx, "PRAGMA wal_checkpoint(TRUNCATE)")
		return err
	}
)

// reclaimArtSpace gives the file back the space migration 7 freed. VACUUM
// rewrites the whole database, and SQLite needs room for that about equal to
// the database itself, so it only runs when the volume has that much free. If
// it does not, or cannot be measured, or the VACUUM fails, this logs a warning
// and returns: the migration has committed, the database works, and its file
// keeps the free pages for reuse until someone runs VACUUM.
func reclaimArtSpace(ctx context.Context, conn *sql.Conn, path string) {
	const skipped = "database: skipping VACUUM after migration 7"
	var freePages, pageSize int64
	if err := conn.QueryRowContext(ctx, "PRAGMA freelist_count").Scan(&freePages); err != nil {
		slog.Warn(skipped+": cannot read the free page count", "path", path, "error", err)
		return
	}
	if err := conn.QueryRowContext(ctx, "PRAGMA page_size").Scan(&pageSize); err != nil {
		slog.Warn(skipped+": cannot read the page size", "path", path, "error", err)
		return
	}
	if freePages*pageSize < vacuumMinFree {
		return
	}

	size, err := databaseBytes(path)
	if err != nil {
		slog.Warn(skipped+": cannot measure the database", "path", path, "error", err)
		return
	}
	dir := filepath.Dir(path)
	hint := fmt.Sprintf("the database works as it is; compact its file later with: sqlite3 %q VACUUM (with the server stopped)", path)
	avail, err := diskFree(dir)
	if err != nil {
		slog.Warn(skipped+": cannot measure the free disk space", "dir", dir, "error", err, "hint", hint)
		return
	}
	if avail < uint64(size) {
		slog.Warn(fmt.Sprintf("%s: it needs %d bytes of free disk space but only %d are available", skipped, size, avail),
			"dir", dir, "needs_bytes", size, "available_bytes", avail, "hint", hint)
		return
	}

	if err := vacuum(ctx, conn); err != nil {
		slog.Warn("database: VACUUM failed after migration 7", "path", path, "error", err, "hint", hint)
		return
	}
	after, err := databaseBytes(path)
	if err != nil {
		after = 0
	}
	slog.Info("database: VACUUM after migration 7 finished", "path", path, "bytes_before", size, "bytes_after", after)
}

// databaseBytes is the size on disk of the database file and its write-ahead log.
func databaseBytes(path string) (int64, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, err
	}
	size := info.Size()
	if wal, err := os.Stat(path + "-wal"); err == nil {
		size += wal.Size()
	}
	return size, nil
}

// migrateV9 adds the full-text index that search runs on: track_search, an
// FTS5 table with one row per track that is not missing, keyed by the track id.
//
// It uses the trigram tokenizer, which indexes every run of three characters
// of a column, so a search for any piece of a title, artist, album or genre of
// three characters or more is a lookup. The tokenizer ignores case and, with
// remove_diacritics, accents. The index is contentless: it stores no text,
// only what it needs to find a row, and search reads the track columns from
// the tracks table. The text it indexes goes through foldSQL first, for the
// letters the tokenizer does not fold (see Fold).
//
// Triggers keep the index in step with the tracks table for every write, the
// scanner's included, and for rows that other tools write. A new track is
// indexed unless it is missing. A deleted track leaves the index. A track
// whose title, artist, album or genre changes is indexed again, and one that a
// scan marks missing leaves the index and returns to it when the scan restores
// it. A migration that rebuilds the tracks table drops these triggers and has
// to create them again.
//
// Existing tracks are indexed here, in the same transaction, so a database is
// never searched before its index is complete.
func migrateV9(ctx context.Context, tx *sql.Tx) error {
	cols := []string{"title", "artist", "album", "genre"}
	row := func(prefix string) (names, values string) {
		var n, v []string
		for _, c := range cols {
			n = append(n, c)
			v = append(v, foldSQL(prefix+c))
		}
		return strings.Join(n, ", "), strings.Join(v, ", ")
	}
	names, newValues := row("new.")
	_, oldValues := row("")
	return execAll(ctx, tx,
		`CREATE VIRTUAL TABLE track_search USING fts5(
			`+names+`,
			content = '',
			contentless_delete = 1,
			tokenize = 'trigram remove_diacritics 1'
		)`,
		`INSERT INTO track_search (rowid, `+names+`)
			SELECT id, `+oldValues+` FROM tracks WHERE missing_since IS NULL`,
		`CREATE TRIGGER tracks_search_insert AFTER INSERT ON tracks
		WHEN new.missing_since IS NULL
		BEGIN
			INSERT INTO track_search (rowid, `+names+`) VALUES (new.id, `+newValues+`);
		END`,
		`CREATE TRIGGER tracks_search_delete AFTER DELETE ON tracks
		BEGIN
			DELETE FROM track_search WHERE rowid = old.id;
		END`,
		`CREATE TRIGGER tracks_search_update AFTER UPDATE OF title, artist, album, genre, missing_since ON tracks
		WHEN old.title IS NOT new.title OR old.artist IS NOT new.artist
		  OR old.album IS NOT new.album OR old.genre IS NOT new.genre
		  OR (old.missing_since IS NULL) IS NOT (new.missing_since IS NULL)
		BEGIN
			DELETE FROM track_search WHERE rowid = old.id;
			INSERT INTO track_search (rowid, `+names+`)
				SELECT new.id, `+newValues+` WHERE new.missing_since IS NULL;
		END`,
	)
}

// migrateV10 adds what smart playlists need.
//
// tracks.added_at is the Unix time a track joined the library. A scan stamps a
// new track with its own time and never changes it afterwards, so it survives
// a retag or a file that goes missing and comes back. The tracks that exist
// now get the modification time of their file, which is when it reached the
// disk for most libraries, or the time of the scan that read it when the file
// has none stored, or 0 (unknown, the oldest) for a track no scan has read
// since migration 5.
//
// A smart playlist is a row of playlists like any other (so it has an owner, a
// unique name per owner, and goes with its owner), plus a row of
// smart_playlists that holds its rules as JSON. The built-in smart playlists
// are not stored: they are rules in the code, evaluated for whoever asks.
//
// settings holds server settings an administrator changes through the API.
// The indexes serve the year filters (a decade is a range of years), the order
// by date added, and a user's play counts per track.
func migrateV10(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`ALTER TABLE tracks ADD COLUMN added_at INTEGER NOT NULL DEFAULT 0`,
		`UPDATE tracks SET added_at = CASE
			WHEN mtime_ns > 0 THEN mtime_ns / 1000000000
			ELSE scanned_at
		END`,
		`CREATE TABLE smart_playlists (
			playlist_id INTEGER PRIMARY KEY REFERENCES playlists(id) ON DELETE CASCADE,
			rules       TEXT NOT NULL
		)`,
		`CREATE TABLE settings (
			key   TEXT PRIMARY KEY,
			value TEXT NOT NULL
		)`,
		`CREATE INDEX idx_tracks_year ON tracks(year)`,
		`CREATE INDEX idx_tracks_added ON tracks(added_at, id)`,
		`CREATE INDEX idx_play_events_user_track ON play_events(user_id, track_id, started_at)`,
	)
}

// migrateV11 adds the records of the artist photo cache. A record exists once
// an artist has been looked up: with a hash when a photo was found, without
// one when none was, so a miss is not looked up again at once. Timestamps are
// Unix seconds. The images themselves are files next to the database, named by
// their hash. The settings table that holds the on/off choice comes from
// migration 10.
func migrateV11(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`CREATE TABLE artist_photos (
			key        TEXT PRIMARY KEY,
			name       TEXT NOT NULL,
			hash       TEXT,
			source_id  TEXT NOT NULL DEFAULT '',
			checked_at INTEGER NOT NULL
		)`,
	)
}

// migrateV12 adds artwork.accent, the dominant colour of a cover as "#RRGGBB"
// (see artwork.Accent), which the API sends with every track and album so the
// app can tint its player with the cover.
//
// The column is NULL for a cover whose accent has not been worked out yet and
// empty for one that has no accent (greyscale, near black or near white, or not
// an image), so the two are not mistaken for each other. New covers are stored
// with theirs. The migration does not work out the accents of the covers
// already stored: that decodes every thumbnail, which would hold up the start
// of a large library. DB.BackfillAccents does it in the background, in small
// steps, and a track whose cover is still waiting just has no accent for now.
//
// The accent is the last column of a row that holds the cover and its
// thumbnail, which SQLite writes in pages of their own, and reading the last
// column of a row reads past all of them. The index on (hash, accent) holds the
// accent next to the hash, so the lookup that every track list does for each
// of its rows is answered from the index alone, and so is the search for covers
// that are still waiting.
func migrateV12(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`ALTER TABLE artwork ADD COLUMN accent TEXT`,
		`CREATE INDEX idx_artwork_accent ON artwork(hash, accent)`,
	)
}

// migrateV13 adds what two-step verification (TOTP) stores. It only adds
// tables: a user without a row in user_mfa has it off, so no existing account
// changes behaviour and nobody is asked to enrol.
//
// user_mfa has one row per account. secret_enc is the authenticator secret
// sealed with AES-256-GCM (the key is not in the database) and key_id names the
// key that sealed it, so a key can be replaced later. confirmed_at is NULL
// while an enrolment is pending: the secret has been issued but no code has
// proved it yet, and nothing is enforced until it is set. created_at is when the
// secret was issued, which is what the 15 minute enrolment window counts from.
// last_step is the newest TOTP step that was accepted, the replay guard.
// failures, lock_level and locked_until are the one persisted failure counter
// that every code check shares (see verifyMFACode), kept here rather than in
// memory so that a restart does not clear a lock.
//
// mfa_backup_codes holds only the SHA-256 of each code (the codes carry 100
// random bits, so a fast hash is enough, as for invites). A code is used up by
// setting used_at, never deleted by use, so a status can count what remains.
//
// mfa_challenges are the short-lived tokens of a sign-in that has passed the
// password and waits for a code. Only the SHA-256 of the token is stored.
// attempts counts the wrong codes sent with it.
//
// All three follow the account: deleting it deletes them.
func migrateV13(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`CREATE TABLE user_mfa (
			user_id      INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
			secret_enc   BLOB NOT NULL,
			key_id       TEXT NOT NULL,
			created_at   INTEGER NOT NULL,
			confirmed_at INTEGER,
			last_step    INTEGER NOT NULL DEFAULT 0,
			failures     INTEGER NOT NULL DEFAULT 0,
			lock_level   INTEGER NOT NULL DEFAULT 0,
			locked_until INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE TABLE mfa_backup_codes (
			id        INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id   INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			code_hash BLOB NOT NULL UNIQUE CHECK (length(code_hash) = 32),
			used_at   INTEGER
		)`,
		`CREATE INDEX idx_mfa_backup_codes_user ON mfa_backup_codes(user_id)`,
		`CREATE TABLE mfa_challenges (
			token_hash BLOB PRIMARY KEY CHECK (length(token_hash) = 32),
			user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at INTEGER NOT NULL,
			expires_at INTEGER NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE INDEX idx_mfa_challenges_user ON mfa_challenges(user_id)`,
		`CREATE INDEX idx_mfa_challenges_expires ON mfa_challenges(expires_at)`,
	)
}
