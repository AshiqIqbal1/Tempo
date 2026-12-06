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

- **Two-step verification.** The upgrade that adds it (migration 13) only creates three tables, `user_mfa`, `mfa_backup_codes` and `mfa_challenges`, so it is instant however large the library is. An account without a row in `user_mfa` has two-step verification off, so no existing account changes behaviour and nobody is asked to set it up. The backup is named `tempo.db.pre-v13.bak` for a database that was at schema version 12. Going back to a release before it means restoring that backup, as described above, which drops every account that set up two-step verification since: an older release refuses to open a database whose schema it does not know.

### Damage from older scans

Older releases had a bug that saved some scan results under the wrong ids. A database scanned by an older release may keep this damage, and the upgrade does not repair it:

- The auto playlists (`2021-2026` and `Audiobooks`) may be missing tracks added after the first scan.
- Other playlists may hold stray tracks. Remove them by hand.
- A track that had no cover may show another file's cover.

## Two-step verification

How to set up, recover and back up two-step verification is in the [README](../README.md#two-step-verification). This is what the server keeps and how it behaves.

**What is stored.** One row per account in `user_mfa` holds the authenticator secret encrypted with AES-256-GCM (a fresh random nonce each time, the account id bound into the encryption), the id of the key that encrypted it, whether it was confirmed, the newest code step that was accepted, and the wrong-code count and lock. `mfa_backup_codes` holds only the SHA-256 of each backup code, and a used code is marked, not deleted. `mfa_challenges` holds the short-lived sign-in tokens, again only as hashes. All three are deleted with the account. No secret, code, link or key is written to the log.

**The key id** is the first 8 bytes of a SHA-256 over a fixed label and the key, in hexadecimal. It tells the server which key opens a row without revealing the key. At startup the server compares the key ids of the accounts that have two-step verification on with the keys it has, and refuses to start if one is missing, so a lost or changed key is reported once, at the start, instead of failing account by account.

**Codes.** A code is six digits, SHA-1, 30 seconds, as every authenticator app expects. The server accepts the current 30 second step and the one before and after it, which allows about 30 seconds of difference between the phone's clock and the server's. The server's clock is the reference. A code is refused if a code of the same or a later step was already accepted for that account, so a code works once, and a clock that jumps backwards cannot make used codes work again: it refuses good codes until the clock catches up. Those refusals are not counted as wrong codes, so a server clock that was stepped back never locks anyone out, and the server logs `a two-step code was refused because the server clock is behind the newest code it accepted` for each one. Backup codes do not depend on the clock. If sign-in codes are refused for everyone, check the server's time first.

**Limits.** A sign-in that has passed the password waits five minutes for its code, and takes five wrong codes before it is dead. An account may have five such waits at a time; a sixth replaces the oldest. A setup that has not been confirmed within 15 minutes has to be started again. Ten wrong codes in a row, counted over every place a code is asked for, lock the account's codes for 15 minutes, doubling each time up to 24 hours, and a right code resets the count and the lock length. The lock is in the database, so it survives a restart. The wrong code that starts a lock is logged once at warning level, `two-step verification locked after repeated wrong codes`, with the user id and the address, and never the code: a lock on an account whose owner was not typing is someone guessing with the password, and the fix is to change the password too (`tempo admin reset-mfa --unlock USERNAME` ends only the lock).

**Required for administrators.** `TEMPO_MFA_REQUIRE_ADMIN=true` is read once when the server starts, so it is the same for the whole life of the process, and an unreadable value stops the server instead of leaving it off. It is not stored: it adds no table and no column, and turning it on or off changes no data. The restriction is made in one place, on every request that has a session, from the role and from whether two-step verification is on, which the server reads in the same statement that finds the session. Because of that, an admin who is signed in when the switch is turned on is restricted from the next request, an account that became an admin since it signed in is restricted too, and finishing the setup lifts the restriction for the next request, with nothing to get out of step with the confirmation. A request that is already past the check when something changes finishes, and the next one is decided again.

Two actions are decided again inside the database transaction that carries them out, because they could otherwise be decided on something that is no longer true. Turning two-step verification off is refused for an admin on the role the transaction reads, without counting or using any code. An administrator's reset of someone else is carried out only if the acting session is still a live session of an enabled admin and, while the switch is on, that admin still has two-step verification on; the password check that comes first takes long enough for that to change. At startup the server logs `two-step verification is required for administrators` with the number of admins who can sign in and have not set it up, and names nobody. An administrator's reset is logged as `two-step verification reset by an administrator` with the acting admin's user id and the target's, and a wrong password for it is logged as a warning with the same two ids. Neither carries a password or a code.

**Recovery from the server.** `tempo admin reset-mfa USERNAME` and `tempo admin reset-mfa --all` delete the setup, the backup codes, the pending sign-in tokens and the lock, and end the sessions of the accounts they reset, in one transaction. They run in the server's environment, and the key settings (`TEMPO_MFA_KEY`, `TEMPO_MFA_KEY_FILE`) are ignored when the command opens the database, so the command works when the key is gone. Any other setting that is invalid stops them, as it stops the server. An account that has no setup at all, finished or half-finished, is left alone, sessions included. `tempo admin reset-password` ignores the key settings as well, so a bad key setting does not stop a password reset.
