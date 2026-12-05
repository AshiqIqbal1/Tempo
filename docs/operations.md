# Operations

Details for running a Tempo server. The short versions are in the [README](../README.md).

## Library scans

The server scans `MUSIC_DIR` when it starts, and whenever an admin asks, from the app's Settings screen or with `POST /scan`. Only one scan runs at a time; asking while one runs just reports it. `GET /scan` reports progress, see the [API reference](api.md#library-scans).

- **Incremental.** A scan remembers each file's size and modification time and reads only files that are new or changed, so a rescan of an unchanged library takes well under a second per few thousand files. Edited tags, durations and covers reach the library on the next scan and the track keeps its id.
- **Deleted files.** A track whose file is gone is marked missing: it disappears from lists, search and playlists, but its playlist entries are kept. If a file comes back at the same path, the track returns with the same id. Moving or renaming a file is not recognised: the old path goes missing and the new path is a new track.
- **Safety guards.** If `MUSIC_DIR` itself is missing, cannot be read, or holds no audio files while the library has tracks (a drive mounted at `MUSIC_DIR` that is not mounted, say), the scan fails and marks nothing missing; the server log names the folder and the OS error. Tracks inside a subfolder the scan could not read are left alone. A subfolder that can be read but is empty is not protected: if a drive mounted at a subfolder of `MUSIC_DIR` is unmounted and leaves an empty folder behind, its tracks are marked missing and hidden from lists and search. They come back with the same ids once the folder is populated again. A symlink whose target has gone is treated like an unavailable drive: its track is kept rather than marked missing.
- **Bad files.** Empty or corrupt files with an audio extension are skipped, counted as unreadable in the scan summary, and tried again on the next scan.
- **Stopping.** `SIGTERM` stops a running scan between two database writes. Whatever was stored is complete, and the next scan finishes the rest.

Supported formats: mp3, flac, m4a, m4b, ogg, opus.

## Shutdown

On `SIGTERM` (for example `docker stop`) the server stops accepting connections and gives running requests up to 8 seconds to finish. Running transcodes are stopped at once and their partial files deleted.

## The database

The server keeps its database at `DB_PATH` (`/data/tempo.db` in Docker). SQLite runs in WAL mode, so the data directory must be on a local disk, not on NFS or SMB. The server logs a warning at startup when it is on a network filesystem. Besides tracks, the database holds accounts, session hashes, playlists, play history, assistant conversations, waveform peaks and every cover (once per distinct image).

### Schema upgrades

When a new release changes the database schema, the server first copies the database to `tempo.db.pre-v<N>.bak` in the same directory, then upgrades it. If the copy or the upgrade fails (a full disk, for example), the server exits with an error and the database is left as it was. The backup is a full copy of the database before the upgrade, so it is as large as the old database; delete it once you have checked the library.

To go back to the previous release: stop the server, replace `tempo.db` with the backup, delete `tempo.db-wal` and `tempo.db-shm` if they exist, then start the previous release.

Two upgrades are worth knowing about:

- **Incremental scanning.** The upgrade that adds it leaves every existing track without a stored file size and time, so the first scan after it reads each file once (and refreshes its tags, duration and cover); later scans skip unchanged files.
- **Covers stored once.** The upgrade that stores each cover once replaces the per-track copies of covers with one row per distinct image. A library that had ten tracks per album keeps about a tenth of the data, and a 526 MB database shrinks to roughly 50 MB. SQLite only hands that space back to the disk with `VACUUM`, which needs free disk about equal to the size of the database, in the data directory, on top of the backup the upgrade already wrote. The server checks first. If there is not enough room it logs a warning that names the space it needs, skips the `VACUUM`, and starts normally; the file then keeps the free space for new data until you compact it by hand, with the server stopped: `sqlite3 /data/tempo.db VACUUM`. The backup is named `tempo.db.pre-v6.bak` for a database that was at schema version 5, and `tempo.db.pre-v7.bak` for one at version 6. Thumbnails that older releases squashed into 256x256 are made again, with the right shape, for covers that are not square; the other thumbnails are kept.

### Damage from older scans

Older releases had a bug that saved some scan results under the wrong ids. A database scanned by an older release may keep this damage, and the upgrade does not repair it:

- The auto playlists (`2021-2026` and `Audiobooks`) may be missing tracks added after the first scan.
- Other playlists may hold stray tracks. Remove them by hand.
- A track that had no cover may show another file's cover.
