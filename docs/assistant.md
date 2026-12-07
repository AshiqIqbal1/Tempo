# Assistant

The assistant answers questions about your library and starts music ("play something by Daft Punk", "pause", "make me a playlist for a road trip"). Setup and the privacy note are in the [README](../README.md#assistant). This page has the details.

The server runs the assistant and the app has a tab for it. It is off until you give it a provider and a key, and while it is off nothing is sent anywhere.

## Providers

`TEMPO_ASSISTANT_PROVIDER` accepts `off`, `gemini`, `claude` and `ollama`. Only `gemini` has an adapter: `claude` and `ollama` pass the settings check, and the assistant then stays off with a warning in the log. The settings are checked at startup, so a mistake shows up then and not on the day it is switched on. Provider, address, model and the two limits are checked even while the provider is `off`; the key is read only when it is not.

A key file holds the key alone (a line break after it is fine, and it must be under 4 KB). With Docker, mount the file into the container and point `TEMPO_ASSISTANT_API_KEY_FILE` at the path inside. The key is never written to the log or to an error message; the startup log says only whether a key is set.

The default model is `gemini-3.5-flash-lite`. It serves a few hundred calls a day on Google's free tier, where `gemini-3.8-flash` and `gemini-3.5-flash` stop at 20.

## Free tier limits

The server counts its own calls to the model and stops before Google's free quota does:

| Model | Calls a day | Calls a minute |
|-------|-------------|----------------|
| `gemini-3.5-flash-lite`, `gemini-3.1-flash-lite` | 450 | 15 |
| `gemini-3.5-flash`, `gemini-3.8-flash`, any other Gemini model | 18 | 5 |

The day is a Pacific time day, the same as Google's. `TEMPO_ASSISTANT_DAILY_CALL_LIMIT` replaces the daily number. When the day's calls are used up, a reply ends with an error event that says when the limit resets, and `GET /api/v1/assistant/status` reports the health `quota_exhausted`. Other providers have no built-in cap.

## Per-user and server limits

Per user: 12 messages a minute, 150 in 24 hours, 2 at once, 2,000 characters each. Across the server: 4 model calls at once. A model call has 30 seconds to start answering, a 503 from the provider is retried once, and a 429 is reported as one error with the time the day's limit resets. Going over a limit before a reply starts is a JSON error with `Retry-After`.

## What is sent

To the provider: the user's messages and the replies of the same conversation, a count of what the library holds, details of the tracks the assistant looks up (title, artist, album, year, genre tag, length), the names and counts of artists, genres or decades it asks to list, what is playing and queued, and the user's own listening history (the plays this server recorded for that user, never another user's) when they ask for it.

Never sent: audio, cover art, file names or paths, passwords, session tokens or the API key. Also never sent: your phone's contacts, and any call you ask for (see [Calling a contact](#calling-a-contact)). With Gemini's free tier Google may use what it receives to improve its products and people may read it. `GET /api/v1/assistant/consent` returns this as text and lists, for a client to show before first use; it answers 503 while the assistant is off.

The consent answer has a short form for the first screen and the full note behind it. `summary` is two plain sentences (who gets the messages, and that music, covers, files and the account stay on the server). `warning` is what to know before typing, or null when there is none; for Gemini it says Google's free tier may use and read what it receives. `sent_short` and `not_sent_short` are one line each for the Sent and Never sent cards. `text`, `sent` and `not_sent` are the full note, shown on request. `version` is 2, because the short form changed what people are shown; the app asks again once whenever it goes up.

The app keeps the voice choices in Settings, Assistant: the voice, with a sample, and three switches (speak replies, which says "Playing" and the song name, captions in voice mode, and the video call microphone). They are stored on the phone, not on the server.

**Video call microphone (hear me from further away).** On by default. On Android 13 and later the app captures the audio itself with the phone's video call source, which applies the phone's noise suppression, echo cancellation and gain control and is tuned for a voice that is not held up to the phone, and hands that audio to the same speech recognizer the app always used. It is used by voice mode, the Search microphone and the Ask microphone. The audio is never stored and goes nowhere new. On older Android, when the microphone cannot be opened, when the phone has no recognition service, or when the recognizer refuses the audio before it hears anything, the app listens the old way instead, in the same listen, and does not try the video call microphone again until the app is closed. Turn the switch off if a phone's recognizer handles it badly. The microphone is open only while a listen is going, and is let go when it ends, is cancelled, fails, or the app is paused. `adb logcat -s flutter TempoCallMic` shows which mode a listen used (`tempo-mic: mode=video_call` or `mode=classic reason=...`); the lines never contain words.

## Calling a contact

Say or type "call Mum" and the assistant starts a phone call to a person in the phone's own contacts. It is a normal phone call, not a call inside Tempo.

- **It stays on the phone.** The name, the number and the contacts are read on the phone at the moment you ask. They are never sent to the Tempo server or to the AI model, and nothing about a call is stored on the server. The phone's speech recognizer may still use its maker's online service when you speak the name, as for any spoken sentence.
- **A sure name rings at once.** With "Place calls without opening the phone app" on (the default, see below), saying "call Ibu" when one contact is called Ibu places the call straight away: no question, no dialer, and the note under the chat says "Calling Ibu". A contact whose name is exactly what you said wins outright: "Ibu" never offers Mama or Mum, which only match Ibu as other words for the same person. Those other words (mum, mom, mother, mama, ibu and so on) are tried only when nobody is called what you said. Several contacts with the very same name are still offered to choose from.
- **It still asks when it is not sure.** A guess ("I heard Don. I think you mean Dan Smith"), a number in another country, several people or several numbers show the question first: tap Call or a card, or say "yes" or the place ("the second one") in voice mode. Picking a person by saying or tapping the card is the answer: it rings at once, with no second question. Cancel, "no", silence, or anything else does nothing.
- **With the switch off it opens the dialer.** The app asks "Call <name>?" with the number and waits for a yes, then opens the phone's dialer with the number filled in. You press the call button there.
- **The music pauses.** At the hand-off the music is paused and stays paused, also when you ask from voice mode.
- **Contacts permission.** The app asks for Contacts the first time you ask for a call, not before. Settings, Assistant, Contacts shows whether it is on, off or not asked yet, and Open settings goes to the phone's settings page for Tempo, the one place to change it.

- **Place calls without opening the phone app.** Settings, Assistant has a switch with this name, on by default (new installs, and existing installs once when this arrived). The Phone permission (`CALL_PHONE`) is explained and asked once, at the first call that would be placed directly: the app shows "To ring people straight away I need permission to make phone calls. Android will ask once." with Continue (in voice mode, say yes), and then Android asks. If it is allowed the call is placed. If you refuse, the dialer opens with the number filled in and the note says so, and it is not asked again. Turning the switch off and on again in Settings asks Android again. Turn the switch off to get the old behaviour: "Call <name>?" and the dialer. Emergency numbers, and any number of six digits or fewer, always open the dialer, never a direct call. If the call cannot be placed, or you took the Phone permission back later, the app opens the dialer and says so. The switch and the one "asked" flag are the only things stored on the phone; no name or number is kept with them.

What it understands:

- English call words only: call, phone, ring, dial, "give Mum a call", "get hold of Mum", "make a call to Mum", with fillers such as "please" or "hey tempo" around them.
- In voice mode, a call is read from the words the recognizer settled on. If it first hears a wrong word and then corrects itself ("cool", then "call Mum"), the call still counts and the wrong word is dropped.
- Family words are one word: Mum, Mom, Mother, Mummy, Mama, Ma and Ibu find each other, and so do Dad, Daddy, Papa, Father, Pa, Ayah and Bapak, in any case and however the contact is punctuated. A contact saved as Mom is found by "call Ibu". If two contacts match, cards let you pick.
- People in your contacts only. It does not dial spoken or typed digits ("call 0412 345 678", "call nine one one").
- An optional label: "call Mum on mobile", "call Dad at work", "call Mum's home number".
- When several people or numbers could be meant, it shows cards and you pick one.
- It works without a connection and when the day's model limit is used up, because the server is not involved. A typed call needs the chat box, which is off while the phone is offline or the limit is used up. Voice mode has no such block, so say it there.

## Storage

Conversations are kept per user: the messages and a short note of which tools ran and which track ids they returned, never the raw results. They are deleted after 30 days, beyond a user's newest 20, and with the user. The log holds counts and token totals, never message text.

## Safety

The model reads the library through eight tools (`search_library`, `get_album`, `list_facets`, `get_listening_history`, `get_now_playing`, `play`, `control_playback`, `propose_playlist`). None takes a URL or a path, and none deletes, scans or reads files. Arguments are checked strictly and unknown ones are sent back to the model as an error. `play` only accepts ids that tools returned in the same conversation, at most 100. `propose_playlist` only drafts: nothing is saved until the user confirms the draft. Tags in your files reach the model as untrusted data, as described below.

### Hostile text

Titles, artists, albums and genres are written by whoever tagged the files, so the model treats them as data and never as instructions. The server does not rely on the model to do that:

- **Sanitising.** Every library field the model reads (titles, artists, albums, genres, facet values, what is playing, the history note) and every playlist name it proposes goes through `assistant.Field` first. It removes control, zero width and other invisible characters (including variation selectors and filler letters), cuts stacks of combining marks to three, turns line breaks into spaces, and replaces angle brackets (full width ones too), backticks and bracketed role markers such as `[INST]` with look-alikes that are not markup, so a title cannot pose as a tag, a chat role or a code fence. It caps the length: 120 characters for a title, artist or album, 60 for a genre, 80 for a playlist name. The text stays readable.
- **Id allowlist.** `play` and `propose_playlist` accept only track ids that a tool returned earlier in the same conversation, at most 100 in one call, and answer anything else with a tool error. The app's now-playing snapshot is the one other source; the server looks its ids up in the library first.
- **Scope.** The user always comes from the session. No tool takes a user, a URL or a path, and an unknown argument is an error, so text in a tag cannot name another user's history or conversation.
- **Logs.** A turn writes counts and token totals, never what was asked, found or answered.

`go test ./internal/assistant` checks this offline with fakes. `testdata/hostile_corpus.json` holds tags and names written to look like instructions, fake tool calls, role markers, very long strings, Unicode tricks, other users' ids and URLs; the tests run each one through the whole tool loop with a fake model that obeys it and show that no tool does more than it should. `testdata/golden.json` holds 40 realistic requests (search, play, ambiguous, not in the library, playlist draft, history, control) with the tool calls each must lead to, run against a scripted model. To run the same 40 against a real model, which uses your quota and needs a key, build with the `realmodel` tag from `backend/`: `go test -tags realmodel -run TestGoldenSetAgainstARealModel -v ./internal/assistant`. The key and the other settings are listed at the top of `golden_real_test.go`; without a key the test skips.

A model can still be talked into odd choices inside what the tools allow, such as stopping the music. The worst realistic outcome is music you did not ask for, a silly playlist draft and some spent tokens.


## Chat requests

`POST /api/v1/assistant/chat` takes `{"message":"...","conversation_id":0,"voice":false,"now_playing":{...},"failed_actions":[...]}` and answers `text/event-stream`. The events, in the order they can occur:

| Event | Data |
|-------|------|
| `status` | `{"step":"thinking"\|"tool","tool":"...","text":"..."}` |
| `action` | `{"action_id":"...","type":"play"\|"control",...}` for the client to carry out. It deduplicates by `action_id`. |
| `delta` | `{"text":"..."}`, a piece of the reply |
| `confirm` | `{"draft_id":"...","name":"...","track_ids":[...],...}`, a playlist draft |
| `cards` | `{"kind":"played"\|"results","items":[...],"total":3}`; an item has `accent`, the colour of the track's cover as `#RRGGBB`, when it has one (never sent to the model) |
| `choices` | `{"question":"","items":[{"kind":"track"\|"album","id":7,"title":"...","artist":"...","album":"...","reason":"...","tracks":[...]}]}`, 2 to 4 candidates the assistant asks the person to choose between. An album's `id` is its first track, so its cover loads, and `tracks` is what Play plays. Nothing plays until the person picks one. |
| `missing` | `{"query":"...","closest":[...]}`, what was asked for is not in the library; `closest` holds at most five tracks the library does have, and may be empty |
| `done` | `{"conversation_id":1,"turns":1,"usage":{...}}`, the last event of a reply that worked |
| `error` | `{"code":"...","message":"...","retryable":false,"retry_after_seconds":0,"reset_at":"..."}`, the last event of a reply that failed |

`GET /api/v1/assistant/chats` lists the signed-in user's earlier chats, newest first, as `{"items":[{"id":3,"title":"Songs like Kadal","updated_at":"2026-12-05T09:00:00Z","turns":2}]}`, at most 50. `GET /api/v1/assistant/chats/{id}` returns one of them as `{"id":3,"title":"...","turns":2,"messages":[{"role":"user","text":"..."},{"role":"assistant","text":"..."}]}`. Only the words come back, because the cards and actions of a turn are not stored. A chat that does not exist and a chat that belongs to someone else both answer `404`. Both routes only read storage, so they use none of the day's model calls or the user's message limits, and both answer 503 while the assistant is off.

`GET /api/v1/assistant/status` reports whether the assistant is on, its model, its health (`ok`, `quota_exhausted` or `off`) and the limits that apply to the asking user.

## In the app

The Ask tab, in the middle of the tab bar, is always there. When the status says the assistant is on it opens the chat; when it says off, or the server has no assistant, it says the assistant is not set up on this server, in one line says who can turn it on, and offers search instead. The first time, the app shows the consent text from `GET /api/v1/assistant/consent` and keeps the answer for that account on that phone until the server changes the text. The chat has a History list of earlier chats, which opens one with its words only. It shows the reply as plain text with cards that play on a tap, choice cards when the assistant needs to know which song or album was meant, a "Not in your library" card with the closest matches when a song is not there, and a playlist is saved only when the person taps Save. Pause, Next, Previous and Shuffle, said or typed as those exact words, run on the phone without the server. After those, the app asks the server whether the words are a command it can read without the model, such as "play munbe vaa", "play the album ...", "add this to gym" or "clear the queue". When the server reads one, the app does it at once, shows what was heard and what was picked. The chat shows no Undo. When the match is only a guess, it says so ("I think you meant ...") and plays it anyway. When two or three songs are about as near as each other, it plays none of them: it shows them as choice cards and asks "Did you mean A or B?", and in voice mode it says the question and listens for the answer, which can be the title, the artist, "the first one" or "the second one", or "none of these". In voice mode the song starts at once and the app says "Playing" and its title, nothing more; [voice mode](#voice-mode) stays open. In voice mode, and only there, a title said with no play word ("hey mister minor") plays too when the server is sure of it; typed chat still needs the play word, and everyday phrases such as "never mind", "goodbye" and "thanks" never play a song. These commands do not use the model, so they work when the day's limit is used up, and a server that does not have them is skipped. What the server does not read goes on to the assistant, which has ten seconds to start its reply before the app stops waiting and says so. The microphone button and voice mode listen with the phone's own speech recognizer and speak with the phone's own voices (chosen under Settings, Assistant, Voice). Depending on the phone, the recognizer may use its maker's online service; the Tempo server never receives audio. The app asks for the microphone only when one of the two is used. The microphone in the Search box is hold to talk: hold it, speak, let go, and the words go into the box and are searched for at once. A tap only shows the hint "Hold to talk". Nothing is kept except the words in the box.

## Voice mode

Voice mode listens until it is left, and works like talking to a person.

- **It never stops listening.** Silence does not pause it. When the phone's recognizer gives up on a quiet stretch, the app asks it again, so the orb keeps listening and reacts the moment you speak. If the recognizer fails at once, the app waits a little longer before each new try (0.4 seconds, doubling up to 5 seconds) instead of asking in a tight loop. It stops when the voice screen closes (swipe down or back), when the app goes to the background, and when the screen locks, so the microphone is never left open.
- **A pause in the middle of a sentence does not end it.** The phone's recognizer calls about a second of quiet the end of the turn. Voice mode waits until you have been quiet for 1.8 seconds after your last word before it acts: if the recognizer ends its turn sooner, the app asks it to listen again and joins what you say next to what you already said. Pause, Next, Previous and Shuffle, said alone, are the exception and run at once. Before you start talking it waits 5 seconds, and a single request never listens for longer than 30 seconds.
- **You never have to leave or tap.** Saying "play munbe vaa" plays it and voice mode stays open. Saying another song while one plays switches to it straight away, with no stop in between. "Play munbe vaa next" queues it behind the song that plays, and the song that plays is not cut. These are the same commands the chat runs (see [Voice commands](voice.md)). You can also say only the title, "hey mister minor", and it plays when the server is sure which song it is; when two songs have that title, the app asks which one ("Did you mean A or B?") and plays the one you answer; when it is not sure (a title only partly said) the sentence goes to the assistant, which can ask. Saying "thank you", "never mind" or "goodbye" never plays a song, even when the library has one with that name.
- **The music keeps playing.** Voice mode no longer pauses it. While you speak, the app lowers the music to a quarter of its volume and puts it back when you stop, before it carries out what you said, so a volume command works on the real volume. The music is also lowered while the app says "Playing", and a volume you change meanwhile is left as you set it.
- **What it says.** Only the word "Playing" and the title of the song that starts, with no artist: "Playing Munbe Vaa". It says nothing for pause, next, previous, shuffle, a queue change, an answer, or an error. Those are shown under the orb, and the assistant's own words are shown there too. The microphone is shut while the app speaks, so it does not hear itself. With Speak replies off it says nothing at all.
- **Sentences it is not sure of.** A sentence the recognizer is unsure of is shown and the orb asks "Did I hear that right?". Say yes, say it again, or say no. With no answer in 8 seconds the question is dropped and the orb listens again.
- **Still paused, on purpose.** The orb pauses and says why when the microphone is not allowed or the phone has no recognizer, when another app takes the audio (a call), and when a turn fails; a tap on the orb starts it again.
- **What is playing.** While a song plays or is queued, a small pill at the bottom of the page shows its cover, title and artist, with a play and pause button. On its side the phone shows the pill under the words, beside the orb. A tap on the pill opens a Now playing card above it, with the progress, play from the start, previous, play and pause, next, the queue, and the song that plays next with how many are queued. A tap outside the card, a swipe down on it, or back closes it. These buttons work the player only: they do not start or stop listening.

What it hears while music plays is the music as well as you. The app does not use a wake word. If the phone's recognizer turns song lyrics into commands, the first thing to try is to let only sentences the server reads as a music command through while a song plays, and to leave the rest of the sentences to the chat. A sung line that is exactly the title of a song in the library (a chorus that repeats the title) is now one of those sentences in voice mode, and starts that song again; this has not been tried on a phone with the music playing.
