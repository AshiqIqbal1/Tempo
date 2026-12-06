# Calls: the phrase reader and the contact matcher

Pure Dart, no Android code, no UI, no state. This is the logic behind "call
Mum" in the assistant (task S1 of the call plan). Nothing here reads contacts
from the phone or touches a screen: the caller reads the contacts once per
command, hands them in, and shows what comes back.

Import `calls.dart`.

## The pieces

| File | What it does |
|---|---|
| `call_phrase.dart` | `readCallPhrase(sentence)` returns a `CallRequest` (name, label, digits flag) or null when the sentence is not a call. |
| `contact_match.dart` | `matchCall` / `matchContacts` score the name against `CallContact`s and answer `NoContact`, `SureContact`, `GuessContact` or `SeveralContacts`. |
| `number_choice.dart` | `chooseNumber` picks which of a contact's numbers to call, or asks. |
| `phone_number.dart` | `checkNumber` cleans a number to digits and a leading plus, refuses phone codes, and flags international calls. |
| `fold.dart`, `sound.dart`, `name_score.dart` | Name folding (case, accents, emoji, hidden marks, full width and mathematical "fancy" letters), sound keys and scoring. The sound-alike idea is the server's song matcher (`backend/internal/voice/phonetic.go` and `match.go`) ported to Dart. The Go code is untouched. |
| `contact.dart` | `CallContact` and `ContactPhone`: name, nickname, numbers with label and primary flag, and nothing else. |

## What the reader understands

