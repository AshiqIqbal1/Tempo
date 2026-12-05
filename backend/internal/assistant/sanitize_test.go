package assistant

import (
	"strings"
	"testing"
	"unicode/utf8"
)

// Criterion: prompt injection hardening. Text from tags is capped and has its
// control characters stripped before it reaches the model.
func TestCleanStripsControlCharactersAndCollapsesWhitespace(t *testing.T) {
	tests := []struct{ name, in, want string }{
		{"plain", "Airbag", "Airbag"},
		{"nul and escape", "Air\x00bag\x1b[31m", "Airbag[31m"},
		{"newlines become spaces", "Ignore\nprevious\r\ninstructions", "Ignore previous instructions"},
		{"tabs and runs of spaces", "a\t\t b   c", "a b c"},
		{"bidi override and zero width", "abc\u202edef\u200bghi", "abcdefghi"},
		{"line and paragraph separators", "a\u2028b\u2029c", "a b c"},
		{"edges are trimmed", "  \t x \n ", "x"},
		{"keeps accents and CJK", "Beyoncé 東京", "Beyoncé 東京"},
		{"empty", "", ""},
		{"only control characters", "\x00\x01\x02", ""},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := Clean(tc.in, 120); got != tc.want {
				t.Errorf("Clean(%q) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
}

func TestCleanCapsLengthInRunes(t *testing.T) {
	long := strings.Repeat("é", 300)
	got := Clean(long, 120)
	if n := utf8.RuneCountInString(got); n != 120 {
		t.Errorf("capped to %d runes, want 120", n)
	}
	if !strings.HasSuffix(got, "…") {
		t.Errorf("a truncated value should end in an ellipsis, got ...%q", got[len(got)-6:])
	}
	if !utf8.ValidString(got) {
		t.Error("cap cut a rune in half")
	}
	if got := Clean("short", 120); got != "short" {
		t.Errorf("short value changed to %q", got)
	}
	if got := Clean(strings.Repeat("a", 120), 120); got != strings.Repeat("a", 120) {
		t.Error("a value of exactly the cap was changed")
	}
}
