-- A database as the pre-migration release (user_version 0) leaves it.
-- The schema is copied verbatim from db.New at commit 72b9958; the rows
-- reproduce what the stale LastInsertId bug and the unchecked playlist
-- endpoints wrote in the field.

CREATE TABLE IF NOT EXISTS tracks (
	id     INTEGER PRIMARY KEY AUTOINCREMENT,
	title  TEXT NOT NULL,
	artist TEXT NOT NULL,
	album  TEXT NOT NULL,
	path     TEXT NOT NULL UNIQUE,
	year     INTEGER NOT NULL DEFAULT 0,
	duration REAL NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS art
(
	track_id  INTEGER PRIMARY KEY,
	data      BLOB,
	thumbnail BLOB
);

CREATE TABLE IF NOT EXISTS playlists (
	id   INTEGER PRIMARY KEY AUTOINCREMENT,
	name TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS playlist_tracks (
	playlist_id INTEGER NOT NULL,
	track_id    INTEGER NOT NULL,
	position    INTEGER NOT NULL,
	PRIMARY KEY (playlist_id, track_id)
);

CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title COLLATE NOCASE);
CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist COLLATE NOCASE);
CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album COLLATE NOCASE);

INSERT INTO tracks (id, title, artist, album, path, year, duration) VALUES
	(1, 'Track 1', 'Artist 0', 'Album 0', '/music/Artist 0/Album 0/01 - Track 1.mp3', 2021, 20),
	(2, 'Track 2', 'Artist 0', 'Album 0', '/music/Artist 0/Album 0/02 - Track 2.mp3', 2022, 20),
	(3, 'Track 3', 'Artist 0', 'Album 0', '/music/Artist 0/Album 0/03 - Track 3.mp3', 2023, 20),
	(4, 'Piranesi Part 1', 'Susanna Clarke', 'Piranesi', '/music/Piranesi/part1.m4b', 0, 7200),
	(5, 'Café del Mar 🎵', 'Björk / Guest', 'Ñandú', '/music/_edge/unicode/Café 🎵.mp3', 0, 20),
	(6, 'New 1', 'AAA New Artist', 'New Album', '/music/AAA New Artist/New Album/01.mp3', 1999, 20);

-- AUTOINCREMENT ids burned by ignored inserts on earlier rescans.
UPDATE sqlite_sequence SET seq = 9216 WHERE name = 'tracks';

INSERT INTO art (track_id, data, thumbnail) VALUES
	(1, x'FFD8FFE000104A46494600', x'FFD8FFE0'),
	(2, x'FFD8FFE000104A46494601', x'FFD8FFE1');

-- "Mix" and "mix" both exist: the UNIQUE name check is case-sensitive.
INSERT INTO playlists (id, name) VALUES
	(1, '2021-2026'),
	(2, 'Audiobooks'),
	(3, 'Favourites'),
	(4, 'Mix'),
	(5, 'mix');

INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES
	(1, 1, 0),
	(1, 2, 1),
	(1, 3, 2),
	(2, 4, 0),
	(3, 5, 0),
	(3, 1, 1),
	(4, 2, 0),
	(5, 3, 7),
	-- Orphans: playlist ids that were stale track ids (report 13.5).
	(9216, 6, 0),
	(272, 2, 0),
	-- Orphan: a track id that never existed, accepted by POST /playlists/{id}/tracks.
	(3, 99999, 2),
	-- Orphan on both sides.
	(273, 88888, 0);
