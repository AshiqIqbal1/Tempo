package voice

import (
	"slices"
	"testing"
)

// singlesLib is made of titles found in a real library of Tamil film songs. A
// streaming single is released as an album of its own with the same name, and
// the name carries the same note as the song's title: the song "Nethu (From
// "Jagame Thandhiram")" is on the album "Nethu (From "Jagame Thandhiram")". The
// song and its single are one thing, whatever the note.
func singlesLib(t *testing.T) *lib {
	return newLib(t).add(
		song{`Nethu (From "Jagame Thandhiram")`, "Santhosh Narayanan/Dhanush", `Nethu (From "Jagame Thandhiram")`},
		song{"Nethu Adicha Sarakku", "Ratty Adhiththan/Sathyan Ilanko", "Nethu Adicha Sarakku"},
		song{"Netru Aval Irundhaal", "A.R. Rahman/Chinmayi/Vijay Prakash", "Maryan (Original Motion Picture Soundtrack)"},
		song{"Netru Illatha Maatram", "A.R. Rahman/Sujatha", "Pudhiya Mugam (Original Motion Picture Soundtrack)"},
		song{"Kadhale Kadhale", "Hiphop Tamizha/Shankar Mahadevan/Padmalatha", "Indru Netru Naalai (Original Motion Picture Soundtrack)"},
		song{"Naattu Koothu", "Rahul Sipligunj/Yazin Nizar/Maragadhamani/Madan Karky", "RRR [TAMIL]"},
		song{`Aaja Raja (From "KH x RK Reunion")`, "Anirudh Ravichander/Chintu", `Aaja Raja (From "KH x RK Reunion")`},
		song{"Adadaa Naana", "Darbuka Siva/Nakul Abhyankar", `Adadaa Naana (From 'Enai Noki Paayum Thota' Original Motion Picture Soundtrack)`},
		song{`Kanimaa (From "Retro")`, "Santhosh Narayanan/The Indian Choral Ensemble/Vivek", `Kanimaa (From "Retro")`},
		song{"Munbe Vaa", "A.R. Rahman/Shreya Ghoshal/Naresh Iyer", "Silunu Oru Kadhal"},
	)
}

const nethu = `Nethu (From "Jagame Thandhiram")`

func resolveAs(t *testing.T, l *lib, say string, spoken bool) Result {
	t.Helper()
	res, _, err := l.resolver.ResolveWith(t.Context(), l.user.ID, say, Options{Spoken: spoken})
	if err != nil {
		t.Fatalf("ResolveWith(%q): %v", say, err)
	}
	return res
}

// The song and the single it is on are one thing, so the title is not a tie
// between the two. The tie made every such song unsure: said with "play" the
// app hedged ("I think you meant"), and said alone in voice mode the resolver
// was "not sure" and gave the sentence to the assistant.
func TestASongAndItsSingleAreNotRivals(t *testing.T) {
	l := singlesLib(t)
	for _, tc := range []struct{ say, name string }{
		{"play nethu", nethu},
		{"play nethu from jagame thandhiram", nethu},
		{"play aaja raja", `Aaja Raja (From "KH x RK Reunion")`},
		{"play adadaa naana", "Adadaa Naana"},
		{"play kanimaa", `Kanimaa (From "Retro")`},
		{"play munbe vaa", "Munbe Vaa"}, // the case that always worked
	} {
		t.Run(tc.say, func(t *testing.T) {
			res := resolveAs(t, l, tc.say, false)
			if !res.Match || res.Action != PlaySong || res.Name != tc.name {
				t.Fatalf("got match=%v action=%q name=%q, want to play %q", res.Match, res.Action, res.Name, tc.name)
			}
			if !res.Confident {
				t.Errorf("confident = false (confidence %d, runner-up %d), want the song to play without a guess", res.Confidence, res.RunnerUp)
			}
		})
	}
}

// Said alone in voice mode the title is played when it is the same name or the
// same sound and the resolver is sure.
func TestASingleSaidAloneInVoiceModePlays(t *testing.T) {
	l := singlesLib(t)
	for _, tc := range []struct{ say, name string }{
		{"nethu", nethu},
		{"netu", nethu},
		{"nettu", nethu},
		{"aaja raja", `Aaja Raja (From "KH x RK Reunion")`},
		{"adadaa naana", "Adadaa Naana"},
	} {
		t.Run(tc.say, func(t *testing.T) {
			res := resolveAs(t, l, tc.say, true)
			if !res.Match || res.Action != PlaySong || res.Name != tc.name || !res.Confident {
				t.Fatalf("got match=%v action=%q name=%q confident=%v (confidence %d, runner-up %d), want %q played",
					res.Match, res.Action, res.Name, res.Confident, res.Confidence, res.RunnerUp, tc.name)
			}
		})
	}
}

// A recognizer spells a Tamil title in English letters in its own way. Each of
// these is the one song, and it is played at once.
func TestSpellingsOfNethuPlayTheSong(t *testing.T) {
	l := singlesLib(t)
	for _, say := range []string{
		"play nethu",
		"play netu",
		"play nettu",
		"play netthu",
		"play nethuh",
		"play nethoo",
		"play netoo",
		"play net u",
		"play nay too",
		"play nedu",
		"play nethu song",
		"play the nethu song",
		"play the song nethu",
		"play nethu please",
	} {
		t.Run(say, func(t *testing.T) {
			res := resolveAs(t, l, say, false)
			if !res.Match || res.Action != PlaySong || res.Name != nethu || !res.Confident {
				t.Fatalf("got match=%v action=%q name=%q confident=%v (confidence %d, runner-up %d), want %q played at once",
					res.Match, res.Action, res.Name, res.Confident, res.Confidence, res.RunnerUp, nethu)
			}
		})
	}
}

