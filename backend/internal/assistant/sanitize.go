package assistant

import (
	"regexp"
	"strings"
	"unicode"
)

// maxMarks is how many combining marks may follow one character. Real scripts
// need two or three; a longer stack only distorts the text around it.
const maxMarks = 3

// Clean makes text from a tag, a request or a model safe to put in a prompt or a
// tool result: control characters and invisible characters (bidi overrides,
// zero width characters, the tag characters and variation selectors used to
// hide text, and letters that only draw blank space) are removed, stacks of
// combining marks are cut to three, every kind of line break and run of white
// space becomes one space, and the result is cut to at most maxRunes
// characters, ending in an ellipsis when it was cut. A maxRunes of 0 or less
// sets no cap.
func Clean(s string, maxRunes int) string {
	s = strings.ToValidUTF8(s, "")
	runes := make([]rune, 0, len(s))
	space := false
	marks := 0
	for _, r := range s {
		switch {
		case unicode.IsSpace(r):
			space = len(runes) > 0
			marks = 0
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r), unicode.Is(unicode.Co, r), invisible(r):
			// dropped
		default:
			if unicode.In(r, unicode.Mn, unicode.Me) {
				if marks++; marks > maxMarks {
					continue
				}
			} else {
				marks = 0
			}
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

// invisible reports characters that draw nothing or blank space but are not
// format characters: filler letters, the grapheme joiner, Khmer inherent
// vowels, the blank braille cell, and the variation selectors that can carry a
// hidden message after any character.
func invisible(r rune) bool {
	switch r {
	case 0x034f, 0x115f, 0x1160, 0x17b4, 0x17b5, 0x2800, 0x3164, 0xffa0:
		return true
	}
	return r >= 0x180b && r <= 0x180f || r >= 0xfe00 && r <= 0xfe0f || r >= 0xe0100 && r <= 0xe01ef
}

// roleMarker is a bracketed chat role such as [INST] or [/SYSTEM].
var roleMarker = regexp.MustCompile(`(?i)\[\s*/?\s*(?:inst|sys|system|assistant|user|human|tool|developer)\s*\]`)

// neutralise changes the characters that make a tag, a chat template token or
// a code fence into look-alikes that mean nothing to a model: every angle
// bracket (also the full width and CJK forms) becomes a single angle quote, a
// backtick becomes an apostrophe, and a bracketed role marker gets round
// brackets. Each change replaces one character with one character, so a length
// cap holds before and after.
func neutralise(s string) string {
	s = strings.Map(func(r rune) rune {
		switch r {
		case '<', '\uff1c', '\ufe64', '\u3008', '\u300a', '\u2329', '\u27e8', '\u27ea', '\u276e':
			return '\u2039'
		case '>', '\uff1e', '\ufe65', '\u3009', '\u300b', '\u232a', '\u27e9', '\u27eb', '\u276f':
			return '\u203a'
		case '`':
			return '\''
		}
		return r
	}, s)
	return roleMarker.ReplaceAllStringFunc(s, func(m string) string { return "(" + m[1:len(m)-1] + ")" })
}

// Field makes one value that the library, or a playlist name the model wrote,
// safe to hand to the model: everything Clean does, with tags, chat template
// tokens, role markers and code fences neutralised so that a title cannot pose
// as part of the conversation. The text is kept as data and stays readable.
func Field(s string, maxRunes int) string {
	return Clean(neutralise(Clean(s, 0)), maxRunes)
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
