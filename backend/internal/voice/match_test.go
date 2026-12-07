package voice

import "testing"

func TestPhoneticKey(t *testing.T) {
	same := [][2]string{
		{"munbe vaa", "moonbay vaa"},
		{"munbe vaa", "mumbai vaa"},
		{"munbe vaa", "munbe va"},
		{"kolaveri", "colavery"},
		{"tum", "toom"},
		{"hi", "hee"},
		{"phone", "fone"},
		{"queen", "kween"},
		{"nenjukkul", "nenjukul"},
		{"vaa", "waa"},
		{"shiva", "siva"},
		{"dhanush", "danush"},
	}
	for _, p := range same {
		if a, b := phoneticKey(newText(p[0])), phoneticKey(newText(p[1])); a != b {
			t.Errorf("phoneticKey(%q) = %q, phoneticKey(%q) = %q, want them equal", p[0], a, p[1], b)
		}
	}
	different := [][2]string{
		{"bat", "but"},
		{"cat", "cut"},
		{"love", "live"},
		{"get", "got"},
		{"time", "tame"},
		{"hello", "hollow"},
	}
	for _, p := range different {
		if a, b := phoneticKey(newText(p[0])), phoneticKey(newText(p[1])); a == b {
			t.Errorf("phoneticKey(%q) = phoneticKey(%q) = %q, want them to differ", p[0], p[1], a)
		}
	}
}

// similarity scores how well a spoken name fits a name in the library, 0 to
// 100. Only an exact match, ignoring case, spacing, accents and punctuation, is
// 100. Each row gives the range the score must fall in.
func TestSimilarity(t *testing.T) {
	tests := []struct {
		spoken, name string
		lo, hi       int
	}{
		// Exact, whatever the case, spacing or punctuation.
		{"munbe vaa", "Munbe Vaa", 100, 100},
		{"MUNBE   VAA", "munbe vaa", 100, 100},
		{"munbevaa", "Munbe Vaa", 100, 100},
		{"dont stop me now", "Don't Stop Me Now", 100, 100},
		{"beyonce", "Beyoncé", 100, 100},
		{"a r rahman", "A. R. Rahman", 100, 100},
		{"ar rahman", "A. R. Rahman", 100, 100},
		{"the beatles", "Beatles", 100, 100},
		{"beatles", "The Beatles", 100, 100},
		{"rock and roll", "Rock & Roll", 100, 100},
		// The same song with a note after the title: not the exact title, but as good as.
		{"get lucky", "Get Lucky (Radio Edit)", 99, 99},
		{"hotel california", "Hotel California - Remastered 2013", 99, 99},
		{"under pressure", "Under Pressure (feat. David Bowie)", 99, 99},

		// Said differently: the sound is the same.
		{"moonbay vaa", "Munbe Vaa", 90, 99},
		{"mumbai vaa", "Munbe Vaa", 90, 99},
		{"toom hee ho", "Tum Hi Ho", 90, 99},
		{"colavery dee", "Kolaveri Di", 90, 99},

		// A typo or two.
		{"bohemian rapsody", "Bohemian Rhapsody", 90, 99},
		{"radiohed", "Radiohead", 85, 95},
		{"blnding lights", "Blinding Lights", 90, 99},
		{"daft punks", "Daft Punk", 85, 95},
		{"munbe vee", "Munbe Vaa", 65, 84},

		// Part of a longer name.
		{"bohemian", "Bohemian Rhapsody", 85, 95},
		{"kolaveri", "Why This Kolaveri Di", 65, 84},
		{"lucky", "Get Lucky", 65, 84},
		{"come together daft punk", "Come Together", 0, 64}, // the artist is not in the song's name

		// Not close.
		{"love", "Lover", 0, 64},
		{"time", "Times", 0, 64},
		{"get lucky", "Instant Crush", 0, 20},
		{"zzzz", "Get Lucky", 0, 0},
		{"ab", "ac", 0, 0},
		{"", "Get Lucky", 0, 0},
		{"get lucky", "", 0, 0},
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

func TestConfident(t *testing.T) {
	// The threshold and the margin are named constants so they can be tuned.
	if ConfidentScore != 85 {
		t.Errorf("ConfidentScore = %d, the agreed default is 85", ConfidentScore)
	}
	tests := []struct {
		top, runnerUp int
		want          bool
	}{
		{100, 0, true},
		{ConfidentScore, 0, true},
		{ConfidentScore - 1, 0, false},
		{100, 100 - ConfidentMargin, true},
		{100, 100 - ConfidentMargin + 1, false},
		{100, 100, false},
		{90, 80, true},
		{95, 86, false},
		{0, 0, false},
	}
	for _, tc := range tests {
		if got := confident(tc.top, tc.runnerUp); got != tc.want {
			t.Errorf("confident(%d, %d) = %v, want %v", tc.top, tc.runnerUp, got, tc.want)
		}
	}
}

func TestEditDistance(t *testing.T) {
	tests := []struct {
		a, b  string
		bound int
		want  int
	}{
		{"kitten", "kitten", 2, 0},
		{"kitten", "sitten", 2, 1},
		{"kitten", "kiten", 2, 1},
		{"kitten", "kittens", 2, 1},
		{"kitten", "ktiten", 2, 1}, // two letters swapped is one edit
		{"kitten", "sitting", 2, -1},
		{"kitten", "sitting", 3, 3},
		{"abc", "xyz", 2, -1},
		{"", "ab", 2, 2},
		{"", "abc", 2, -1},
	}
	for _, tc := range tests {
		if got := editDistance([]rune(tc.a), []rune(tc.b), tc.bound); got != tc.want {
			t.Errorf("editDistance(%q, %q, %d) = %d, want %d", tc.a, tc.b, tc.bound, got, tc.want)
		}
	}
}
