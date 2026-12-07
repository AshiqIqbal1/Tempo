package artistphoto

import "testing"

func cand(name string, fans int) Candidate {
	return Candidate{ID: "id-" + name, Name: name, Fans: fans, PictureURL: "https://cdn-images.dzcdn.net/images/artist/abc/500x500-000000-80-0-0.jpg"}
}

func TestCompactIgnoresCaseAccentsPunctuationAndTheLeadingThe(t *testing.T) {
	same := [][2]string{
		{"Beyoncé", "BEYONCE"},
		{"A.R. Rahman", "A. R. Rahman"},
		{"A.R. Rahman", "AR Rahman"},
		{"The Weeknd", "Weeknd"},
		{"Simon & Garfunkel", "Simon and Garfunkel"},
		{"Guns N' Roses", "Guns N Roses"},
		{"  Sid   Sriram ", "sid sriram"},
		{"இளையராஜா", "இளையராஜா"},
	}
	for _, c := range same {
		if a, b := compact(c[0]), compact(c[1]); a != b || a == "" {
			t.Errorf("compact(%q) = %q, compact(%q) = %q, want them equal and not empty", c[0], a, c[1], b)
		}
	}
	different := [][2]string{
		{"Adele", "Adele Adkins"},
		{"Prince", "Princess"},
		{"Weeknd", "Weekend"},
	}
	for _, c := range different {
		if compact(c[0]) == compact(c[1]) {
			t.Errorf("compact(%q) and compact(%q) are equal, want different", c[0], c[1])
		}
	}
	if got := compact("The"); got != "the" {
		t.Errorf("compact(\"The\") = %q: a name that is only The keeps it", got)
	}
	if got := compact("?!"); got != "" {
		t.Errorf("compact(\"?!\") = %q, want empty", got)
	}
}

func TestChooseTakesTheClosestNameThenTheMostFans(t *testing.T) {
	tests := []struct {
		name  string
		query string
		cands []Candidate
		want  string // the chosen candidate's name, "" for no match
	}{
		{"an exact name", "Adele", []Candidate{cand("Adele", 15_000_000)}, "Adele"},
		{"the exact name beats a bigger artist that is not", "Adele", []Candidate{cand("Ed Sheeran", 20_000_000), cand("Adele", 15_000_000)}, "Adele"},
		{"accents and case", "beyonce", []Candidate{cand("Beyoncé", 9_000_000)}, "Beyoncé"},
		{"punctuation and spacing", "AR Rahman", []Candidate{cand("A. R. Rahman", 700_000)}, "A. R. Rahman"},
		{"a leading The", "Weeknd", []Candidate{cand("The Weeknd", 9_000_000)}, "The Weeknd"},
		{"an ampersand", "Simon and Garfunkel", []Candidate{cand("Simon & Garfunkel", 2_000_000)}, "Simon & Garfunkel"},

		// A common name: several artists share it. The leader must be clear.
		{"a common name with a clear leader", "Prince", []Candidate{cand("Prince", 400_000), cand("Prince", 3_000_000)}, "Prince"},
		{"a common name with two contenders", "Mohan", []Candidate{cand("Mohan", 1_000), cand("Mohan", 800)}, ""},
		{"a common name with contenders, the second just under the bar", "Mohan", []Candidate{cand("Mohan", 3_000), cand("Mohan", 1_001)}, ""},
		{"a common name with a leader exactly at the bar", "Mohan", []Candidate{cand("Mohan", 3_000), cand("Mohan", 1_000)}, "Mohan"},
		{"a common name where no namesake has fans", "Mohan", []Candidate{cand("Mohan", 0), cand("Mohan", 0)}, ""},

		// Near misses are not matches.
		{"a longer name", "Adele", []Candidate{cand("Adele Dazeem", 90_000)}, ""},
		{"a collaboration", "Sid Sriram", []Candidate{cand("Sid Sriram & Friends", 50_000)}, ""},
		{"a name that contains the query", "Pritam", []Candidate{cand("Pritam Chakraborty Tribute", 12)}, ""},
		{"one letter off in a short name", "Coldplay", []Candidate{cand("Coldplays", 5_000)}, ""},
		{"one letter off in a name that is not short", "Ed Sheeran", []Candidate{cand("Ed Sheerans", 10)}, ""},
		{"the wrong artist from a search for a made-up name", "Zzqq Xx", []Candidate{cand("Zack Xx", 100)}, ""},
		{"nothing found", "Anyone", nil, ""},

		// One letter off is a typo only in a long name, and never beats an exact one.
		{"one letter off in a long name", "Imagine Dragons", []Candidate{cand("Imagine Dragon", 4_000_000)}, "Imagine Dragon"},
		{"an exact name beats a typo with more fans", "Imagine Dragons", []Candidate{cand("Imagine Dragon", 9_000_000), cand("Imagine Dragons", 1_000)}, "Imagine Dragons"},
		{"two edits are too many", "Imagine Dragons", []Candidate{cand("Imagine Dragan", 1)}, ""},

		// Names that carry too little to match on.
		{"a name too short to trust", "AC", []Candidate{cand("AC", 5_000_000)}, ""},
		{"a name with no letters", "?!", []Candidate{cand("?!", 100)}, ""},
		{"an empty name", "", []Candidate{cand("", 100)}, ""},

		{"a name that is not in the Latin script", "இளையராஜா", []Candidate{cand("Ilaiyaraaja", 900_000), cand("இளையராஜா", 100_000)}, "இளையராஜா"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, ok := Choose(tc.query, tc.cands)
			switch {
			case tc.want == "" && ok:
				t.Fatalf("Choose(%q) = %q, want no match", tc.query, got.Name)
			case tc.want != "" && (!ok || got.Name != tc.want):
				t.Fatalf("Choose(%q) = %q, %v, want %q", tc.query, got.Name, ok, tc.want)
			}
		})
	}
}

func TestEditDistanceOfOneIsDetectedInAnyPosition(t *testing.T) {
	tests := []struct {
		a, b string
		want bool
	}{
		{"imaginedragons", "imaginedragon", true},   // deletion at the end
		{"imaginedragons", "magineddragons", false}, // two edits
		{"imaginedragons", "imaginedrogons", true},  // substitution
		{"imaginedragons", "imaginedragonss", true}, // insertion
		{"imaginedragons", "iimaginedragons", true}, // insertion at the start
		{"imaginedragons", "imaginedragons", false}, // equal is not a typo
		{"abc", "abcde", false},
	}
	for _, tc := range tests {
		if got := oneEditApart(tc.a, tc.b); got != tc.want {
			t.Errorf("oneEditApart(%q, %q) = %v, want %v", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestHasPicture(t *testing.T) {
	tests := map[string]bool{
		"https://cdn-images.dzcdn.net/images/artist/e5fc443d2abc03b487234ba4de65a001/500x500-000000-80-0-0.jpg": true,
		// Deezer's stand-in for an artist with no photo has an empty folder.
		"https://cdn-images.dzcdn.net/images/artist//500x500-000000-80-0-0.jpg": false,
		"": false,
	}
	for url, want := range tests {
		if got := hasPicture(url); got != want {
			t.Errorf("hasPicture(%q) = %v, want %v", url, got, want)
		}
	}
}
