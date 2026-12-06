package voice

import (
	"context"
	"reflect"
	"strings"
	"testing"
)

// bareLib is a library for sentences with no play word. It has the songs a
// person names ("Aye Mr. Minor!"), two songs with one title, and songs whose
// titles are also everyday words ("Thank You", "Goodbye", "Stop"), which the
// owner may say to the assistant and must not start a song.
func bareLib(t *testing.T) *lib {
	return soundAlikeLib(t).add(
		song{"Munbe Vaa", "A. R. Rahman", "Sillunu Oru Kaadhal"},
		song{"Get Lucky", "Daft Punk", "Random Access Memories"},
		song{"Bohemian Rhapsody", "Queen", "A Night at the Opera"},
		song{"Stand by Me", "Ben E. King", "Stand by Me"},
		song{"Blinding Lights", "The Weeknd", "After Hours"},
		song{"Yesterday", "The Beatles", "Help!"},
		song{"Yesterday", "Boyz II Men", "II"},
		song{"Thank You", "Dido", "No Angel"},
		song{"Goodbye", "Air Supply", "Greatest Hits"},
		song{"Hello", "Adele", "25"},
		song{"Stop", "Spice Girls", "Spice"},
		song{"Okay", "Dev Anand Kumar", "Paper Boats"},
		song{"Never Mind", "Vikram Das", "Quiet Harbour"},
		song{"Tempo", "Asha Rao", "Moonlit Reels"},
		song{"Happy", "Pharrell Williams", "G I R L"},
		song{"Jazz", "Kiran Mehta", "Night Market"},
	)
}

// spoken resolves a sentence as voice mode asks for it.
func (l *lib) spoken(say string) (Result, Trace) {
	l.t.Helper()
	res, trace, err := l.resolver.ResolveWith(context.Background(), l.user.ID, say, Options{Spoken: true})
	if err != nil {
		l.t.Fatalf("ResolveWith(%q): %v", say, err)
	}
	return res, trace
}

// Said alone in voice mode, a title is a request to play it. The owner's own
// words come first.
func TestBareTitleInVoiceModePlaysTheSong(t *testing.T) {
	l := bareLib(t)
	tests := []struct{ say, name string }{
		{"hey mister minor", "Aye Mr. Minor!"},
		{"Hey Mister Minor", "Aye Mr. Minor!"},
		{"Hey mister minor.", "Aye Mr. Minor!"},
		{"aye mister minor", "Aye Mr. Minor!"},
		{"hey mr minor", "Aye Mr. Minor!"},
		{"hey tempo, hey mister minor", "Aye Mr. Minor!"},
		{"please hey mister minor", "Aye Mr. Minor!"},
		{"munbe vaa", "Munbe Vaa"},
		{"Get Lucky", "Get Lucky"},
		{"bohemian rhapsody", "Bohemian Rhapsody"},
		{"get lucky by daft punk", "Get Lucky"},
		{"stand by me", "Stand by Me"},
		{"blinding lights", "Blinding Lights"},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			res, tr := l.spoken(tc.say)
			if !res.Match || res.Action != PlaySong || res.Name != tc.name || res.Mode != "replace" {
				t.Fatalf("got match=%v action=%q name=%q mode=%q, want a play of %q", res.Match, res.Action, res.Name, res.Mode, tc.name)
			}
			if !res.Confident || res.Confidence < BareScore {
				t.Errorf("confident=%v confidence=%d runner-up=%d, want a clear winner", res.Confident, res.Confidence, res.RunnerUp)
			}
			if len(res.Tracks) != 1 || res.Tracks[0].Title != tc.name {
				t.Errorf("tracks = %v, want just %q", titlesOf(res.Tracks), tc.name)
			}
			if tr.Outcome != "match" {
				t.Errorf("trace outcome = %q", tr.Outcome)
			}
		})
	}
}

// Typed chat, and anything that does not say it was spoken, reads a sentence
// exactly as before: no play word, no command. This is the proof that the
// change is for voice mode only.
func TestBareTitleTypedChatStaysWithTheAssistant(t *testing.T) {
	l := bareLib(t)
	for _, say := range []string{
		"hey mister minor", "aye mister minor", "munbe vaa", "Get Lucky", "bohemian rhapsody",
		"get lucky by daft punk", "stand by me", "blinding lights", "hey tempo, hey mister minor",
	} {
		t.Run(say, func(t *testing.T) {
			if got := ParseCommand(say); got.Intent != IntentNone || got.Reason != "not a command" || got.Bare {
				t.Errorf("ParseCommand = %+v, want no intent and %q", got, "not a command")
			}
			res, tr := l.resolve(say)
			if res.Match || tr.Reason != "not a command" || tr.Stage != StageNone {
				t.Errorf("Resolve = %+v (reason %q, stage %q), want no match and %q", res, tr.Reason, tr.Stage, "not a command")
			}
			// The options with nothing set are typed chat as well.
			res, _, err := l.resolver.ResolveWith(context.Background(), l.user.ID, say, Options{})
			if err != nil || res.Match {
				t.Errorf("ResolveWith(Options{}) = %+v, %v, want no match", res, err)
			}
		})
	}
}

