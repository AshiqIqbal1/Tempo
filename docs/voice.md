# Voice commands

Voice commands run on the server without the assistant: no model, no key, nothing sent anywhere. The app sends what its speech recognizer heard to `POST /api/v1/voice/resolve`, and the server answers with what to do and how sure it is. When it has no answer, the app hands the request to the [assistant](assistant.md).

The app tries three things in order: the exact phrases it handles on the phone (pause, next, previous, shuffle), then this endpoint, then the assistant.

## What it understands

| Say | Action |
|-----|--------|
| `play munbe vaa`, `play get lucky by daft punk`, `put on abbey road` | `play_song`, `play_album`, `play_artist` or `play_playlist`, whichever the name is |
| `play the album abbey road`, `play songs by queen`, `play my gym playlist` | the same, when you say which kind it is |
| `shuffle my chill vibes playlist`, `play the beatles on shuffle` | the same, with `"shuffle":true` |
| `play get lucky next`, `play get lucky after this` | `play_next` |
| `add instant crush to the queue`, `queue up come together` | `add_to_queue` |
| `clear the queue` | `clear_queue` |
| `what's playing`, `what song is this` | `what_is_playing`: the app answers from its player |
| `like this song` | `like`: add the playing track to your playlist `Liked Songs`, which the app creates the first time |
| `add this to my road trip playlist` | `add_to_playlist`, only to a playlist of yours (a shared playlist is read only) |

Filler such as "hey tempo", "can you please" and "for me" is ignored. It stays with the assistant when you ask for a mood ("something relaxing"), music like something, a genre ("some jazz"), a decade, your listening history, or anything that is not a music command. A bare genre or mood word that is exactly the name of a song, an album or a playlist ("play happy") still plays it.

## The answer

```json
{"match":true,"action":"play_song","confident":true,"confidence":100,"runner_up":0,
 "name":"Munbe Vaa","subtitle":"A. R. Rahman","mode":"replace","total":1,
 "tracks":[{"id":12,"title":"Munbe Vaa","artist":"A. R. Rahman","album":"Sillunu Oru Kaadhal","year":2006,"seconds":331}]}
```

`tracks` holds at most 100 tracks to play or queue, and `total` how many there are. A track has `accent`, the colour of its cover as `#RRGGBB`, when its cover has one (see [Cover colour](api.md#cover-colour)). `mode` is `replace`, `next` or `append`. `playlist_id` is the playlist to play or to add to (`0` for a like when there is no `Liked Songs` yet). The server changes nothing: the app carries the action out, and can undo it.

When nothing matches the reply is `{"match":false,"confident":false,"confidence":0,"runner_up":0}` with status 200. The body is `{"text":"..."}`, at most 300 characters. The route needs a session, answers 503 `voice_unavailable` if the server was started without it, and never reads another user's playlists.

## How sure it is

Every candidate gets a score from 0 to 100. The best score is `confidence` and the best score of a different thing is `runner_up`.

| Score | Means |
|-------|-------|
| 100 | the same name, ignoring case, spacing, accents and punctuation (`munbevaa` is `Munbe Vaa`) |
| 99 | the same song with a note after the title, `Get Lucky (Radio Edit)` |
| 95 | the same sound spelled differently (`moonbay vaa`, `mumbai vaa`) |
| 62 to 98 | a typo or two (the share of letters that differ is taken off), or part of a longer name (the more of it you said, the higher) |
| under 65 | not a match |

The answer is `confident` when `confidence` is at least 85 and at least 10 ahead of `runner_up`. Two songs with the same title by different artists both score 100, so that is never confident. Between 65 and the bar the app still plays its best guess, says what it chose and offers Undo. Under 65 the assistant gets the request. A song on two albums, or with and without a note, counts as one song, and a song and its album of the same name count as one thing.

The three numbers are constants at the top of `backend/internal/voice/voice.go`: `ConfidentScore` (85), `ConfidentMargin` (10) and `MinScore` (65).

## How names are matched

The search index (the same trigram index the search uses) finds every track that has the words in it, and those names are scored. If that settles it, that is the answer. Otherwise the server compares every name in the library by spelling (edits, with a short name allowed none) and by sound (a loose phonetic key made for names from Tamil, Hindi or Arabic written in English letters). The names are read once and kept until the library changes, so only the first such lookup after a scan reads them.

Before any comparison, both what was said and the library's name are written the way they are spoken. `Mr.`, `Mrs.`, `Dr.`, `Jr.`, `Sr.` and `vs.` become mister, missus, doctor, junior, senior and versus (whole words only), and `&` becomes and, so the song `Aye Mr. Minor!` is the same name as "aye mister minor" or "aye mr minor". A name that had an abbreviation is also compared as it is written, and the better score counts, so spelling a word out only ever adds a match.

A second phonetic key ignores an h that starts a word before a vowel, so "hey", "ay", "aye" and "eye" have one sound, as do "hai" and "ai". Two names whose second keys are equal score 95, the same as any other same-sound pair. The second key is only compared for being equal: the first key keeps the h and the edits it allows. A recognizer that writes "hey mister minor" for `Aye Mr. Minor!` scores 95, a clear match, where the two spellings were too far apart to score at all before.

The keys are built from spelling rules and have no word list or language model behind them, so an English name and a Tamil name written in English letters are treated the same way. English sound-alike codes such as Soundex and Metaphone were not used: they drop vowels and assume English spelling, and in a transliterated Tamil title the vowels are what tell names apart.

A sentence needs its verb to reach any of this. `hey mister minor` on its own is not a command (see above) and goes to the assistant; `play hey mister minor` is the song.

## Timing

Matching adds almost no delay: with the index it takes well under a millisecond, and the full comparison took about 30 ms on a library of 20,000 tracks. Every request writes one log line, `voice resolve`, with the stage that decided it (`none`, `index` or `scan`), the intent, the action, the scores, how many names were scored and the milliseconds spent reading the sentence, searching the index, comparing names and fetching tracks. The log holds no word of what was said and no name from the library.