// A title that ends in "song" is still found by its whole name: reading
// "nethu song" as "nethu" only adds a reading.
func TestATitleThatEndsInSongKeepsItsName(t *testing.T) {
	l := newLib(t).add(
		song{"Kolaveri Song", "Dhanush", "3"},
		song{"Kolaveri", "Another Artist", "Other"},
	)
	res := resolveAs(t, l, "play kolaveri song", false)
	if !res.Match || res.Name != "Kolaveri Song" {
		t.Errorf("got %q, want the song whose whole title was said", res.Name)
	}
}

// Words that are near but not the same are not played at once, and two close
// songs are asked about instead of one being chosen for the person. "netru" is
// "yesterday" as the formal word, "nethu" as the spoken one, and the library
// has three songs that are about equally near.
func TestCloseSongsAreAskedAbout(t *testing.T) {
	l := singlesLib(t)
	res := resolveAs(t, l, "play netru", false)
	if !res.Match || res.Action != ChooseSong {
		t.Fatalf("got match=%v action=%q, want the choice of songs to be asked", res.Match, res.Action)
	}
	if res.Confident {
		t.Errorf("confident = true, want false: nothing is chosen yet")
	}
	got := titlesOf(res.Tracks)
	if len(got) < 2 || len(got) > MaxChoices {
		t.Fatalf("choices = %q, want two or three", got)
	}
	for _, want := range []string{"Netru Aval Irundhaal", "Netru Illatha Maatram"} {
		if !slices.Contains(got, want) {
			t.Errorf("choices = %q, want %q among them", got, want)
		}
	}
	if res.Mode != "replace" || res.Total != len(res.Tracks) {
		t.Errorf("mode = %q total = %d, want replace and %d", res.Mode, res.Total, len(res.Tracks))
	}
	seen := map[int64]bool{}
	for _, c := range res.Tracks {
		if seen[c.ID] {
			t.Errorf("choice %q is listed twice", c.Title)
		}
		seen[c.ID] = true
	}
}

// What is asked keeps what was said: "play next" asks which to play next.
func TestAChoiceKeepsHowItWasAsked(t *testing.T) {
	l := singlesLib(t)
	for _, tc := range []struct{ say, mode string }{
		{"play netru next", "next"},
		{"add netru to the queue", "append"},
		{"shuffle netru", "replace"},
	} {
		res := resolveAs(t, l, tc.say, false)
		if res.Action != ChooseSong || res.Mode != tc.mode {
			t.Errorf("%q: action=%q mode=%q, want a choice with mode %q", tc.say, res.Action, res.Mode, tc.mode)
		}
	}
}

// The two songs titled "Hello" are asked about, as the assistant would have
// asked, and a sentence that says which one is not.
func TestOneTitleByTwoArtistsIsAsked(t *testing.T) {
	l := fixtureLib(t)
	res := resolveAs(t, l, "play hello", false)
	if res.Action != ChooseSong || res.Confident {
		t.Fatalf("action=%q confident=%v, want the two songs asked about", res.Action, res.Confident)
	}
	if got := len(res.Tracks); got != 2 {
		t.Fatalf("choices = %d, want 2", got)
	}
	res = resolveAs(t, l, "play hello by adele", false)
	if res.Action != PlaySong || !res.Confident || res.Subtitle != "Adele" {
		t.Errorf("action=%q confident=%v subtitle=%q, want Hello by Adele played", res.Action, res.Confident, res.Subtitle)
	}
}

// Nothing is chosen for the person when only one thing is near: that stays a
// guess the app says it is, and a far one is not offered at all.
func TestOneNearSongIsAGuessNotAQuestion(t *testing.T) {
	l := fixtureLib(t)
	res := resolveAs(t, l, "play lucky", false)
	if res.Action != PlaySong || res.Confident || res.Name != "Get Lucky" {
		t.Errorf("action=%q confident=%v name=%q, want a guess at Get Lucky", res.Action, res.Confident, res.Name)
	}
}

// A song that is sure is never turned into a question, however many names
// are in the library.
func TestASureSongIsNeverAsked(t *testing.T) {
	l := singlesLib(t)
	for _, say := range []string{"play nethu adicha sarakku", "play munbe vaa", "play netru aval irundhaal"} {
		res := resolveAs(t, l, say, false)
		if res.Action != PlaySong || !res.Confident {
			t.Errorf("%q: action=%q confident=%v, want it played", say, res.Action, res.Confident)
		}
	}
}

// Said alone in voice mode, a title with two equally good songs is asked about
// too, where it used to be left to the assistant. A close spelling is not
// enough to ask: that is still left to the assistant.
func TestVoiceModeAsksAboutAnExactTie(t *testing.T) {
	l := fixtureLib(t)
	res := resolveAs(t, l, "play hello", true)
	if res.Action != ChooseSong {
		t.Errorf("with a play word: action=%q, want a choice", res.Action)
	}

	l = newLib(t).add(
		song{"Yesterday", "The Beatles", "Help!"},
		song{"Yesterday", "Boyz II Men", "II"},
		song{"Netru Aval Irundhaal", "A.R. Rahman/Chinmayi/Vijay Prakash", "Maryan"},
		song{"Netru Illatha Maatram", "A.R. Rahman/Sujatha", "Pudhiya Mugam"},
	)
	if res := resolveAs(t, l, "yesterday", true); res.Action != ChooseSong || len(res.Tracks) != 2 {
		t.Errorf("bare exact tie: action=%q choices=%d, want 2 asked about", res.Action, len(res.Tracks))
	}
	if res := resolveAs(t, l, "netru", true); res.Match {
		t.Errorf("bare near spelling matched %q (%q), want it left to the assistant", res.Name, res.Action)
	}
}