// Sentences that already are commands read the same in both modes: voice mode
// adds titles and takes nothing away.
func TestVoiceModeReadsEveryCommandAsTypedChatDoes(t *testing.T) {
	l := bareLib(t)
	for _, say := range []string{
		"play get lucky", "play hey mister minor", "play hey mister minor next", "queue up munbe vaa",
		"add get lucky to the queue", "shuffle blinding lights", "play the album nevermind", "play songs by queen",
		"clear the queue", "what's playing", "like this song", "add this to my gym playlist",
		"play thank you", "play something relaxing", "songs like get lucky", "tell me a joke",
	} {
		t.Run(say, func(t *testing.T) {
			typed, _ := l.resolve(say)
			spoken, _ := l.spoken(say)
			if !reflect.DeepEqual(typed, spoken) {
				t.Errorf("typed = %+v, spoken = %+v, want the same", typed, spoken)
			}
			if want := ParseCommand(say); want.Intent != IntentNone {
				if got := ParseSpoken(say); !reflect.DeepEqual(got, want) {
					t.Errorf("ParseSpoken = %+v, ParseCommand = %+v, want the same for a sentence a command reads", got, want)
				}
			}
		})
	}
}

// A bare title needs more than a guess. Every sentence here plays something
// when it follows a play word, or at least looks like a guess, and is left to
// the assistant when it does not. (Two songs with one title are not here: the
// resolver asks which one, see TestVoiceModeAsksAboutAnExactTie.)
func TestBareTitleNeedsAClearWinner(t *testing.T) {
	l := bareLib(t)
	tests := []struct{ say, why string }{
		{"bohemian", "part of a title"},
		{"mister minor", "part of a title"},
		{"hey mister", "part of a title"},
		{"git lucky", "a typo"},
		{"blinding light", "a typo"},
		{"munbe", "part of a title"},
		{"despacito", "not in the library"},
		{"what is the weather in london", "not a title"},
		{"turn the volume up", "not a title"},
		{"i would like some tea", "not a title"},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			res, tr := l.spoken(tc.say)
			if res.Match {
				t.Errorf("played %q with confidence %d (runner-up %d), want it left to the assistant: %s", res.Name, res.Confidence, res.RunnerUp, tc.why)
			}
			if tr.Outcome != "no match" {
				t.Errorf("trace outcome = %q", tr.Outcome)
			}
		})
	}

	// The bar is above what a play word needs: these play with one, as a guess
	// or with confidence, and the same words alone do not.
	for _, say := range []string{"bohemian", "git lucky", "blinding light", "mister minor"} {
		with, _ := l.resolve("play " + say)
		if !with.Match || with.Confidence >= BareScore {
			t.Errorf("play %s = %+v, want a match under the bar of %d (the test's own premise)", say, with, BareScore)
		}
	}
}

// BareScore is the lowest score a title said with no play word may have: the
// same name or the same sound (95), never a typo or a part of a name. A test
// pins it as the other bars are pinned.
func TestBareScoreIsThePinnedDefault(t *testing.T) {
	if BareScore != 95 {
		t.Errorf("BareScore = %d, the agreed default is 95", BareScore)
	}
	if BareScore < ConfidentScore {
		t.Errorf("BareScore = %d is under ConfidentScore = %d: a bare title must not be easier than a confident one", BareScore, ConfidentScore)
	}
}

// The words people say to an assistant are never a song, even when the library
// has a song with exactly that title.
func TestEverydayPhrasesNeverPlayASong(t *testing.T) {
	l := bareLib(t)
	for _, say := range []string{
		"thank you", "Thank you!", "thanks", "thanks a lot", "thank you very much", "no thank you", "okay thanks", "ok",
		"okay", "yes", "no", "yeah please", "goodbye", "Goodbye.", "bye", "bye bye", "see you later",
		"hello", "Hello!", "hi", "hi there", "hey", "hey there", "good morning", "good night",
		"stop", "cancel", "never mind", "Never mind.", "nevermind", "forget it",
		"tempo", "hey tempo", "hey tempo, thank you", "okay tempo, never mind", "sorry", "please",
		"how are you", "what's up", "i'm sorry", "you're welcome", "yes please", "no no",
	} {
		t.Run(say, func(t *testing.T) {
			res, tr := l.spoken(say)
			if res.Match {
				t.Fatalf("%q played %q, want an everyday phrase to be left to the assistant", say, res.Name)
			}
			if tr.Reason != "everyday phrase" {
				t.Errorf("reason = %q, want %q", tr.Reason, "everyday phrase")
			}
		})
	}
}

