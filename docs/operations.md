# Operations

Details for running a Tempo server. The short versions are in the [README](../README.md).

## Library scans

The server scans `MUSIC_DIR` when it starts, when music appears in it (see [Automatic updates](#automatic-updates)), every six hours, and whenever an admin asks, from the app's Settings screen or with `POST /scan`. Only one scan runs at a time; asking while one runs just reports it. `GET /scan` reports progress, see the [API reference](api.md#library-scans).

- **Incremental.** A scan remembers each file's size and modification time and reads only files that are new or changed, so a rescan of an unchanged library takes well under a second per few thousand files. Edited tags, durations and covers reach the library on the next scan and the track keeps its id.
- **Deleted files.** A track whose file is gone is marked missing: it disappears from lists, search and playlists, but its playlist entries are kept. If a file comes back at the same path, the track returns with the same id. Moving or renaming a file is not recognised: the old path goes missing and the new path is a new track.
- **Safety guards.** If `MUSIC_DIR` itself is missing, cannot be read, or holds no audio files while the library has tracks (a drive mounted at `MUSIC_DIR` that is not mounted, say), the scan fails and marks nothing missing; the server log names the folder and the OS error. Tracks inside a subfolder the scan could not read are left alone. A subfolder that can be read but is empty is not protected: if a drive mounted at a subfolder of `MUSIC_DIR` is unmounted and leaves an empty folder behind, its tracks are marked missing and hidden from lists and search. They come back with the same ids once the folder is populated again. A symlink whose target has gone is treated like an unavailable drive: its track is kept rather than marked missing.
- **Bad files.** Empty or corrupt files with an audio extension are skipped, counted as unreadable in the scan summary, and tried again on the next scan.
- **Stopping.** `SIGTERM` stops a running scan between two database writes. Whatever was stored is complete, and the next scan finishes the rest.

Supported formats: mp3, flac, m4a, m4b, ogg, opus.

### Automatic updates

New music does not need a manual scan.

- **Watcher.** The server watches `MUSIC_DIR` and every folder below it. When files are added, changed, removed or renamed, it waits until the folder has been quiet for 10 seconds (copying an album is one scan, not one per file, and a copy that never pauses is scanned after two minutes anyway), then scans only the folders that changed. The scan log line `scan started` lists them in `dirs`; a change in more than 200 folders at once scans everything instead. A new album is in the library about 10 seconds after the copy ends, plus the time to read its files. If a scan is already running, the changes wait for it and go in the next one. The watcher only reads, so a read-only mount works.
- **Schedule.** Every 6 hours the server scans everything, which is cheap because unchanged files are skipped. This catches what the watcher cannot see. Set `TEMPO_SCAN_INTERVAL` to change it (for example `30m` or `12h`), or `off` to turn it off.
- **When the watcher cannot start**, the server logs a warning that names the reason, and the schedule carries on. The reasons: the music folder is on a network filesystem (NFS or SMB), where the kernel does not report changes that another machine makes; the limit on watched folders was reached, which on Linux means raising `fs.inotify.max_user_watches` (one watch is needed per folder); too many open files or watchers (`fs.inotify.max_user_instances`); or the filesystem does not report changes at all. To check the mount type, run `stat -f -c %T /path/to/music` on the host. On `nfs` or `cifs`, rely on the schedule and lower `TEMPO_SCAN_INTERVAL` if six hours is too slow.
- **Safety.** A scan of a few folders keeps the guards above: it fails and marks nothing missing if `MUSIC_DIR` is unreadable or empty while the library has tracks, or if it would leave the library with no audio file at all. A folder that was removed or renamed marks the tracks under it missing, like a full scan.

## Artist photos

With artist photos on (see [Artist photos](../README.md#artist-photos)), the server keeps each photo as a file in `artist-photos/` next to the database (`/data/artist-photos` in Docker), named by the SHA-256 of its bytes, and records in the database which artist it belongs to and when the artist was looked up. A lookup runs on a goroutine of its own, one artist at a time, and starts when an admin turns the setting on or asks for a refresh, and after each library scan that ends well. It does nothing while the setting is off.

- **Results are remembered.** A photo is fetched again after half a year, or at once if its file is gone. An artist with no close match is looked up again after two weeks. A failure to reach Deezer is not remembered as "no photo": the artist is tried again at the next run.
- **A bad connection is cheap.** Each request gets 10 seconds and up to three attempts with a pause of 1 s, then 2 s (or the pause Deezer asks for in `Retry-After`, up to 30 s). A run stops after five failures in a row and says why in `last_error` of `GET /api/v1/artist-photos`.
- **Only Deezer's own addresses are used.** A photo is downloaded only from an `https` address on `dzcdn.net`, and a redirect elsewhere is refused. A download that is not a picture between 100 and 5000 pixels a side, or is over 4 MB, is dropped.
- **Cleaning up.** After a run, files that no record points at (a photo that was replaced) are deleted. Files in the folder that are not photos are never touched.

The schema upgrade that adds this (migration 11) adds the `artist_photos` table next to the `settings` table that holds the on/off choice, and like every upgrade it first copies the database to a `tempo.db.pre-v<N>.bak` file, named for the first migration it applies.

## Shutdown

On `SIGTERM` (for example `docker stop`) the server stops accepting connections and gives running requests up to 8 seconds to finish. Running transcodes are stopped at once and their partial files deleted.

## The database

The server keeps its database at `DB_PATH` (`/data/tempo.db` in Docker). SQLite runs in WAL mode, so the data directory must be on a local disk, not on NFS or SMB. The server logs a warning at startup when it is on a network filesystem. Besides tracks, the database holds accounts, session hashes, playlists, play history, assistant conversations, waveform peaks and every cover (once per distinct image).

### Schema upgrades

When a new release changes the database schema, the server first copies the database to `tempo.db.pre-v<N>.bak` in the same directory, then upgrades it. If the copy or the upgrade fails (a full disk, for example), the server exits with an error and the database is left as it was. The backup is a full copy of the database before the upgrade, so it is as large as the old database; delete it once you have checked the library.

To go back to the previous release: stop the server, replace `tempo.db` with the backup, delete `tempo.db-wal` and `tempo.db-shm` if they exist, then start the previous release.

Three upgrades are worth knowing about:

- **Incremental scanning.** The upgrade that adds it leaves every existing track without a stored file size and time, so the first scan after it reads each file once (and refreshes its tags, duration and cover); later scans skip unchanged files.
- **Covers stored once.** The upgrade that stores each cover once replaces the per-track copies of covers with one row per distinct image. A library that had ten tracks per album keeps about a tenth of the data, and a 526 MB database shrinks to roughly 50 MB. SQLite only hands that space back to the disk with `VACUUM`, which needs free disk about equal to the size of the database, in the data directory, on top of the backup the upgrade already wrote. The server checks first. If there is not enough room it logs a warning that names the space it needs, skips the `VACUUM`, and starts normally; the file then keeps the free space for new data until you compact it by hand, with the server stopped: `sqlite3 /data/tempo.db VACUUM`. The backup is named `tempo.db.pre-v6.bak` for a database that was at schema version 5, and `tempo.db.pre-v7.bak` for one at version 6. Thumbnails that older releases squashed into 256x256 are made again, with the right shape, for covers that are not square; the other thumbnails are kept.
- **Cover colours.** The upgrade that adds the colour of each cover (migration 12) only adds a column and an index to the `artwork` table, so it is as quick as an upgrade can be however large the library is. It does not look at the covers already stored: the server does that in the background after it starts, one cover at a time from its thumbnail (about 3 ms each with covers of 300 KB, measured on an Apple M3 Pro, so 10,000 albums take about half a minute), and logs `worked out the colour of covers stored before cover colours existed` when it is done. Until a cover has its turn, the tracks and albums that use it have no `accent` in the API and the app uses its own colour. A restart in the middle takes up where it stopped. Covers a scan stores are given theirs at once. The backup is named `tempo.db.pre-v12.bak` for a database that was at schema version 11.

### Damage from older scans

Older releases had a bug that saved some scan results under the wrong ids. A database scanned by an older release may keep this damage, and the upgrade does not repair it:

- The auto playlists (`2021-2026` and `Audiobooks`) may be missing tracks added after the first scan.
- Other playlists may hold stray tracks. Remove them by hand.
- A track that had no cover may show another file's cover.
