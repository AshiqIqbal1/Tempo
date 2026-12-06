package voice

import "testing"

// A person says "seven rings"; a library writes "7 rings", and the other way
// round. They are one name, so they must compare as one, like "mister" and
// "Mr." do.
func TestNumberWordsAndDigitsAreOneName(t *testing.T) {
	same := [][2]string{
		{"seven rings", "7 Rings"},
		{"7 rings", "Seven Rings"},
		{"7 rings", "7 Rings"},
		{"one dance", "1 Dance"},
		{"1 dance", "One Dance"},
		{"two two two", "2 2 2"},
		{"aura ten ten", "Aura 10/10"},
		{"bandhu two zero", "Bandhu 2.0"},
		{"konjam one", "Konjam 1"},
		{"youre the 1", "You're the One"},
		{"nine to five", "9 to 5"},
		{"three doors down", "3 Doors Down"},
		{"maroon five", "Maroon 5"},
		{"twenty", "20"},
		{"twenty one guns", "21 Guns"},
		{"twenty-one guns", "21 Guns"},
		{"21 guns", "Twenty One Guns"},
		{"ninety nine problems", "99 Problems"},
		{"forty two", "42"},
		{"zero", "0"},
	}
	for _, p := range same {
		t.Run(p[0]+" vs "+p[1], func(t *testing.T) {
			if got := similarity(newText(p[0]), nameForms(p[1])); got != 100 {
				t.Errorf("similarity(%q, %q) = %d, want 100: they are the same name", p[0], p[1], got)
			}
		})
	}
}

// Only a whole number token is read as a number, and only up to 99. Digits that
// are part of another word, a longer number, a year or a model number stay as
// they are, so nothing that was a different name becomes the same name.
func TestOnlyWholeSmallNumbersAreSpelledOut(t *testing.T) {
	for in, want := range map[string][]string{
		"7 rings":        {"seven", "rings"},
		"Aura 10/10":     {"aura", "ten", "ten"},
		"21 Guns":        {"twenty", "one", "guns"},
		"99 Problems":    {"ninety", "nine", "problems"},
		"40":             {"forty"},
		"0":              {"zero"},
		"505":            {"505"},
		"1999":           {"1999"},
		"2000":           {"2000"},
		"Fahrenheit 451": {"fahrenheit", "451"},
		"7up":            {"7up"},
		"3d":             {"3d"},
		"24k magic":      {"24k", "magic"},
		"blink 182":      {"blink", "182"},
		"007":            {"007"},
		"100":            {"100"},
		"two":            {"two"},
	} {
		got := newText(in).words
		if len(got) != len(want) {
			t.Errorf("words of %q = %q, want %q", in, got, want)
			continue
		}
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("words of %q = %q, want %q", in, got, want)
				break
			}
		}
	}
}

// The numbers spelled out are only another way to read the text: the digits as
// they were written still count, so a name that was found before is still found.
func TestSpellingOutANumberOnlyAddsMatches(t *testing.T) {
	for _, p := range [][2]string{
		{"7", "7"},
		{"505", "505"},
		{"fahrenheit 451", "Fahrenheit 451"},
		{"21 guns", "21 Guns"},
		{"2 become 1", "2 Become 1"},
	} {
		if got := similarity(newText(p[0]), nameForms(p[1])); got != 100 {
			t.Errorf("similarity(%q, %q) = %d, want 100", p[0], p[1], got)
		}
	}
	// A different number is a different name.
	for _, p := range [][2]string{
		{"seven rings", "8 Rings"},
		{"7 rings", "Six Rings"},
		{"twenty one guns", "22 Guns"},
		{"two", "Three"},
	} {
		if got := similarity(newText(p[0]), nameForms(p[1])); got >= ConfidentScore {
			t.Errorf("similarity(%q, %q) = %d, want them told apart", p[0], p[1], got)
		}
	}
}

// What the owner asked for, said with a play word, in both directions.
func TestNumbersAreFoundBySpokenDigitsAndWords(t *testing.T) {
	l := newLib(t).add(
		song{"7 rings", "Ariana Grande", "thank u, next"},
		song{"One Dance", "Drake", "Views"},
		song{"2 Become 1", "Spice Girls", "Spice"},
		song{"21 Guns", "Green Day", "21st Century Breakdown"},
		song{"Aura 10/10", "Asha Rao", "Moonlit Reels"},
		song{"505", "Arctic Monkeys", "Favourite Worst Nightmare"},
		song{"Fahrenheit 451", "Dev Anand Kumar", "Paper Boats"},
		song{"Silver Rivers", "Asha Rao", "Moonlit Reels"},
	)
	for _, tc := range []struct{ say, name string }{
		{"play seven rings", "7 rings"},
		{"play 7 rings", "7 rings"},
		{"play 1 dance", "One Dance"},
		{"play one dance", "One Dance"},
		{"play two become one", "2 Become 1"},
		{"play 2 become 1", "2 Become 1"},
		{"play twenty one guns", "21 Guns"},
		{"play 21 guns", "21 Guns"},
		{"play aura ten ten", "Aura 10/10"},
		{"play 505", "505"},
		{"play fahrenheit 451", "Fahrenheit 451"},
	} {
		t.Run(tc.say, func(t *testing.T) {
			res, _ := l.resolve(tc.say)
			if !res.Match || res.Name != tc.name || !res.Confident {
				t.Fatalf("got match=%v name=%q confident=%v (%d, runner-up %d), want %q with no doubt", res.Match, res.Name, res.Confident, res.Confidence, res.RunnerUp, tc.name)
			}
		})
	}
	// The same words said alone in voice mode.
	for _, tc := range []struct{ say, name string }{
		{"seven rings", "7 rings"},
		{"one dance", "One Dance"},
		{"twenty one guns", "21 Guns"},
	} {
		if res, _ := l.spoken(tc.say); !res.Match || res.Name != tc.name {
			t.Errorf("spoken %q = %+v, want %q", tc.say, res, tc.name)
		}
	}
}
