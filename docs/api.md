# API reference

The route table is in the [README](../README.md#api). This page covers what the table does not: the two route trees, error and list formats, covers, search, streaming quality and [two-step verification](#two-step-verification).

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

## Two-step verification

Two-step verification is optional and per account: a six digit code from an authenticator app (TOTP, SHA-1, 30 seconds) after the password, and ten single-use backup codes. How to set it up and recover from losing it is in the [README](../README.md#two-step-verification); this is the contract. All of these routes exist under `/api/v1` only. Codes are always JSON strings, never numbers, so a leading zero survives. Spaces and hyphens in a code are ignored (`123 456`, `123-456`), and a backup code may be typed in any case, with or without its dashes.

### Signing in

`POST /api/v1/login` (and `POST /login`) behaves as before for an account without two-step verification: `200` with `{"token","expires_at","user"}`. For an account that has it, a right password gets no token. It gets `401` with a challenge beside the error:

```json
{"error":{"code":"mfa_required","message":"This account uses two-step verification. Update the Tempo app to sign in."},
 "mfa_token":"R2f...","mfa_expires_at":"2026-12-04T09:05:00Z"}
```

The reply is `Cache-Control: no-store`. The challenge is not a session. It lasts five minutes, takes five wrong codes, and is used up by the first right one. A wrong password is the same `401 invalid_credentials` for every account, so nothing says whether an account has two-step verification. An account that has it never gets a session without the code: if the server cannot check codes (no key, see the README), the answer is `503 mfa_unavailable`. That holds for a sign-in that checked the password just before two-step verification was turned on, too: its session is written only while the account still has it off, and otherwise the sign-in gets the challenge.

`POST /api/v1/login/mfa` takes `{"mfa_token":"...","code":"123456","device_name":"Pixel 8"}`, or `backup_code` in place of `code` (a backup code is also accepted in `code`; `backup_code` takes only backup codes), and answers with the same `200 {"token","expires_at","user"}` as a password sign-in. Send `code` or `backup_code`, not both. An expired, used, dead, malformed or unknown `mfa_token`, and one whose account was disabled, deleted or reset since the password step, all get the same `401 mfa_challenge_expired`, and the person enters the password again.

### Routes that need a session

| Route | Body | Reply |
|-------|------|-------|
| `GET /api/v1/me/mfa` | none | `{"enabled":true,"enabled_at":"...","backup_codes_remaining":10,"required":false}`. `enabled_at` is `null` while it is off. `required` is true for an admin while the server [requires two-step verification of administrators](#required-for-administrators), which is when it cannot be turned off, and `enrollment_required` is `required` while it is not on: the admin has to set it up before using anything else. An admin who has not set it up may call this route, so a client can open its setup screen with it. Never a key, a link or a code. |
| `POST /api/v1/me/mfa/enroll` | `{"password":"..."}` | `200 {"secret","uri","expires_at"}`: the key as upper case base32 without padding, the `otpauth://totp/Tempo:<user>?secret=...&issuer=Tempo&algorithm=SHA1&digits=6&period=30` link, and when the setup times out (15 minutes). `Cache-Control: no-store`. It turns nothing on. Asking again replaces the key. |
| `POST /api/v1/me/mfa/enroll/confirm` | `{"code":"123456"}` | `200 {"backup_codes":[...10 strings]}`, once, `Cache-Control: no-store`. A code from the authenticator only; a backup code never confirms. Turns it on and ends every other session of the account in the same step: if they cannot be ended, nothing is turned on (`500`), no codes are shown, and the same code works on a retry. |
| `POST /api/v1/me/mfa/backup-codes` | `{"password":"...","code":"..."}` | `200 {"backup_codes":[...10 strings]}`, once, `Cache-Control: no-store`. The old codes stop working in the same moment. The code may be a TOTP code or a backup code. |
| `POST /api/v1/me/mfa/disable` | `{"password":"...","code":"..."}` | `204`. Deletes the key and the backup codes and ends every other session in the same step: if they cannot be ended, it stays on (`500`) and the same code works on a retry. The code may be a TOTP code or a backup code. For an admin while two-step verification is required of administrators it is `403 mfa_required_by_policy`, before the password and the code are looked at. |

There is no way to read the backup codes again; only how many are left. The current session is never ended by these routes.

`mfa_enabled` (true or false) is a field of every `user` object the API returns: the sign-in replies, `GET /me` and `GET /users`. It is true only once the setup is confirmed. `mfa_enrollment_required` is present, and true, only for an admin the server restricts, see [Required for administrators](#required-for-administrators).

### Required for administrators

When the operator sets `TEMPO_MFA_REQUIRE_ADMIN=true` (see the [README](../README.md#requiring-it-for-administrators)), an admin who has not set up two-step verification is restricted. The server decides this on every request, from the role and the setup state it reads together with the session, in both route trees:

- Every route answers `403` with the code `mfa_enrollment_required`, except `GET /api/v1/me/mfa` (the status, which the app's setup screen opens with), `POST /api/v1/me/mfa/enroll`, `POST /api/v1/me/mfa/enroll/confirm`, `GET /me` (and `GET /api/v1/me`) and `POST /logout` (and `POST /api/v1/logout`). A route that is not on that list is restricted, so a new route is restricted by default.
- The `user` object of the sign-in reply, of `GET /me`, and of `POST /users`, `PATCH /users/{id}` and `GET /users` carries `"mfa_enrollment_required": true` for such an admin. The key is absent for everyone else, including every regular user and every admin who has set it up.
- Confirming the setup lifts the restriction for the next request, with the same session. The server applies it to sessions that were open before the switch was turned on, and lifts it for them when the switch is turned off. It never changes stored data.
- Regular users are not affected in any way.

`POST /api/v1/users/{id}/mfa/reset` is for an admin whose authenticator and backup codes are lost: the acting admin sends `{"password":"..."}` with their own password, and the account's two-step verification, backup codes and pending sign-ins are deleted and all of its sessions end, in one step. The password, role and disabled state are not changed, so a disabled account can be reset too. The reply is `204`. It is the acting admin's authority that is checked a second time inside that step: if the acting session ended, the account was disabled or demoted, or (while the switch is on) the acting admin's own two-step verification went, in the time the password check took, nothing is reset and the answer is `401 session_expired`, `403 forbidden` or `403 mfa_enrollment_required`. Other answers: `400` for a missing password or an id that is not a number, `401 invalid_credentials` for a wrong password (counted against the sign-in limits, so after ten wrong ones in a minute `429 rate_limited`), `404` for an account that does not exist, and `409 mfa_not_enabled` for an account that has nothing set up, or whose setup was started and not confirmed, in which case nothing is changed and none of its sessions end. Refusals that suggest a misused session or a guessed password are logged by the server as warnings with the two account ids and a reason.

After a reset the account can set it up again with its password alone, so whoever knows that password and gets there first holds the account. If the password may be known to anyone else, set a new one first (`PATCH /users/{id}` with `{"password":"...","admin_password":"your password"}`, which also ends the account's sessions) and reset after that. An admin cannot reset their own account: it is `403 forbidden`, or `403 mfa_required_by_policy` while the switch is on, before any password is checked.

Two other admin actions ask for the acting admin's own password in the same way, so that a stolen admin session cannot make itself a password it knows and then use it for the reset above: `POST /users` with `"role":"admin"` and `PATCH /users/{id}` with a `"password"` (for any account, including the admin's own). The field is `admin_password`, because `password` in those bodies is the new account's or the new password. It is checked by the same code as the reset: `400` when it is missing or too long, `401 invalid_credentials` when it is wrong, and `429 rate_limited` after ten wrong ones in a minute, counted with the sign-in limits. Nothing is created or changed when it is refused, and the refusal is logged as a warning, `an administrator's account change was refused`, with the `action` (`create_admin` or `set_password`), the `reason` (`wrong_password` or `rate_limited`), the acting admin's id, the target's id (0 when making an account) and the client address, never a password. Making a regular user and disabling or enabling an account need no password. `PATCH` has no `role`, so an existing account cannot be promoted.

### One counter for every code

Every place a code is checked (the sign-in, the confirmation, turning it off and replacing the backup codes) goes through one check and one failure count per account, kept in the database. Ten wrong codes in a row, from any mix of them, lock all of them for 15 minutes, doubling to 24 hours for as long as the guessing goes on, and a right code resets it. The wrong code that makes the tenth is answered as a wrong code; the next one gets `429 mfa_locked` with `Retry-After`, even if it is right. A code that was accepted is refused the next time, wherever it is sent. A wrong password on a route that asks for one counts against the sign-in rate limits and never against the code count, and an empty, over-long or non-string code is a `400` before anything is counted.

### Errors

| Status | `error.code` | When |
|--------|--------------|------|
| 400 | `bad_request` | A missing, empty, over-long (more than 64 bytes) or non-string code; both `code` and `backup_code`; a missing password or challenge |
| 401 | `mfa_required` | The password was right and a code is needed. Carries `mfa_token` and `mfa_expires_at` |
| 401 | `invalid_code` | A wrong, replayed or malformed code. The message suggests checking the phone's clock |
| 401 | `mfa_challenge_expired` | The challenge is expired, used, dead, unknown or no longer valid |
| 401 | `invalid_credentials` | The password asked for again is wrong |
| 403 | `mfa_enrollment_required` | An admin whom the server requires to use two-step verification has not set it up, and the route is not one of the few they may use |
| 403 | `mfa_required_by_policy` | An admin turned off, or reset, their own two-step verification while it is required of administrators |
| 409 | `mfa_already_enabled` | Starting or confirming when it is already on |
| 409 | `mfa_not_enabled` | Disabling or replacing backup codes when it is off, or resetting an account that has nothing set up or whose setup is not finished |
| 409 | `mfa_no_pending_enrollment` | Confirming without having started |
| 409 | `mfa_enrollment_expired` | Confirming more than 15 minutes after starting |
| 429 | `mfa_locked` | Ten wrong codes in a row. `Retry-After` says how many seconds are left |
| 429 | `rate_limited` | The per-address limit of the code step, or too many wrong passwords |
| 503 | `mfa_unavailable` | The server has no key, or this account's key cannot be read. Nothing is skipped |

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
| `/api/v1/playlists/{id}/tracks` | position in the playlist; a smart playlist uses its own order, see [Smart playlists](#smart-playlists) |

`/api/v1/tracks/shuffle` and `/api/v1/playlists` return all their results in one page (`next` is `null`).

## Covers

Each cover is stored once, however many tracks carry it, under the SHA-256 of its bytes. A track's JSON has `art_hash` (left out when it has no cover); tracks with the same cover have the same hash. `GET /api/v1/art/{hash}` returns the cover (`?size=full`, the default), its thumbnail (`?size=thumb`) or the cover scaled to the width a screen needs (`?w=512`, see below). The hash names the content, so the response never changes: it has `ETag: "<hash>"` (`"<hash>-thumb"` for the thumbnail) and `Cache-Control: private, max-age=31536000, immutable`, and a request with a matching `If-None-Match` gets 304. `size` other than `full` or `thumb`, or a hash that is not 64 lower-case hexadecimal characters, is a 400; a hash nobody stored is a 404. The per-track routes serve the same bytes with an ETag too, but a track's cover can change, so they are not immutable.

Thumbnails fit in 256x256 and keep the cover's aspect ratio (a 1200x600 cover gets a 256x128 thumbnail); a cover smaller than that is not enlarged.

### Covers at the width of a screen

A thumbnail of 256 pixels is sharp for a list row but not for a card or a full-width banner, which a phone draws at 400 to 1000 pixels. `?w=` on `GET /api/v1/art/{hash}`, and on the per-track `GET /tracks/{id}/art` and `GET /api/v1/tracks/{id}/art`, asks for the cover at the width the screen needs, so the app downloads what it shows and no more.

- **Steps.** `w` is a whole number of pixels, taken up to the next step of 256, 512, 768, 1024 or 1536. Anything above 1536 gets 1536, so a client cannot make the server keep a variant of every width. A `w` that is not a whole number of at least 1 (`abc`, `0`, `-1`, `1.5`) is a 400, and an empty `w` is no `w`. `w` wins over `size`.
- **What comes back.** The cover scaled down so that its longest side is the step, in its own aspect ratio, as a JPEG at quality 85. Step 256 is the stored thumbnail, byte for byte. A cover whose longest side is not more than the step is never enlarged or re-encoded: the response is the cover as it is, with its own type and the `ETag` of the full cover. A 640 pixel cover therefore comes back as the original for every step from 768 up, and scaled down for 512.
- **Caching.** The hash route answers with `ETag: "<hash>-w512"` (the step in the name) and the same immutable `Cache-Control` as the other sizes. The per-track routes use the same `ETag` and the finite lifetime they always had. A client that keeps images by address (the app does) keeps one entry per step, so a small variant is never served in place of a larger one.
- **Older servers.** A server from before `w` ignores it and sends the full cover, which is sharp, only larger. The app works with both.
- **Cost.** A variant is made the first time it is asked for, in about 14 ms for a 640 pixel cover (measured on a library of 925 covers), at most four at a time, and shared between requests that arrive together. The server keeps the most recently used ones in memory, up to 32 MB (about 500 variants at 512 pixels), and makes them again after a restart. Nothing is added to the database and no upgrade is needed.

## Cover colour

A track's JSON also has `accent`, the dominant colour of its cover as `#RRGGBB` in upper-case hex (`"accent":"#C81E1E"`), for the app to tint its player with. An album in `GET /albums` and `GET /api/v1/albums` has the `accent` of the cover of its first track (`first_track_id`). Every route that returns tracks sends it: the lists, search, shuffle, an album's, an artist's and a playlist's tracks (smart playlists too), and the `tracks` of a voice command and the cards and play actions of the assistant, which carry it beside `id` and `title`.

The field is left out when there is nothing to send: the track has no cover, or its cover has no colour worth using (a greyscale, near black or near white cover, or one whose colour is a few stray pixels), or its colour has not been worked out yet. The app then uses its own colour. The server works the colour out once per cover, when the cover is first stored, and not per request:

1. The cover's 256 pixel thumbnail (or the cover itself when there is no usable thumbnail) is scaled to at most 48 pixels on its longest side.
2. Transparent pixels, nearly grey pixels (saturation under 16%) and nearly black pixels (brightness under 16%) are dropped.
3. The rest vote for one of 24 hue buckets of 15 degrees, each with a weight of saturation squared times closeness to mid lightness, so a vivid subject on a white or black background, or a small vivid area on a large muted one, wins.
4. The bucket with the most weight, counting half of each neighbour so that a hue on the edge between two buckets is not split, gives the colour: the weighted mean of its pixels.

The result depends only on the cover's bytes, and the same cover always gives the same colour. A library upgraded from an older release gets the colours of its stored covers in the background after the server starts, so a track's `accent` can be missing for a while after the upgrade; see [the database](operations.md#schema-upgrades).

## Artist photos

An artist in `GET /artists` and `GET /api/v1/artists` has `photo_hash` when the server has a photo of them (left out otherwise). `GET /api/v1/artist-photos/{hash}` returns the photo. Like a cover, it is named by the SHA-256 of its bytes, so it has `ETag: "<hash>"` and `Cache-Control: private, max-age=31536000, immutable`, a matching `If-None-Match` gets 304, a hash that is not 64 lower-case hexadecimal characters is a 400 and a hash nobody stored is a 404. Any signed-in user may fetch a photo. Every spelling of an artist's name that differs only in case or spacing shares one photo.

The server fetches photos from Deezer only after an admin turns that on, because it sends artist names there; see [Artist photos](../README.md#artist-photos). The three admin routes read and change that setting:

- `GET /api/v1/artist-photos` answers `{"enabled":false,"state":"idle","artists":120,"found":80,"missing":15,"pending":25,"last_run_at":null,"last_error":null}`. `artists` is how many artists the app lists; `found` have a photo, `missing` were looked up and have none, `pending` are still to look up. `state` is `running` while a lookup is in progress.
- `PUT /api/v1/artist-photos` with `{"enabled":true}` or `{"enabled":false}` saves the setting and answers with the same body. Turning it on starts a lookup in the background and answers at once. Any other body is a 400.
- `POST /api/v1/artist-photos/refresh` looks up the artists that have no photo or an old result and answers with the same body, plus `"status":"refresh started"` or `"status":"already running"`. It is a 409 with the code `artist_photos_off` while the setting is off, and nothing is sent.

On a server built without the photo service these three answer 503 and no photo is found.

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

## Smart playlists

A smart playlist fills itself from rules, and is worked out again each time it is read, so it is always current. Nothing is added to it by hand. `GET /api/v1/playlists` lists them with the other playlists, and `GET /api/v1/playlists/{id}/tracks` reads one the way it reads any playlist: the same `{"items":[...],"next":"..."}` envelope, `limit` and `after`. The unprefixed routes do not know smart playlists and never list them.

A smart playlist in the list has `"smart":true`. An ordinary playlist has no `smart` key. A smart playlist you made also has its `rules`, so an editor can show them. The built-in ones have `"builtin":true` instead, no `rules`, and a negative `id`. `track_count` is how many tracks it holds now.

### Built-in playlists

Every account has these, and no one can rename, edit or delete them (`403`, code `smart_playlist_built_in`). They read your own plays only.

| `id` | Name | Tracks |
|------|------|--------|
| `-1` | Recently added | The 100 newest tracks |
| `-2` | Most played | The 100 tracks you played most, most first |
| `-3` | Never played | Tracks you never played, newest first |
| `-4` | Audiobooks | Tracks under the audiobook folders, in path order. Listed only once an admin sets folders, see below |
| `-1990`, `-2000`, ... | `1990s`, `2000s`, ... | Tracks from that decade. There is one for each decade the library has a track from, and the id is the first year of the decade, negated |

### Your own

`POST /api/v1/smart-playlists` saves one: `{"name":"Unheard 90s","rules":{"decade":1990,"max_plays":0}}` answers `201` with the playlist as the list shows it. `rules` is required and may be empty, which keeps every track. `PATCH /api/v1/smart-playlists/{id}` renames it, replaces its rules, or both (`{"name":"..."}`, `{"rules":{...}}`). `DELETE /api/v1/playlists/{id}` deletes it. The name follows the playlist rule: one name once per person, smart or not (`409`). A body with a field the API does not know is a `400` that names it, so a misspelled rule is never saved as a playlist that means something else.

`POST /api/v1/smart-playlists/preview` takes `{"rules":{...}}` and answers `{"count":12}`, the number of tracks those rules keep for you, without saving anything.

Adding a track to a smart playlist or removing one is refused for everyone, an admin included, with `403` and the code `smart_playlist_read_only`. Change its rules instead. Another person's smart playlist is a `404`, the same as an id that does not exist.

### Rules

Every rule that is set must match (they combine with AND). A rule left out, or at its zero value, is not set.

| Rule | Keeps |
|------|-------|
| `artist`, `album`, `genre` | Tracks whose tag contains the text, ignoring case and accents, like the filters of `GET /api/v1/tracks` |
| `year` | One year |
| `year_min`, `year_max` | A range of years, either end optional. A track with no year is never inside a range that has an end |
| `decade` | `1990` for 1990 to 1999 |
| `played_within_days` | Tracks you played in the last N days |
| `min_plays`, `max_plays` | Tracks you played at least or at most N times. `"max_plays":0` is tracks you never played |
| `liked` | Tracks in your playlist called `Liked Songs`, the one "like this" adds to |
| `added_within_days` | Tracks that joined the library in the last N days |
| `order` | `recently_added`, `most_played` or `random`. Left out, tracks come in library order (track id) |
| `limit` | Keep the first N tracks of the order (at most 5000). `0` keeps them all |

The tag rules use the track query that search and the track list use, so they match the same tracks. A track whose file is missing is never listed or counted. `most_played` puts the track with the latest play first among equals. `random` is a new shuffle each time you open the playlist, and the pages of one walk through it are one shuffle, so no track repeats.

A track's date added is the time a scan first found its file. For tracks stored before smart playlists existed it is the file's modification time, or the time of the scan that read it, or unknown (the oldest) when neither was stored.

Because a smart playlist is worked out for each page, its `after` cursor holds a position in the list rather than a key. A track added or played between two pages can shift the rest of the list by one place.

### Audiobook folders

The Audiobooks playlist reads the folders an admin lists, and has none until they do: nothing is assumed. `GET /api/v1/settings/audiobook-folders` shows them and `PUT /api/v1/settings/audiobook-folders` replaces them: `{"folders":["Books/Piranesi","Books/Project Hail Mary"]}`. Each is a folder inside `MUSIC_DIR`, written with forward slashes and relative to it (not an absolute path, not `..`, not the music folder itself); the server cleans them and drops repeats, and at most 50 are kept. An empty list takes the Audiobooks playlist away. Both routes are for admins. The shared `Audiobooks` auto playlist that a scan fills is a separate, ordinary playlist and is not changed by this setting.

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

`POST /api/v1/voice/resolve` takes `{"text":"play munbe vaa"}`, what a phone's speech recognizer heard, and `"voice":true` when it was heard in voice mode (the only place a title with no play word is played), and answers with the action to carry out, what it chose, a confidence from 0 to 100 and the runner-up's score, or `{"match":false,...}` when it is not a command it owns or nothing in the library is close. When two or three songs are as near as each other, the action is `choose_song` and `tracks` holds the songs to ask about, which the app plays only once one is picked. It changes nothing and needs no assistant. The actions, the scores and the log line are described in [Voice commands](voice.md).

## Library scans

`GET /scan` (admin only) reports what the scans are doing:

```json
{"scan":{"state":"completed","trigger":"api","started_at":"...","finished_at":"...","summary":{"seen":0,"unchanged":0,"added":0,"updated":0,"restored":0,"missing":0,"unreadable":0}},
 "state":"idle","progress":{"seen":0,"unchanged":0,"added":0,"updated":0,"restored":0,"missing":0,"unreadable":0},
 "last_run_at":"...","last_error":null}
```

`state` is `running` or `idle`. `progress` holds the counts of files seen, unchanged, added, updated, restored, missing and unreadable: live while a scan runs, the last scan's counts when idle. `last_run_at` is when the last scan finished and `last_error` is a short message if it failed (the details are in the server log); both are `null` when there is nothing to report, and a scan that ends well clears the error. The `scan` object is the running scan or the last one: its `state` is `idle`, `running`, `completed`, `failed` or `canceled`, `trigger` says what started it (`startup`, `api`, `watcher` or `schedule`), and `error` and `finished_at` appear when they apply.

`POST /scan` starts an incremental scan, or reports the one already running: `{"status":"scan started"}` or `{"status":"already scanning"}`, with the same fields as `GET /scan`. How scans behave, including the watcher and the schedule, is described in [Operations](operations.md#library-scans).
