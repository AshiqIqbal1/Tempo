package db

import (
	"database/sql/driver"
	"strings"
	"unicode"
	"unicode/utf8"

	"modernc.org/sqlite"
)

// foldFunc is the SQL name of Fold, for the query words that the index cannot
// check: those too short for a trigram and the rest of a long one.
const foldFunc = "tempo_fold"

func init() {
	sqlite.MustRegisterDeterministicScalarFunction(foldFunc, 1, func(_ *sqlite.FunctionContext, args []driver.Value) (driver.Value, error) {
		switch v := args[0].(type) {
		case string:
			return Fold(v), nil
		case []byte:
			return Fold(string(v)), nil
		case nil:
			return "", nil
		default:
			return v, nil
		}
	})
}

// Folding makes two spellings of a name compare equal: it ignores case and
// accents ("Beyoncé" and "beyonce"), writes the letters that are not an
// accented form of another one the way an English keyboard does ("Ænima" is
// "aenima", "Straße" is "strasse"), drops apostrophes ("Don't" and "dont"), and
// collapses runs of white space.
//
// The search index folds in two places that must agree. Fold does it for the
// text of a query and for ranking. The index itself folds with the triggers of
// migration 9: SQLite's trigram tokenizer lowercases and strips accents, and a
// chain of replace() calls built from specialFolds does the rest (see foldSQL).
// TestFoldAgreesWithTheIndex checks that they agree on every entry here.
//
// Changing specialFolds changes what the triggers of a new database do, so a
// change needs a migration that rebuilds the index for the databases that
// already have one.

// specialFolds are the letters and marks that the tokenizer does not fold, and
// what each one becomes. Both cases are listed because replace() runs before
// the tokenizer lowercases.
var specialFolds = []struct{ from, to string }{
	{"ß", "ss"}, {"ẞ", "ss"},
	{"æ", "ae"}, {"Æ", "ae"},
	{"œ", "oe"}, {"Œ", "oe"},
	{"ø", "o"}, {"Ø", "o"},
	{"đ", "d"}, {"Đ", "d"},
	{"ð", "d"}, {"Ð", "d"},
	{"þ", "th"}, {"Þ", "th"},
	{"ł", "l"}, {"Ł", "l"},
	{"ı", "i"},
	{"ĳ", "ij"}, {"Ĳ", "ij"},
	// Apostrophes: straight, curly, grave, modifier and acute.
	{"'", ""}, {"’", ""}, {"‘", ""}, {"`", ""}, {"ʼ", ""}, {"´", ""},
}

// baseLetters lists the accented forms of each lowercase Latin letter. It was
// generated from the Unicode decompositions of Latin-1, Latin Extended-A and
// -B, and Latin Extended Additional.
var baseLetters = map[rune]string{
	'a': "àáâãäåāăąǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ",
	'b': "ḃḅḇ",
	'c': "çćĉċčḉ",
	'd': "ďḋḍḏḑḓ",
	'e': "èéêëēĕėęěȅȇȩḕḗḙḛḝẹẻẽếềểễệ",
	'f': "ḟ",
	'g': "ĝğġģǧǵḡ",
	'h': "ĥȟḣḥḧḩḫẖ",
	'i': "ìíîïĩīĭįǐȉȋḭḯỉị",
	'j': "ĵǰ",
	'k': "ķǩḱḳḵ",
	'l': "ĺļľḷḹḻḽ",
	'm': "ḿṁṃ",
	'n': "ñńņňǹṅṇṉṋ",
	'o': "òóôõöōŏőơǒǫǭȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ",
	'p': "ṕṗ",
	'r': "ŕŗřȑȓṙṛṝṟ",
	's': "śŝşšșṡṣṥṧṩ",
	't': "ţťțṫṭṯṱẗ",
	'u': "ùúûüũūŭůűųưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự",
	'v': "ṽṿ",
	'w': "ŵẁẃẅẇẉẘ",
	'x': "ẋẍ",
	'y': "ýÿŷȳẏẙỳỵỷỹ",
	'z': "źżžẑẓẕ",
}

var (
	// foldRune maps a rune to what it folds to. Runes that are not in it
	// fold to their lower case.
	foldRune = func() map[rune]string {
		m := map[rune]string{}
		for base, accented := range baseLetters {
			for _, r := range accented {
				m[r] = string(base)
			}
		}
		for _, f := range specialFolds {
			r, _ := utf8.DecodeRuneInString(f.from)
			m[r] = f.to
		}
		return m
	}()
)

// Fold returns s in the form that search compares: lower case, without
// accents or apostrophes, with single spaces between words and none at the
// ends. It is idempotent.
func Fold(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	space := false
	for _, r := range s {
		if unicode.IsSpace(r) {
			space = b.Len() > 0
			continue
		}
		if r < utf8.RuneSelf {
			if r == '\'' || r == '`' {
				continue
			}
			if space {
				b.WriteByte(' ')
				space = false
			}
			if 'A' <= r && r <= 'Z' {
				r += 'a' - 'A'
			}
			b.WriteByte(byte(r))
			continue
		}
		out, ok := foldRune[r]
		if !ok {
			out, ok = foldRune[unicode.ToLower(r)]
		}
		if ok && out == "" {
			continue // an apostrophe
		}
		if space {
			b.WriteByte(' ')
			space = false
		}
		if ok {
			b.WriteString(out)
		} else {
			b.WriteRune(unicode.ToLower(r))
		}
	}
	return b.String()
}

// foldSQL returns an SQL expression that applies specialFolds to expr, for the
// triggers that feed the index. The tokenizer then lowercases and strips the
// accents it knows. Text of printable ASCII only holds no special letter, so
// it takes the short path that drops the two ASCII apostrophes; that is most
// tags, and it makes writing a track about twice as fast.
func foldSQL(expr string) string {
	full, ascii := expr, expr
	for _, f := range specialFolds {
		step := func(e string) string { return "replace(" + e + ", " + sqlString(f.from) + ", " + sqlString(f.to) + ")" }
		full = step(full)
		if r, _ := utf8.DecodeRuneInString(f.from); r < utf8.RuneSelf {
			ascii = step(ascii)
		}
	}
	return "CASE WHEN " + expr + " GLOB '*[^ -~]*' THEN " + full + " ELSE " + ascii + " END"
}

// sqlString quotes s as an SQL string literal.
func sqlString(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }

// isWordRune reports whether r belongs to a word: a letter or a digit.
func isWordRune(r rune) bool { return unicode.IsLetter(r) || unicode.IsDigit(r) }

// alnum returns the letters and digits of a folded word.
func alnum(s string) string {
	return strings.Map(func(r rune) rune {
		if isWordRune(r) {
			return r
		}
		return -1
	}, s)
}
