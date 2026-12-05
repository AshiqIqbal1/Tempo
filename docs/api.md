# API reference

The route table is in the [README](../README.md#api). This page covers what the table does not: the two route trees, error and list formats, covers, search and streaming quality.

## Two route trees

Every route that is not marked `/api/v1` in the README table exists twice: without a prefix (`GET /albums`) and under `/api/v1` (`GET /api/v1/albums`). Routes marked `/api/v1` in the table exist only there.

The two trees differ in how lists are shaped:

- Without a prefix, a list is a plain JSON array and pages with `limit` and `offset`.
- Under `/api/v1`, a list is an envelope with a cursor, described under [Pagination](#pagination).

`limit` is capped at 500 in both. Track `path` values are relative to `MUSIC_DIR`. JSON responses over 1 KB are gzip-compressed when the client sends `Accept-Encoding: gzip`.

A session token goes in an `Authorization: Bearer <token>` header. A token is never accepted in the URL, so streams and cover art need the header too.

## Errors

Errors use one shape, with the HTTP status set to match:

```json
{"error":{"code":"not_found","message":"Track not found."}}
```

An expired, revoked or unknown token gets `401` with the code `session_expired`. A response to a rate-limited request is `429` with a `Retry-After` header (seconds).

## Pagination

Under `/api/v1` every list answers one envelope:

```json
{"items":[{"album":"...","artist":"..."}],"next":"opaque-cursor"}
```

`next` is `null` on the last page. Pass it back as `?after=` to get the following page. `?limit=` defaults to 100 and is capped at 500. There is no `offset`: a page deep in the list costs the same as the first, and rows added or removed between two requests never repeat or skip an item. Two lists also do fixed work on every page: `/api/v1/artists` reads the whole artist index to merge tags under their lead artist, and `/api/v1/artists/tracks` first reads the artist tags that start with the name or with whitespace. A cursor that did not come from the same list is a 400.

| List | Order |
|------|-------|
| `/api/v1/tracks` | track id; best match first when `?q=` is given, see [Search](#search) |
| `/api/v1/tracks/search` | best match first, then title, then track id |
| `/api/v1/albums` | album title, then artist, compared byte by byte |
| `/api/v1/artists` | name, ignoring case; every artist is listed, and `?q=` keeps the names that contain the text |
| `/api/v1/artists/tracks?name=...` | album, title, id |
| `/api/v1/albums/tracks?album=...&artist=...` | track id |
| `/api/v1/playlists/{id}/tracks` | position in the playlist |

`/api/v1/tracks/shuffle` and `/api/v1/playlists` return all their results in one page (`next` is `null`).

## Covers

Each cover is stored once, however many tracks carry it, under the SHA-256 of its bytes. A track's JSON has `art_hash` (left out when it has no cover); tracks with the same cover have the same hash. `GET /api/v1/art/{hash}` returns the cover (`?size=full`, the default) or its thumbnail (`?size=thumb`). The hash names the content, so the response never changes: it has `ETag: "<hash>"` (`"<hash>-thumb"` for the thumbnail) and `Cache-Control: private, max-age=31536000, immutable`, and a request with a matching `If-None-Match` gets 304. `size` other than `full` or `thumb`, or a hash that is not 64 lower-case hexadecimal characters, is a 400; a hash nobody stored is a 404. The per-track routes serve the same bytes with an ETag too, but a track's cover can change, so they are not immutable.

Thumbnails fit in 256x256 and keep the cover's aspect ratio (a 1200x600 cover gets a 256x128 thumbnail); a cover smaller than that is not enlarged.

## Search

`GET /api/v1/tracks/search` and `GET /api/v1/tracks` read the same parameters. The unprefixed `/tracks/search` reads only `q` and `limit`, and returns a plain array.

| Parameter | Meaning |
|-----------|---------|
| `q` | Words to find in the title, artist, album or genre. A track must match every word |
| `artist`, `album`, `genre` | Words that must appear in that field |
| `year` | The year tag, from 1 to 9999 |
| `decade` | `1990` or `1990s` for 1990 to 1999 |
| `limit`, `after` | As on every list. A search defaults to 30 tracks, and a page is capped at 500 |

With neither `q` nor a filter, `/api/v1/tracks/search` returns an empty list and `/api/v1/tracks` returns every track in id order. With `q`, tracks come in order of relevance, ties broken by title and then id, and `after` keeps the order stable from page to page while the library changes. Without `q` they come in id order.

Matching ignores case, accents and apostrophes, so `beyonce` finds Beyoncé and `dont stop` finds Don't Stop Me Now. Letters that are not an accented form of another, such as Æ, ø and ß, are written as `ae`, `o` and `ss`. A title, artist or album that is the word, starts with it, or has it as a word ranks above one that has it inside a word, and a genre ranks below all of them. When no track matches every word at the start of a word, the search also accepts typos: a word of 5 or 6 letters may be one edit off (a letter changed, added, dropped, or two neighbours swapped), and a word of 7 or more two. Shorter words and the `artist`, `album` and `genre` filters must match exactly. A word of fewer than three characters is matched as plain text.

Search runs on an FTS5 index with the trigram tokenizer (`track_search`, created by migration 9), which the database keeps in step with the tracks table: a scan that adds, changes, deletes or restores a file updates it. It holds no text, only the index, and adds roughly 220 bytes per track. Typo matching reads every track that passes the filters, so it is the slow path: it only runs when no track matches well.

Measured on a generated library of 20,000 tracks (`go test -bench Search ./internal/db`, Apple M3 Pro), a page of 30 takes under 1 ms for an artist or an accented name, about 3 ms for several words, 20 ms for a common three-letter word, and 30 to 40 ms for a one-letter query, a typo or a query with no match. Migration 9 indexes 20,000 existing tracks in about 0.2 s and 100,000 in about 1.3 s, backup included.

The assistant's `search_library` tool uses the same index and ranking when it searches by words in the default order, so it also finds `beyonce` and `radiohed`. Its other orders (by year, by title, at random) and its filter-only searches keep their own query.

## Streaming quality

Add `?quality=` to a stream URL to save mobile data. The app does this for you, choosing a quality that matches the network a queue was built on (Settings > Streaming quality: Medium on mobile data and Original on Wi-Fi by default; the choices are kept across restarts). The server transcodes to Opus in Ogg with ffmpeg (already in the Docker image) and keeps your original files untouched.

| `quality` | Result |
|---|---|
| `original` (or no parameter) | The file as it is on disk |
| `high` | Opus 128 kbps |
| `medium` | Opus 96 kbps |
| `low` | Opus 64 kbps |

A lossy file already at or below the requested bitrate (say a 128 kbps MP3 asked for at `high`) is served as is, since re-encoding it would only lose quality. The first play streams while ffmpeg works; after that the result comes from a disk cache, with seeking. If ffmpeg is missing or fails, the original is served.

The cache is controlled by `TEMPO_TRANSCODE_CACHE_DIR`, `TEMPO_TRANSCODE_CACHE_MAX` and `TEMPO_TRANSCODE_CONCURRENCY`, see [Configuration](../README.md#configuration). Least recently played entries are removed first when the cap is reached. Extra requests beyond the concurrency limit wait up to 5 s, then get `503` with `Retry-After`. The cache always leaves 256 MB free on its disk, which it shares with the database by default. Each ffmpeg uses one thread. Measured on an Apple M3 Pro under Docker, a 4-minute track takes about 2 s and a 2-hour audiobook about a minute; slower servers take proportionally longer. Seeking during a first play waits until that transcode finishes.

## Waveforms

`GET /api/v1/tracks/{id}/waveform` answers `{"status":"ready","peaks":[...]}` with 120 peak levels from 0 to 255, for drawing a waveform. The server computes them with ffmpeg on the first request and keeps them in the database, so later requests are cheap. `peaks` is `null` unless `status` is `ready`. The other values are `pending` (the analysis is still running: the response is `202`, ask again shortly), `failed` and `unavailable` (no ffmpeg, or a file it cannot decode: `200`, and a client should fall back to a plain seek bar).

## Listening history

`POST /api/v1/history/plays` records one play of one track for the signed-in user: `{"track_id":7,"started_at":"2026-12-04T09:00:00Z","played_ms":31000,"source":"album"}`. Only `track_id` is required. `started_at` is an RFC 3339 time and defaults to now (it may not be more than 5 minutes ahead of the server), `played_ms` defaults to 0 and `source` is a short label such as `album` or `search`, up to 32 bytes. The reply is `201` with the id of the stored play, and a track that does not exist is a `404`. The assistant reads these plays when a user asks about their listening history, only the asking user's own.

## Voice commands

`POST /api/v1/voice/resolve` takes `{"text":"play munbe vaa"}`, what a phone's speech recognizer heard, and answers with the action to carry out, what it chose, a confidence from 0 to 100 and the runner-up's score, or `{"match":false,...}` when it is not a command it owns or nothing in the library is close. It changes nothing and needs no assistant. The actions, the scores and the log line are described in [Voice commands](voice.md).

## Library scans

`GET /scan` (admin only) reports what the scans are doing:

```json
{"scan":{"state":"completed","trigger":"api","started_at":"...","finished_at":"...","summary":{"seen":0,"unchanged":0,"added":0,"updated":0,"restored":0,"missing":0,"unreadable":0}},
 "state":"idle","progress":{"seen":0,"unchanged":0,"added":0,"updated":0,"restored":0,"missing":0,"unreadable":0},
 "last_run_at":"...","last_error":null}
```

`state` is `running` or `idle`. `progress` holds the counts of files seen, unchanged, added, updated, restored, missing and unreadable: live while a scan runs, the last scan's counts when idle. `last_run_at` is when the last scan finished and `last_error` is a short message if it failed (the details are in the server log); both are `null` when there is nothing to report, and a scan that ends well clears the error. The `scan` object is the running scan or the last one: its `state` is `idle`, `running`, `completed`, `failed` or `canceled`, `trigger` says what started it (`startup`, `api`, `watcher` or `schedule`), and `error` and `finished_at` appear when they apply.

`POST /scan` starts an incremental scan, or reports the one already running: `{"status":"scan started"}` or `{"status":"already scanning"}`, with the same fields as `GET /scan`. How scans behave, including the watcher and the schedule, is described in [Operations](operations.md#library-scans).
