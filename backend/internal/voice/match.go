package voice

import (
	"regexp"
	"strconv"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// Scores. Every comparison of what was said with a name in the library gives a
// whole number from 0 to 100:
//
//	100     the same, ignoring case, spacing, accents and punctuation. Nothing
//	        else scores 100.
//	99      the same song with a note after it, "Get Lucky (Radio Edit)".
//	95      the same sound spelled differently ("moonbay vaa" for "Munbe Vaa").
//	88      the same sound but for letters that spellings swap: d and t, b and p,
//	        g and k, "tr" and t ("nedu" for "Nethu").
//	up to 99  within a few typos: 100 less the share of letters that differ.
//	62 to 98  part of a longer name. The more of the name was said, the higher.
//	below MinScore  not a match.
//
// A score is only as good as the gap to the next one, which is what
// ConfidentMargin is for.

// text is a name or a phrase prepared for comparison.
type text struct {
	plain  []string // the letters and digits of each word, folded, as written
	words  []string // plain with each abbreviation spelled out (see spokenForms)
	squash string   // the words joined with nothing between them
	wkeys  []string // wordKey of each word
	lkeys  []string // looseKey of each wordKey
	key    string   // phoneticKey of the words: the wkeys joined
	soft   string   // the same, with softWordKey of each word
	loose  string   // the same, with looseKey of each word
	// asWritten is the same text with its abbreviations left as they are, or nil
	// when it has none. A comparison also tries it, so that spelling a word out
	// can add a match and never take one away ("mrbrightside", or "r brightside"
	// for "Mr. Brightside", which the spoken form "misterbrightside" is far from).
	asWritten *text
}

var articleThe = "the"

// spokenForms are the words a library writes short and a person says in full:
// the title "Mr. Minor" is said "mister minor", and a recognizer may write either.
// Both sides of a comparison are read in the spoken form, so that they meet. Only
// a whole word is changed, and only the abbreviations that are never also an
// ordinary word.
var spokenForms = map[string]string{
	"mr": "mister", "mrs": "missus", "dr": "doctor", "jr": "junior", "sr": "senior", "vs": "versus",
}

// Numbers up to 99 are read in the spoken form too: the title "7 Rings" is said
// "seven rings", and a recognizer may write either. Only a whole number token is
// changed. A longer number, a year, a model number or a number inside another
// word ("505", "1999", "24k", "7up") is left as it is, since there is no one way
// to say it.
var (
	unitWords = []string{
		"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
		"eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
	}
	tensWords = []string{"", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"}
)

// spokenWords has, for each token the library writes short, the words it is said as.
var spokenWords = func() map[string][]string {
	m := map[string][]string{}
	for short, full := range spokenForms {
		m[short] = []string{full}
	}
	for n := range 100 {
		digits := strconv.Itoa(n)
		switch {
		case n < len(unitWords):
			m[digits] = []string{unitWords[n]}
		case n%10 == 0:
			m[digits] = []string{tensWords[n/10]}
		default:
			m[digits] = []string{tensWords[n/10], unitWords[n%10]}
		}
	}
	return m
}()

// newText prepares s: it ignores case, accents, apostrophes, punctuation and
// spacing, reads & as "and", spells out abbreviations such as "Mr." and "Dr." and
// numbers such as "7" the way they are said, and leaves out a leading "the" ("The
// Beatles" is "Beatles", and the other way round).
func newText(s string) *text {
	folded := strings.ReplaceAll(db.Fold(s), "&", " and ")
	plain := strings.FieldsFunc(folded, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
	if len(plain) > 1 && plain[0] == articleThe {
		plain = plain[1:]
	}
	written := textOf(plain, plain)
	var said []string // the words as they are said, made when one of them is spelled out
	for i, w := range plain {
		full, ok := spokenWords[w]
		if !ok {
			if said != nil {
				said = append(said, w)
			}
			continue
		}
		if said == nil {
			said = append(make([]string, 0, len(plain)+2), plain[:i]...)
		}
		said = append(said, full...)
	}
	if said == nil {
		return written
	}
	t := textOf(plain, said)
	t.asWritten = written
	return t
}

// textOf prepares the words of a text, given as they were written and as they
// are read.
func textOf(plain, words []string) *text {
	t := &text{plain: plain, words: words, squash: strings.Join(words, ""), wkeys: make([]string, len(words)), lkeys: make([]string, len(words))}
	soft := make([]string, len(words))
	for i, w := range words {
		t.wkeys[i] = wordKey(w)
		t.lkeys[i] = looseKey(t.wkeys[i])
		soft[i] = softWordKey(w)
	}
	t.key, t.soft, t.loose = strings.Join(t.wkeys, ""), strings.Join(soft, ""), strings.Join(t.lkeys, "")
	return t
}

// The notes that follow a song's real title: "(Remastered)", "[Live]",
// " - Radio Edit", " feat. Someone".
var (
	bracketNote = regexp.MustCompile(`\s*[(\[][^)\]]*[)\]]`)
	dashNote    = regexp.MustCompile(`\s+[-\x{2013}\x{2014}]\s+.*$`)
	featNote    = regexp.MustCompile(`(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.*$`)
)

// coreName is name without its notes, or "" when it has none or nothing is left.
func coreName(name string) string {
	// Most titles have no note, and the three patterns are costly to run on
	// every name of a big library.
	lower := strings.ToLower(name)
	if !strings.ContainsAny(lower, "([\u2013\u2014") && !strings.Contains(lower, " - ") &&
		!strings.Contains(lower, " feat") && !strings.Contains(lower, " ft") {
		return ""
	}
	core := strings.TrimSpace(featNote.ReplaceAllString(dashNote.ReplaceAllString(bracketNote.ReplaceAllString(name, ""), ""), ""))
	if core == "" || core == name {
		return ""
	}
	return core
}

// forms are the texts one name can be matched as: as it is written, without its
// notes, and for a song or an album together with its artist, since people say
// "get lucky daft punk".
type forms struct {
	full *text
	core *text    // nil when the name has no notes
	both []string // squashes of "name artist" and "artist name"
}

// nameForms prepares a name.
func nameForms(name string) *forms {
	f := &forms{full: newText(name)}
	if core := coreName(name); core != "" {
		f.core = newText(core)
		if f.core.squash == f.full.squash {
			f.core = nil
		}
	}
	return f
}

// withArtist adds the forms that name an artist as well.
func (f *forms) withArtist(artist string) *forms {
	a := newText(artist).squash
	if a == "" {
		return f
	}
	base := f.full
	if f.core != nil {
		base = f.core
	}
	f.both = []string{base.squash + a, a + base.squash}
	return f
}

// Caps on what a form can score, so that the name itself always beats the same
// name with a note, which beats the name with its artist.
const (
	capCore = 99
	capBoth = 97
)

// similarity scores what was said, q, against a name.
func similarity(q *text, f *forms) int {
	if q.squash == "" || f.full.squash == "" {
		return 0
	}
	best := score(q, f.full)
	if f.core != nil {
		best = max(best, min(score(q, f.core), capCore))
	}
	for _, both := range f.both {
		if s := editScore(q.squash, both); s > 0 {
			best = max(best, min(s, capBoth))
		}
	}
	return best
}

// Scores of the kinds of near match; see the table at the top of this file.
const (
	scorePhonetic      = 95 // the same sound
	scoreLoose         = 88 // the same sound but for letters that spellings swap (d and t, b and p, g and k)
	scoreStartsWith    = 80 // the name starts with what was said, plus the share said
	scoreInside        = 72 // what was said is inside the name, plus the share said
	scoreAnyOrder      = 62 // the same words in another order, plus the share said
	shareScore         = 18 // the most that the share of the name said adds
	scoreSimilarMargin = 70 // a word must be at least this close to count as heard
)

// score compares two prepared texts: as they are read, and, when either had an
// abbreviation spelled out, as they were written. The better of the two counts.
func score(q, n *text) int {
	best := readScore(q, n)
	if q.asWritten != nil || n.asWritten != nil {
		best = max(best, readScore(orSelf(q.asWritten, q), orSelf(n.asWritten, n)))
	}
	return best
}

func orSelf(a, b *text) *text {
	if a != nil {
		return a
	}
	return b
}

// readScore compares two prepared texts, each in the one reading.
func readScore(q, n *text) int {
	if q.squash == n.squash {
		return 100
	}
	best := editScore(q.squash, n.squash)
	if q.key == n.key && len(q.key) >= 3 {
		best = max(best, scorePhonetic)
	} else if s := editScore(q.key, n.key); s > 0 {
		best = max(best, s*scorePhonetic/100)
	}
	if q.soft == n.soft && len(q.soft) >= 3 {
		best = max(best, scorePhonetic) // the same sound but for an h that is not said
	}
	if q.loose == n.loose && len(q.loose) >= minLooseKey {
		best = max(best, scoreLoose)
	}
	best = max(best, wordsScore(q, n))
	return min(best, 99)
}

// editBudget is how many edits a name of n letters (the shorter of the two
// compared) may be off by. A short name is within an edit of too many other
// names, so it must be exact.
func editBudget(n int) int {
	switch {
	case n < 5:
		return 0
	case n < 7:
		return 1
	case n < 10:
		return 2
	}
	return n / 4
}

// scratch holds the letters of the two strings an edit distance compares, so
// that comparing every name in the library allocates nothing.
type scratch struct{ a, b []rune }

var scratchPool = sync.Pool{New: func() any { return &scratch{} }}

func appendRunes(dst []rune, s string) []rune {
	for _, r := range s {
		dst = append(dst, r)
	}
	return dst
}

// editScore is 100 less the share of letters that differ, or 0 when they
// differ by more than the budget. It does not score equal strings: a caller
// that cares has compared them already.
func editScore(a, b string) int {
	short, long := utf8.RuneCountInString(a), utf8.RuneCountInString(b)
	if short > long {
		short, long = long, short
	}
	budget := editBudget(short)
	// Most names are far from what was said in length alone.
	if short < 3 || long-short > budget {
		return 0
	}
	sc := scratchPool.Get().(*scratch)
	sc.a, sc.b = appendRunes(sc.a[:0], a), appendRunes(sc.b[:0], b)
	d := editDistance(sc.a, sc.b, budget)
	scratchPool.Put(sc)
	if d < 0 {
		return 0
	}
	return 100 * (long - d) / long
}

// wordsScore scores a phrase that is made of the words of the name: part of it,
// in order or not, or the same words with a typo or a different spelling.
func wordsScore(q, n *text) int {
	if len(q.words) == 0 || len(n.words) == 0 {
		return 0
	}
	share := shareScore * len(q.squash) / len(n.squash)

	// Whole words, next to each other: "bohemian" in "Bohemian Rhapsody".
	if len(q.words) < len(n.words) {
		for i := 0; i+len(q.words) <= len(n.words); i++ {
			if equalWords(n.words[i:i+len(q.words)], q.words) {
				if i == 0 {
					return scoreStartsWith + share
				}
				return scoreInside + share
			}
		}
	}

	// Every word of the phrase is a word of the name, whatever the order, or
	// is close to one. Each word of the phrase needs a word of its own.
	if len(q.words) > len(n.words) {
		return 0
	}
	var usedBuf [16]bool
	used := usedBuf[:]
	if len(n.words) > len(usedBuf) {
		used = make([]bool, len(n.words))
	}
	var sum, weight, matched int
	inOrder, last := true, -1
	for i, qw := range q.words {
		bestSim, bestAt := 0, -1
		for j, nw := range n.words {
			if used[j] {
				continue
			}
			if s := wordSimilarity(qw, q.wkeys[i], q.lkeys[i], nw, n.wkeys[j], n.lkeys[j]); s > bestSim {
				bestSim, bestAt = s, j
			}
		}
		if bestSim < scoreSimilarMargin {
			return 0
		}
		used[bestAt] = true
		sum += bestSim * len(qw)
		weight += len(qw)
		matched += len(n.words[bestAt])
		if bestAt < last {
			inOrder = false
		}
		last = bestAt
	}
	avg := sum / weight
	if len(q.words) == len(n.words) && inOrder {
		return avg
	}
	coverage := 80 + 20*matched/len(n.squash) // the words of the name left unsaid cost up to a fifth
	got := avg * coverage / 100
	if !inOrder {
		got = got * 9 / 10
	}
	return got
}

func equalWords(a, b []string) bool {
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// minLooseKey is the shortest loose key that counts as the same sound: a short
// word has too many neighbours once its stops are folded together.
const minLooseKey = 4

// wordSimilarity scores two single words, 0 to 100, given their phonetic keys
// and their loose keys.
func wordSimilarity(a, ka, la, b, kb, lb string) int {
	if a == b {
		return 100
	}
	best := editScore(a, b)
	if ka == kb && len(ka) >= 2 {
		best = max(best, scorePhonetic)
	} else if s := editScore(ka, kb); s > 0 {
		best = max(best, s*scorePhonetic/100)
	}
	if la == lb && len(la) >= minLooseKey {
		best = max(best, scoreLoose)
	}
	return best
}

// editDistance returns the number of edits between a and b if it is at most
// bound, and -1 otherwise. An edit is the insertion, deletion or substitution
// of a letter, or the swap of two neighbours (optimal string alignment).
func editDistance(a, b []rune, bound int) int {
	n, m := len(a), len(b)
	if n-m > bound || m-n > bound {
		return -1
	}
	var stack [3][64]int
	var prev2, prev, cur []int
	if m+1 <= len(stack[0]) {
		prev2, prev, cur = stack[0][:m+1], stack[1][:m+1], stack[2][:m+1]
	} else {
		prev2, prev, cur = make([]int, m+1), make([]int, m+1), make([]int, m+1)
	}
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= n; i++ {
		cur[0] = i
		rowMin := i
		for j := 1; j <= m; j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			v := min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
			if i > 1 && j > 1 && a[i-1] == b[j-2] && a[i-2] == b[j-1] {
				v = min(v, prev2[j-2]+1)
			}
			cur[j] = v
			rowMin = min(rowMin, v)
		}
		if rowMin > bound {
			return -1
		}
		prev2, prev, cur = prev, cur, prev2
	}
	if prev[m] > bound {
		return -1
	}
	return prev[m]
}
