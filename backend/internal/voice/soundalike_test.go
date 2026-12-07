package voice

import (
	"slices"
	"testing"
)

// A person says "mister", "doctor" and "versus"; a library writes "Mr.", "Dr."
// and "vs.". They are one name, so they must compare as one, in either direction.
func TestSpokenFormsOfAbbreviationsAreOneName(t *testing.T) {
	same := [][2]string{
		{"mister minor", "Mr. Minor"},
		{"mr minor", "Mister Minor"},
		{"missus doubtfire", "Mrs. Doubtfire"},
		{"mrs doubtfire", "Missus Doubtfire"},
		{"doctor strange", "Dr. Strange"},
		{"dr strange", "Doctor Strange"},
		{"martin luther king junior", "Martin Luther King Jr."},
		{"cats versus dogs", "Cats vs. Dogs"},
		{"cats vs dogs", "Cats Versus Dogs"},
		{"the sheriff and mister sun", "The Sheriff & Mr. Sun"},
	}
	for _, p := range same {
		t.Run(p[0]+" vs "+p[1], func(t *testing.T) {
			if got := similarity(newText(p[0]), nameForms(p[1])); got != 100 {
				t.Errorf("similarity(%q, %q) = %d, want 100: they are the same name", p[0], p[1], got)
			}
		})
	}
}

// Only a whole word is an abbreviation. The letters inside another word are not.
func TestAbbreviationsAreWholeWordsOnly(t *testing.T) {
	if got := newText("Drive Mrs Vsop").words; len(got) != 3 || got[0] != "drive" || got[2] != "vsop" {
		t.Errorf("words = %q, want drive and vsop left as they are", got)
	}
	if got := newText("Dr Drive").words; len(got) != 2 || got[0] != "doctor" || got[1] != "drive" {
		t.Errorf("words = %q, want only the word dr spelled out", got)
	}
}

// A leading h that is not pronounced (hey for aye, hello for ello) must not make
// two names sound different. Names with an h inside, or a different vowel, still
// do. The ordinary phonetic key is left as it was; the h-free key is a second one.
func TestSoftKeyIgnoresALeadingH(t *testing.T) {
	same := [][2]string{
		{"hey", "aye"},
		{"hey", "ay"},
		{"hey", "eye"},
		{"hai", "ai"},
		{"hindi", "indi"},
		{"hey raja", "aye raja"},
		{"hey mister minor", "aye mr minor"},
	}
	for _, p := range same {
		if a, b := newText(p[0]).soft, newText(p[1]).soft; a != b {
			t.Errorf("soft key of %q = %q, of %q = %q, want them equal", p[0], a, p[1], b)
		}
	}
	different := [][2]string{
		{"hollow", "hello"},
		{"hat", "hit"},
		{"hot", "hut"},
		{"hello", "yellow"},
	}
	for _, p := range different {
		if a, b := newText(p[0]).soft, newText(p[1]).soft; a == b {
			t.Errorf("soft key of %q = soft key of %q = %q, want them to differ", p[0], p[1], a)
		}
	}
	// Nothing else about the ordinary key changed: it still keeps the h.
	if a, b := phoneticKey(newText("hey")), phoneticKey(newText("aye")); a == b {
		t.Errorf("phoneticKey(hey) = phoneticKey(aye) = %q, want the ordinary key unchanged", a)
	}
}

// soundAlikeLib is a library of invented names that have the shapes a real one
// has: a title that writes "Mr." and "Dr." where a person says "mister" and
// "doctor", and one that starts with a word a recognizer hears as another
// ("Aye" for "hey"). Aye Mr. Minor! is the one a real person asked for.
func soundAlikeLib(t *testing.T) *lib {
	return newLib(t).add(
		song{"Aye Mr. Minor!", "Asha Rao", "Moonlit Reels"},
		song{"Dr. Nova Calling", "Kiran Mehta", "Night Market"},
		song{"Mrs. Lantern", "Kiran Mehta", "Night Market"},
		song{"Cats vs. Crows", "Dev Anand Kumar", "Paper Boats"},
		song{"Aye Kanmani", "Vikram Das", "Quiet Harbour"},
		song{"Haiyo Mazhai", "Vikram Das", "Quiet Harbour"},
		song{"Silver Rivers", "Asha Rao", "Moonlit Reels"},
		song{"Hello Mister Sunshine", "Dev Anand Kumar", "Paper Boats"},
		song{"Minor Key Lullaby", "Asha Rao", "Moonlit Reels"},
		song{"Major Tom Returns", "Dev Anand Kumar", "Paper Boats"},
	)
}