// With a play word the owner clearly means the song, so a title that is one of
// these phrases still plays.
func TestEverydayTitlesStillPlayWithAPlayWord(t *testing.T) {
	l := bareLib(t)
	for _, tc := range []struct{ say, name string }{
		{"play thank you", "Thank You"},
		{"please play goodbye", "Goodbye"},
		{"play hello", "Hello"},
		{"play stop", "Stop"},
		{"put on okay", "Okay"},
		{"can you play thank you for me", "Thank You"},
		{"play tempo", "Tempo"},
		{"queue up goodbye", "Goodbye"},
		{"play never mind", "Never Mind"},
	} {
		t.Run(tc.say, func(t *testing.T) {
			for name, resolve := range map[string]func(string) (Result, Trace){"typed": l.resolve, "spoken": l.spoken} {
				res, _ := resolve(tc.say)
				if !res.Match || res.Name != tc.name {
					t.Errorf("%s: %q = match %v name %q, want %q", name, tc.say, res.Match, res.Name, tc.name)
				}
			}
		})
	}
}

// The list is short, written the way sentences are read (lower case, no
// punctuation), and without repeats, so it can be reviewed in one look.
func TestEverydayPhraseListIsSmallAndPlain(t *testing.T) {
	if n := len(everydayPhrases); n < 20 || n > 60 {
		t.Errorf("%d phrases, want a short list of 20 to 60", n)
	}
	seen := map[string]bool{}
	for _, p := range everydayPhrases {
		if p != normalize(p) || p == "" {
			t.Errorf("phrase %q is not written as the grammar reads it (%q)", p, normalize(p))
		}
		if seen[p] {
			t.Errorf("phrase %q is listed twice", p)
		}
		seen[p] = true
	}
	for _, p := range []string{"never mind", "goodbye", "thanks", "thank you", "okay", "yes", "no", "stop", "hello", "hi", "cancel"} {
		if !seen[p] {
			t.Errorf("%q is missing from the list", p)
		}
	}
}

// A few sentences are made of everyday words and are still not only chat: a
// sentence with other words in it is read as usual.
func TestEverydayCheckNeedsEveryWordToBeEveryday(t *testing.T) {
	for say, want := range map[string]bool{
		"thank you":                 true,
		"okay thank you very much":  true,
		"no no no":                  true,
		"hey tempo thanks":          true,
		"thank you for the music":   false,
		"hello mister sunshine":     false,
		"stop me now":               false,
		"goodbye yellow brick road": false,
		"yes sir that's my baby":    false,
		"":                          false,
	} {
		if got := everyday(normalize(say)); got != want {
			t.Errorf("everyday(%q) = %v, want %v", say, got, want)
		}
	}
}

// A bare mood or genre word asks for a kind of music far more often than it
// names a song, so it stays with the assistant even when a song has that name.
// With "play" in front of it the existing rule applies, and it plays the song.
func TestBareMoodAndGenreWordsStayWithTheAssistant(t *testing.T) {
	l := bareLib(t)
	for _, say := range []string{"happy", "jazz", "something relaxing", "relaxing music", "some jazz", "chill"} {
		t.Run(say, func(t *testing.T) {
			if res, _ := l.spoken(say); res.Match {
				t.Errorf("%q played %q, want a request for a kind of music left to the assistant", say, res.Name)
			}
		})
	}
	if res, _ := l.spoken("play happy"); !res.Match || res.Name != "Happy" {
		t.Errorf("play happy = %+v, want the song, as before", res)
	}
}

// What the grammar leaves to the assistant with a play word it leaves with none:
// music like something, the listening history, a decade, "this" and "it".
func TestBareSentencesTheAssistantOwnsStayThere(t *testing.T) {
	l := bareLib(t)
	for _, say := range []string{
		"songs like get lucky", "something similar to blinding lights", "my most played", "recently played songs",
		"songs from the nineties", "this", "it", "music", "the next song",
	} {
		t.Run(say, func(t *testing.T) {
			if res, _ := l.spoken(say); res.Match {
				t.Errorf("%q played %q", say, res.Name)
			}
		})
	}
}

// A song that already is a command in the grammar keeps its meaning: voice mode
// only tries a title when nothing else read the sentence.
func TestBareTitleOnlyWhenNothingElseReadsTheSentence(t *testing.T) {
	l := bareLib(t)
	for say, want := range map[string]Action{
		"clear the queue": ClearQueue,
		"what's playing":  WhatIsPlaying,
		"like this song":  Like,
	} {
		if res, _ := l.spoken(say); !res.Match || res.Action != want {
			t.Errorf("%q = %+v, want action %q", say, res, want)
		}
	}
}

// The trace of a sentence that was only chat says why, and keeps no words.
func TestEverydayPhraseTraceHoldsNoWords(t *testing.T) {
	l := bareLib(t)
	_, tr := l.spoken("thank you")
	for _, v := range tr.Attrs() {
		if s, ok := v.(string); ok && strings.Contains(strings.ToLower(s), "thank") {
			t.Errorf("trace attribute %q holds a word that was said", s)
		}
	}
	if tr.Reason != "everyday phrase" || tr.Outcome != "no match" {
		t.Errorf("trace = %+v", tr)
	}
}