After filler ("hey tempo", "please", "pls", "can you", "would you mind", "do you
mind", "help me", "try and", "I'll", "I should", "I'd better", "I'm gonna", "I'm
trying to", "can I get you to", "um", "so", "well", "I want to", "let me", "go",
"just" and the like at the front; "please", "now", "for me", "thanks", "on
speaker", "right away", "quickly", "asap" and the like at the end):

- `call`, `phone`, `ring`, `dial`, `telephone`, `contact`, `calling`, with `up`
  or `back` ("call up Mum", "call Mum back"), "voice call Mum", "phone call to
  Mum", "start calling Mum", "try to call Mum".
- "give Mum a call / ring / buzz / bell / missed call", "give a call to Mum".
- "get hold of Mum", "get Dad on the phone / line", "get me through to Dad",
  "put me through to Mum", "connect me to Mum".
- "make / place / start a (phone) call to / with Mum".
- A label: "on mobile", "on her cell phone", "at work", "at the office", "on the
  home line", "Mum's mobile", "Mum's work number". A "my" or "the" in front
  of the name is not part of it. A bare label word after a name ("call mum mobile") is tried
  second, through `CallRequest.alternative`.
- No name ("call", "make a call", "call someone", "call him") gives an empty
  name, so the app can ask who.
- Digits ("call 0412 345 678", "call nine one one") set `dialsDigits`. v1 only
  calls contacts.

A sentence that starts with a call verb is a call even when it is really
something else ("call me maybe" is a contact called "me maybe"). It finds
nobody, so the app answers on the phone and never sends it on (owner decision
Q4). The song needs "play call me maybe". There are two deliberate exceptions,
both about a command for the music, not a call:

- `dial` followed by `down`, `it` or `volume` (also after "the"), or by `up` or
  `back` and more words: "dial down the volume", "dial it back", "dial up the
  bass", "dial the volume down to 30". "dial up" alone and "dial Mum" are calls.
- `call` followed by `it`, `this`, `that`, or "the playlist" / "my playlist":
  "call it Road Trip", "call this playlist Gym Mix", "call it a night". "call me
  maybe" is still a call.

Not read as a call, so they carry on as before: "video call Mum", "facetime
Mum", "whatsapp call Mum", "speak to Mum", "talk to Mum", "can I speak to Mum",
"text Mum", "I will call Mum", "stop calling Mum", and anything that does not
start with one of the forms above. A phrasing missed here reaches the server
with the name in it, so add a form and a test when one turns up.

English only (Q9).

## How sure the matcher is

Scores are 0 to 100. The bar is the song matcher's (`docs/voice.md`): sure at
85 and at least 10 ahead of the next, a guess from 65, nothing under 65.

| Score | Kind | Means |
|---|---|---|
| 100 | `exact` | The same after folding case, accents, punctuation, emoji and hidden marks. |
| 95 | `alias` | A family word or spelling of one name: Mum and Mom, Muhammad and Mohammed, Dr and Doctor. |
| 95 | `close` | The same sound spelled differently: Rahul and Rahool. |
| 62 to 99 | `part` | Whole words of the name (a first name, a name without its note). |
| 65 to 84 | `close` | A typo, the first letters of a longer name (Dan for Daniel, 3 letters at least), another vowel (Dan and Don, 80), or Tamil's t and d, k and g, p and b as one letter (Senthil and Sendhil, 72). Never sure: a close result is capped at 84, unless it is the same sound. |

Two people who score within 10 of each other are both offered (`SeveralContacts`,
at most four, with the total). A name that is exactly what was said is not tied
with one that only contains it, so "Mum" beats "Mum Work". Notes in brackets or
after a dash ("Dan Smith (plumber)"), a leading "my" or "the", and the Nickname
field are matched too. A contact with no number is not offered. Linked or
duplicate entries for one number count once.

How to word the question (the app always asks before it calls): when
`CallCandidate.approximate` is true, or the answer is a `GuessContact`, or the
recognizer was unsure, say what was heard and "I think you mean ...".

Not matched in v1: a name saved in another script (Tamil, Hindi, Arabic or
Chinese letters) against a name said in English letters, and names for Mum or
Dad in another language (Amma, Appa). No rule can know them.

Known limit: the strict sound key turns a run of vowels into one, so a few
different names are "the same sound" and score 95 as `close` (approximate, so the
wording stays "I think you mean"): Lee, Lia, Leah, Liu and Li; Ali and Aliyah;
Jon and Joan; Sara and Zara; Dean and Dian; Sean and Sian (so "Sean Murphy"
finds "Sian Murphy" at 95 or more, like Rahul Verma and "Rahool Verma"). The
sound rules were left alone on purpose.

## Numbers

`checkNumber` is the only way a number reaches the dialer: `dial` is digits and
at most one leading plus, as the number was saved. A `00` prefix is not
rewritten to a plus (`00` is only one country's way out; Australia dials
`0011`), so "0011 44 20 7946 0958" dials as saved. "(0)" after a plus or a `00`
country code is dropped. `*`, `#`, `,`, `;`, the full width and Arabic forms of
them, and letters are refused (`NumberProblem.codes`), as is anything it cannot
read (`NumberProblem.unreadable`): no digits, too short, a plus in the wrong
place, more than 15 digits without a plus (a `00` number may have the `00` and
15), and two numbers in one field ("5551234 / 5551235", a slash with a space on
both sides).

`international` is against the phone's home country calling code, given as
digits ("61"). A number counts as written with a country code when it has a plus
or starts `00` (at least 7 digits, third digit not 0); `011` and `010` are not
guessed at. With no home code, any such number is flagged. `key` makes "+61 400
000 000", "0061 400 000 000" and "0400 000 000" the same number when the home
code is known.

`chooseNumber` keeps every label of a number saved twice (Mobile and Work), so
"on work" finds the Work entry. A number labelled fax or pager is never chosen
or offered. When the only number with the asked label was refused, the answer
is `NoDialableNumber`, not "no such label".

## Privacy

Names and numbers stay in memory and never leave this folder. The folder has no
logging, no I/O, no storage, no network and no `throw`, and the classes here
print without a name or a number. `test/hygiene/calls_source_test.dart` fails if
that changes.

## For the Android bridge (S2)

The matcher needs a list of `CallContact(id, displayName, nickname, numbers)`
with `ContactPhone(number, label, isPrimary)`. Read nothing else from a contact.
`label` is the label as the contacts app shows it ("Mobile", "Work", a custom
name). Pass the home country calling code as digits, not the region name.