// What a recognizer writes for a name is not what the library writes. Each of
// these is one song, heard another way, and must be played without a doubt.
func TestSoundAlikesResolveToOneClearWinner(t *testing.T) {
	l := soundAlikeLib(t)
	tests := []struct{ say, name string }{
		// The owner's own words, and the ways the same words are heard.
		{"play hey mister minor", "Aye Mr. Minor!"},
		{"play Hey Mister Minor", "Aye Mr. Minor!"},
		{"play aye mister minor", "Aye Mr. Minor!"},
		{"play eye mister minor", "Aye Mr. Minor!"},
		{"play ay mister minor", "Aye Mr. Minor!"},
		{"play hey mr minor", "Aye Mr. Minor!"},
		{"play hey mr. minor!", "Aye Mr. Minor!"},
		{"hey tempo, please play hey mister minor for me", "Aye Mr. Minor!"},
		{"play hey mister minor by asha rao", "Aye Mr. Minor!"},
		{"play hey mister minor next", "Aye Mr. Minor!"},
		// Abbreviations said in full.
		{"play doctor nova calling", "Dr. Nova Calling"},
		{"play missus lantern", "Mrs. Lantern"},
		{"play cats versus crows", "Cats vs. Crows"},
		// The same name written the short way by the recognizer.
		{"play dr nova calling", "Dr. Nova Calling"},
		{"play mrs lantern", "Mrs. Lantern"},
		// A silent h at the start of a word, in either direction.
		{"play hey kanmani", "Aye Kanmani"},
		{"play ay kanmani", "Aye Kanmani"},
		{"play ayo mazhai", "Haiyo Mazhai"},
		{"play aiyo mazhai", "Haiyo Mazhai"},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			res, _ := l.resolve(tc.say)
			if !res.Match || res.Name != tc.name {
				t.Fatalf("got match=%v name=%q confidence=%d, want %q", res.Match, res.Name, res.Confidence, tc.name)
			}
			if !res.Confident {
				t.Errorf("not confident: confidence %d, runner-up %d, want a clear winner", res.Confidence, res.RunnerUp)
			}
		})
	}
}

// Sounding a little like a name is not enough. These are different songs, or no
// song of the library, and must not play.
func TestDifferentNamesDoNotMatchBecauseOfSpokenForms(t *testing.T) {
	l := soundAlikeLib(t)
	for _, say := range []string{
		"play hey mister major",     // a different word for the last one
		"play doctor who",           // another name that starts like one
		"play missus minor",         // the wrong honorific for the right name is a different song
		"play mister nova calling",  // Dr. Nova Calling is not Mr.
		"play cats versus dogs",     // one word differs
		"play hey jude",             // starts with the same word
		"play hay fever",            // sounds like part of nothing
		"play aye aye captain",      // aye is a word of two titles, but the rest is not
		"play mister mister mister", // nothing is made of this
		"play major mister aye",     // the words, reversed
		"play hold my hand",         // an h word that is nothing here
		"play hi minor",             // too short a gap to the real title
		"play everything aye mr",    // a longer sentence than the name
		"play ay",                   // a single sound
		"play mr",                   // an honorific alone
		"play mister",               // an honorific alone
		"play versus",               // an honorific alone
	} {
		t.Run(say, func(t *testing.T) {
			res, _ := l.resolve(say)
			if res.Match && res.Confident {
				t.Errorf("%q played %q with confidence %d, want it left alone or at most a guess", say, res.Name, res.Confidence)
			}
		})
	}
}

