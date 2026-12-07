# Voice commands

Voice commands run on the server without the assistant: no model, no key, nothing sent anywhere. The app sends what its speech recognizer heard to `POST /api/v1/voice/resolve`, and the server answers with what to do and how sure it is. When it has no answer, the app hands the request to the [assistant](assistant.md). The body is `{"text":"..."}`, and `{"text":"...","voice":true}` for a sentence said in voice mode (see [A title with no play word](#a-title-with-no-play-word-voice-mode-only)).

The app tries three things in order: the exact phrases it handles on the phone (pause, next, previous, shuffle), then this endpoint, then the assistant.

## What it understands

| Say | Action |
|-----|--------|
| `play munbe vaa`, `play get lucky by daft punk`, `put on abbey road` | `play_song`, `play_album`, `play_artist` or `play_playlist`, whichever the name is |
| `play the album abbey road`, `play songs by queen`, `play my gym playlist` | the same, when you say which kind it is |
| `play nethu song` | the same as `play nethu`: when nothing is named by all the words, a `song`, `track` or `tune` after them is dropped and the rest is looked up as a song |
| `shuffle my chill vibes playlist`, `play the beatles on shuffle` | the same, with `"shuffle":true` |
| `play get lucky next`, `play get lucky after this` | `play_next`, unless everything after `play` read as one name is a sure or better match, so `play thank u next` plays "thank u, next" |
| `add instant crush to the queue`, `queue up come together` | `add_to_queue` |
| `clear the queue` | `clear_queue` |
| `what's playing`, `what song is this` | `what_is_playing`: the app answers from its player |
| `like this song` | `like`: add the playing track to your playlist `Liked Songs`, which the app creates the first time |
| `add this to my road trip playlist` | `add_to_playlist`, only to a playlist of yours (a shared playlist is read only). `put this on repeat` (or shuffle, loop, random) is not a playlist name |

In voice mode, and only there, a title said alone plays too: `hey mister minor` is the same as `play hey mister minor` when the server is sure which song it is (see below).

Filler such as "hey tempo", "can you please" and "for me" is ignored. It stays with the assistant when you ask for a mood ("something relaxing"), music like something, a genre ("some jazz"), a decade, your listening history, or anything that is not a music command. A bare genre or mood word that is exactly the name of a song, an album or a playlist ("play happy") still plays it.

## The answer

```json
{"match":true,"action":"play_song","confident":true,"confidence":100,"runner_up":0,
 "name":"Munbe Vaa","subtitle":"A. R. Rahman","mode":"replace","total":1,
 "tracks":[{"id":12,"title":"Munbe Vaa","artist":"A. R. Rahman","album":"Sillunu Oru Kaadhal","year":2006,"seconds":331}]}
```

`tracks` holds at most 100 tracks to play or queue, and `total` how many there are. A track has `accent`, the colour of its cover as `#RRGGBB`, when its cover has one (see [Cover colour](api.md#cover-colour)). `mode` is `replace`, `next` or `append`. `playlist_id` is the playlist to play or to add to (`0` for a like when there is no `Liked Songs` yet). The server changes nothing: the app carries the action out, and can undo it.

When two or three songs are about as near as each other, the server does not choose one: it asks. The action is `choose_song`, `confident` is false, and `tracks` holds the songs to pick from, best first (at most three, `total` is how many), each one a card like the ones above. `mode` and `shuffle` say how the song that is picked is to join the queue, as they do for a play. The app asks "Did you mean A or B?" and plays the one that is picked; it never plays one of them before the person has picked. See [Asking which song](#asking-which-song).

When nothing matches the reply is `{"match":false,"confident":false,"confidence":0,"runner_up":0}` with status 200. The body is `{"text":"..."}`, at most 300 characters, with an optional `"voice":true` (a number, a string or any other field is a 400). The route needs a session, answers 503 `voice_unavailable` if the server was started without it, and never reads another user's playlists.

## How sure it is

Every candidate gets a score from 0 to 100. The best score is `confidence` and the best score of a different thing is `runner_up`.

| Score | Means |
|-------|-------|
| 100 | the same name, ignoring case, spacing, accents and punctuation (`munbevaa` is `Munbe Vaa`) |
| 99 | the same song with a note after the title, `Get Lucky (Radio Edit)` |
| 95 | the same sound spelled differently (`moonbay vaa`, `mumbai vaa`) |
| 88 | the same sound but for letters that spellings swap: d and t, b and p, g and k, and "tr" and t (`nedu` for `Nethu`) |
| 62 to 98 | a typo or two (the share of letters that differ is taken off), or part of a longer name (the more of it you said, the higher) |
| under 65 | not a match |

The answer is `confident` when `confidence` is at least 85 and at least 10 ahead of `runner_up`. Two songs with the same title by different artists both score 100, so that is never confident, and the server asks which one (see below). Between 65 and the bar, with one song near and no other, the app still plays its best guess and says what it chose. Under 65 the assistant gets the request. A song on two albums, or with and without a note, counts as one song, and a song and its album of the same name count as one thing, with or without the note after the name: a streaming single is an album of its own named like the song, `Nethu (From "Jagame Thandhiram")` on the album `Nethu (From "Jagame Thandhiram")`, and it is not a rival of its own song. (Before, the note on the album's name made it a different thing, so every such song scored the same as its own single, and was never confident.)

The four numbers are constants at the top of `backend/internal/voice/voice.go`: `ConfidentScore` (85), `ConfidentMargin` (10), `MinScore` (65) and `BareScore` (95, used only for a title with no play word, see below).

## How names are matched

The search index (the same trigram index the search uses) finds every track that has the words in it, and those names are scored. If that settles it, that is the answer. Otherwise the server compares every name in the library by spelling (edits, with a short name allowed none) and by sound (a loose phonetic key made for names from Tamil, Hindi or Arabic written in English letters). The names are read once and kept until the library changes, so only the first such lookup after a scan reads them.

Before any comparison, both what was said and the library's name are written the way they are spoken. `Mr.`, `Mrs.`, `Dr.`, `Jr.`, `Sr.` and `vs.` become mister, missus, doctor, junior, senior and versus (whole words only), and `&` becomes and, so the song `Aye Mr. Minor!` is the same name as "aye mister minor" or "aye mr minor". A name that had an abbreviation is also compared as it is written, and the better score counts, so spelling a word out only ever adds a match.

Numbers up to 99 are read in the spoken form the same way: `7 Rings` is the same name as "seven rings", `Aura 10/10` as "aura ten ten", `21 Guns` as "twenty one guns" and `9 to 5` as "nine to five". Only a whole number is changed. A longer number, a year, a model number or digits inside a word (`505`, `1999`, `24K`, `7up`) are left as written, and a number that is a different one stays a different name (`seven rings` is not `8 Rings`). As with the abbreviations, the name is also compared as it is written, so this only ever adds a match. Two names that differ only in spelling a number out (`1` and `One`) now score the same for either, so a person with both is told it is a guess.

A second phonetic key ignores an h that starts a word before a vowel, so "hey", "ay", "aye" and "eye" have one sound, as do "hai" and "ai". Two names whose second keys are equal score 95, the same as any other same-sound pair. The second key is only compared for being equal: the first key keeps the h and the edits it allows. A recognizer that writes "hey mister minor" for `Aye Mr. Minor!` scores 95, a clear match, where the two spellings were too far apart to score at all before.

A third key folds the letters that Tamil spellings swap, because the script has one letter for each pair: d is t, b is p and g is k, and a t before r is a t (`netru` is `netu`). Two words with equal third keys score 88, under the same-sound pair, and need four letters in the key, since a shorter word has too many neighbours once its stops are folded together. So `nedu` finds `Nethu` where it found nothing, but a title spelled the way it is said still beats it, and a name that is only this near is never confident when another is as near.

The keys are built from spelling rules and have no word list or language model behind them, so an English name and a Tamil name written in English letters are treated the same way. English sound-alike codes such as Soundex and Metaphone were not used: they drop vowels and assume English spelling, and in a transliterated Tamil title the vowels are what tell names apart.

## Asking which song

When the best match is a song and one or two other songs score within `ConfidentMargin` of it (and all are at least `MinScore`), the server answers with `choose_song` and the songs, best first, at most `MaxChoices` (3). Two songs with one title by different artists is the common case (`play hello`, with `Hello` by two artists), and so is a word that is near several titles (`play netru`, near `Netru Aval Irundhaal`, `Netru Illatha Maatram` and `Nethu`). A question is only about songs: when the best match is an album, an artist or a playlist, or only one song is near, the answer is a play, sure or a guess, as before. The sentence that says which one (`play hello by adele`) is not a question.

Said with no play word in voice mode, a title is asked about only when every song is the same name or sound (95 or more), which is the same bar as for playing it. A close spelling alone is left to the assistant.

An app that does not know `choose_song` hands the sentence to the assistant, as it does for any action it does not know.

## A title with no play word (voice mode only)

Said in voice mode, a sentence that no command reads and that is only a name is tried as a title, as if it began with "play". `hey mister minor` plays `Aye Mr. Minor!`, `get lucky by daft punk` plays that song, and the app says "Playing" and the title as it does for any command.

It is for voice mode only. The app sends `"voice":true` for a sentence it heard in voice mode and for nothing else: typed chat and the chat's microphone button leave it out, and without it a sentence with no play word is not a command, as before. The same sentence typed (`hey mister minor`) goes to the assistant.

With no play word to vouch for the sentence, the server asks for more than it does after one, and otherwise leaves the sentence to the assistant:

- The score must be at least `BareScore`, 95: the same name (100, 99) or the same sound spelled differently (95). A typo, a part of a longer name, a word out of order, or a spelling that only the third key (88) joins is not enough, though each of them plays after a play word.
- It must also be `confident`: at least 10 ahead of the best match of a different thing. Two songs with one title by different artists is a tie, so `yesterday` with two artists is not played: the server asks which one (`choose_song`, see above).
- A bare mood or genre word (`jazz`, `happy`, `chill`, `something relaxing`) is a request for a kind of music far more often than a title, so it goes to the assistant even when a song has that name. `play happy` still plays the song.
- What a play word would leave to the assistant stays there: music like something, the listening history, a decade, and only "this" or "it".

Everyday phrases are never tried as a title. The list is short and is the whole list (`everydayPhrases` in `backend/internal/voice/everyday.go`):

| Kind | Phrases |
|------|---------|
| Answers | okay, ok, alright, yes, yeah, yep, yup, no, nope, sure, cool |
| Manners | please, thanks, thank you, thanks a lot, thanks so much, thank you very much, sorry, I'm sorry, excuse me, you're welcome |
| Hello and goodbye | hello, hi, hey, hello there, hi there, hey there, good morning, good afternoon, good evening, good night, goodbye, bye, bye bye, see you, see you later |
| Stopping | stop, cancel, never mind, nevermind, forget it, wait |
| To the assistant | tempo, hey tempo, ok tempo, okay tempo, help, how are you, what's up, who are you, what can you do |

A sentence made of several of them is everyday too (`okay thanks`, `no thank you`, `hey tempo, never mind`). A sentence with any other word in it is not (`thank you for the music`, `stop me now`), and is tried as a title like any other. A song with one of these names still plays when you say it with a play word, in either mode: `play thank you`, `put on goodbye`. The list only applies to a sentence with no play word.

A sentence with its own verb is read the same in both modes, and so is every other command (`clear the queue`, `what's playing`, `like this song`). A title that starts with a play word itself ("Start Me Up", "Hear Me Now") is still read as that verb followed by the rest, so it is not played by its bare title; say `play start me up`.

The log line has a `voice` field (true when the app said it was voice mode), and a sentence that was only an everyday phrase says so as its reason (`everyday phrase`). A bare title that was not sure says `not sure`.

## Timing

In voice mode a sentence that no command reads is also looked up as a title, so it costs what a command costs; a sentence that is only an everyday phrase is left alone before any lookup. Matching adds almost no delay: with the index it takes well under a millisecond, and the full comparison took about 30 ms on a library of 20,000 tracks. Every request writes one log line, `voice resolve`, with the stage that decided it (`none`, `index` or `scan`), the intent, the action, the scores, how many names were scored and the milliseconds spent reading the sentence, searching the index, comparing names and fetching tracks. The log holds no word of what was said and no name from the library.

## Wake word (Android voice mode)

On Android, voice mode waits for "hey Tempo" instead of listening all the time, so the phone's recognizer no longer turns lyrics into commands. The detector is the sherpa-onnx keyword spotter with its 3.3M int8 model (Apache 2.0, about 5 MB in `frontend/assets/wake`, see `NOTICE.md` there). It runs on the phone only: no audio is stored or sent, and no key or account is needed.

- The microphone is recorded from the video call source (`VOICE_COMMUNICATION`) with Android's echo canceller and noise suppressor on when the phone has them, and from the plain microphone if that source cannot be opened (`WakeMicChannel.kt`).
- On "hey Tempo" the orb gives a light tick, the music dips, the detector lets go of the microphone and the recognizer hears one command (phone commands, then the server, then the assistant, unchanged). Then the music returns and the detector takes the microphone back after a 2 second cooldown.
- The detector and the recognizer never hold the microphone together. The detector is off while a command runs, while the assistant speaks, during a call, and when voice mode closes or the app goes to the background.
- Tapping the orb still talks. If the detector cannot load or start, the orb says so once and works by tap.
- Other platforms have no detector and listen hands free as before.
