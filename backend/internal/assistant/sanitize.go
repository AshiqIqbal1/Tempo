package assistant

import (
	"strings"
	"unicode"
)

// Clean makes text from a tag, a request or a model safe to put in a prompt or a
// tool result: control characters and invisible format characters (bidi
// overrides, zero width characters and the tag characters used to hide text)
// are removed, every kind of line break and run of white space becomes one
// space, and the result is cut to at most maxRunes characters, ending in an
// ellipsis when it was cut. A maxRunes of 0 or less sets no cap.
func Clean(s string, maxRunes int) string {
	s = strings.ToValidUTF8(s, "")
	runes := make([]rune, 0, len(s))
	space := false
	for _, r := range s {
		switch {
		case unicode.IsSpace(r):
			space = len(runes) > 0
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r), unicode.Is(unicode.Co, r):
			// dropped
		default:
			if space {
				runes = append(runes, ' ')
				space = false
			}
			runes = append(runes, r)
		}
	}
	if maxRunes > 0 && len(runes) > maxRunes {
		runes = runes[:maxRunes-1]
		for len(runes) > 0 && runes[len(runes)-1] == ' ' {
			runes = runes[:len(runes)-1]
		}
		runes = append(runes, '…')
	}
	return string(runes)
}

// cleanUserText tidies what a person typed: control characters go, but line
// breaks and tabs stay.
func cleanUserText(s string) string {
	s = strings.ToValidUTF8(s, "")
	return strings.Map(func(r rune) rune {
		if r == '\n' || r == '\t' {
			return r
		}
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			return -1
		}
		return r
	}, s)
}