// When two names fit what was said equally well, neither is chosen for the person:
// both are asked about. A name that is exactly what was said is never
// second-guessed.
func TestTwoSoundAlikesAreNotAClearWinner(t *testing.T) {
	l := newLib(t).add(
		song{"Aye Raja", "Asha Rao", "Moonlit Reels"},
		song{"Hey Raja", "Vikram Das", "Quiet Harbour"},
	)
	res, _ := l.resolve("play eyy raja")
	if !res.Match || res.Action != ChooseSong {
		t.Fatalf("got match=%v action=%q, want the two names asked about", res.Match, res.Action)
	}
	if got := titlesOf(res.Tracks); len(got) != 2 || !slices.Contains(got, "Aye Raja") || !slices.Contains(got, "Hey Raja") {
		t.Errorf("choices = %q, want the two names", got)
	}
	if res.Confident || res.RunnerUp < MinScore {
		t.Errorf("confident=%v with runner-up %d: the other name is as good a guess, so it must be unsure", res.Confident, res.RunnerUp)
	}
	res, _ = l.resolve("play hey raja")
	if !res.Match || res.Name != "Hey Raja" || !res.Confident {
		t.Errorf("play hey raja = %q confident=%v, want the name as spoken, with no doubt", res.Name, res.Confident)
	}
}

// Of two names that differ in one word, the one that was said wins by a clear
// margin: a sound-alike signal must not blur names that really are different.
func TestNeighbouringNamesStayApart(t *testing.T) {
	l := newLib(t).add(
		song{"Aye Mr. Minor!", "Asha Rao", "Moonlit Reels"},
		song{"Aye Mr. Major", "Asha Rao", "Moonlit Reels"},
		song{"Aye Mrs. Minor", "Vikram Das", "Quiet Harbour"},
	)
	for say, want := range map[string]string{
		"play hey mister minor": "Aye Mr. Minor!",
		"play hey mister major": "Aye Mr. Major",
		"play hey missus minor": "Aye Mrs. Minor",
		"play aye mister major": "Aye Mr. Major",
		"play aye missus minor": "Aye Mrs. Minor",
	} {
		res, _ := l.resolve(say)
		if !res.Match || res.Name != want || !res.Confident {
			t.Errorf("%q = match %v %q confident=%v (confidence %d, runner-up %d), want %q confidently", say, res.Match, res.Name, res.Confident, res.Confidence, res.RunnerUp, want)
		}
	}
}

// Spelling out an abbreviation must never cost a match the name had when it was
// compared as written: the extra reading only adds.
func TestSpellingOutAbbreviationsNeverLosesAMatch(t *testing.T) {
	tests := []struct {
		spoken, name string
		lo, hi       int
	}{
		{"mrbrightside", "Mr. Brightside", 100, 100}, // run together, as a recognizer sometimes does
		{"mr.brightside", "Mr. Brightside", 100, 100},
		{"r brightside", "Mr. Brightside", 85, 99}, // the m dropped
		{"mr brightseede", "Mr. Brightside", 90, 99},
		{"mr brightside", "Mister Brightside", 100, 100},
		{"mistr brightside", "Mr. Brightside", 90, 99}, // a typo inside the spoken form
		{"dr strange", "Dr. Strange", 100, 100},
		{"drstrange", "Dr. Strange", 100, 100},
	}
	for _, tc := range tests {
		t.Run(tc.spoken+" vs "+tc.name, func(t *testing.T) {
			got := similarity(newText(tc.spoken), nameForms(tc.name))
			if got < tc.lo || got > tc.hi {
				t.Errorf("similarity(%q, %q) = %d, want %d to %d", tc.spoken, tc.name, got, tc.lo, tc.hi)
			}
		})
	}
}

// A word that is one sound ("hey" and "hay" are both "ay") is a word of a longer
// name that was said another way: it still reads as that name, with no doubt.
func TestOneSoundWordsInALongerNameStayConfident(t *testing.T) {
	for _, p := range [][2]string{
		{"hay raja kanmani", "Hey Raja Kanmani"},
		{"hi raja kanmani", "Hi Raja Kanmani"},
		{"ay raja kanmani", "Hey Raja Kanmani"},
		{"tum high ho", "Tum Hi Ho"},
	} {
		if got := similarity(newText(p[0]), nameForms(p[1])); got < 95 {
			t.Errorf("similarity(%q, %q) = %d, want at least 95: the words sound the same", p[0], p[1], got)
		}
	}
}

// libraryShapes is a library of invented names that copy the sound-alike shapes
// found in a real library of mostly Tamil film music written in English letters:
// a spelling that drifts between two versions of one song, an h that a speaker or
// a recognizer adds to or drops from a vowel word, a title with "Mr." in it and an
// album named with "Mr. And Mrs.".
func libraryShapes(t *testing.T) *lib {
	return newLib(t).add(
		song{"Hey Chellam", "Asha Rao", "Moonlit Reels"},
		song{"Un Kanavil", "Asha Rao", "Moonlit Reels"},
		song{"Haiyo Kanmani", "Vikram Das", "Quiet Harbour"},
		song{"Mr. Moonwalker", "Dev Anand Kumar", "Paper Boats"},
		song{"Vennilaa Raagam", "Vikram Das", "Quiet Harbour"},
		song{"Suththi Mannan", "Kiran Mehta", "Night Market"},
		song{"Kuttu Kaadhal (From \"Mr. And Mrs. Ravi\")", "Kiran Mehta", "Mr. And Mrs. Ravi (Original Motion Picture Soundtrack)"},
		song{"Silver Rivers", "Asha Rao", "Moonlit Reels"},
		song{"Night Harbour", "Dev Anand Kumar", "Paper Boats"},
	)
}

// Real names have the same name spelled several ways, and a speaker's h comes and
// goes. Every one of these is the song the library holds, and is played with no doubt.
func TestSoundAlikeShapesOfARealLibraryResolve(t *testing.T) {
	l := libraryShapes(t)
	tests := []struct {
		say    string
		action Action
		name   string
	}{
		{"play aye chellam", PlaySong, "Hey Chellam"},
		{"play ey chellam", PlaySong, "Hey Chellam"},
		{"play hun kanavil", PlaySong, "Un Kanavil"},
		{"play ayo kanmani", PlaySong, "Haiyo Kanmani"},
		{"play aiyo kanmani", PlaySong, "Haiyo Kanmani"},
		{"play mister moonwalker", PlaySong, "Mr. Moonwalker"},
		{"play mr moonwalker", PlaySong, "Mr. Moonwalker"},
		{"play mistermoonwalker", PlaySong, "Mr. Moonwalker"},
		{"play vennila ragam", PlaySong, "Vennilaa Raagam"},
		{"play venilla raagam", PlaySong, "Vennilaa Raagam"},
		{"play suthi mannan", PlaySong, "Suththi Mannan"},
		{"play sutthi mannan", PlaySong, "Suththi Mannan"},
		{"play the album mister and missus ravi", PlayAlbum, "Mr. And Mrs. Ravi (Original Motion Picture Soundtrack)"},
		{"play kuttu kadhal", PlaySong, "Kuttu Kaadhal (From \"Mr. And Mrs. Ravi\")"},
		{"queue up hey chellam", AddToQueue, "Hey Chellam"},
		{"play hey chellam next", PlayNext, "Hey Chellam"},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			res, _ := l.resolve(tc.say)
			if !res.Match || res.Action != tc.action || res.Name != tc.name {
				t.Fatalf("got match=%v action=%q name=%q confidence=%d, want %q %q", res.Match, res.Action, res.Name, res.Confidence, tc.action, tc.name)
			}
			if !res.Confident {
				t.Errorf("not confident: confidence %d, runner-up %d", res.Confidence, res.RunnerUp)
			}
		})
	}
}

// Names that only share a word, a sound or a shape with something in the library
// are not it. These are the kinds of thing a recognizer writes for a request the
// library cannot meet, and they must be left to the assistant, or at worst offered
// as a guess, and never played as if sure.
func TestNearbyNamesOfARealLibraryAreNotPlayedWithConfidence(t *testing.T) {
	l := libraryShapes(t)
	for _, say := range []string{
		"play hey jude",
		"play hey chocolate",
		"play mister moonlight",
		"play missus moonwalker",
		"play doctor moonwalker",
		"play mister brightside",
		"play un kanavu kaadhal",
		"play ayo ramaiya",
		"play vennila nila nila",
		"play suthi suthi kannu",
		"play paper rivers",
		"play silver mister",
		"play ai ai ai",
		"play yo yo honey",
	} {
		t.Run(say, func(t *testing.T) {
			res, _ := l.resolve(say)
			if res.Match && res.Confident {
				t.Errorf("%q played %q with confidence %d, runner-up %d: want it left alone or at most a guess", say, res.Name, res.Confidence, res.RunnerUp)
			}
		})
	}
}
