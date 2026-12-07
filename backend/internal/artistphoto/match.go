package artistphoto

import (
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// Candidate is one artist the photo service answered a search with.
type Candidate struct {
	ID         string
	Name       string
	Fans       int
	PictureURL string
}

const (
	// minNameLen is the shortest name, in letters and digits, that is looked
	// up. A name this short matches too many artists to trust.
	minNameLen = 3
	// minTypoLen is the shortest name that may differ from the candidate by
	// one letter. In a shorter name one letter is a different name.
	minTypoLen = 10
	// clearLead is how many times more fans the best of several equally close
	// candidates needs than the next one. Without a clear leader the name is
	// ambiguous and gets no photo: a wrong photo is worse than none.
	clearLead = 3
)

// compact reduces a name to the letters and digits that tell it apart, so that
// two spellings of the same name are equal: it ignores case, accents,
// apostrophes, punctuation and spacing, reads "&" as "and", and drops a
// leading "The" (unless that is the whole name).
func compact(name string) string {
	folded := strings.ReplaceAll(db.Fold(name), "&", " and ")
	if rest, ok := strings.CutPrefix(strings.TrimSpace(folded), "the "); ok && strings.TrimSpace(rest) != "" {
		folded = rest
	}
	var b strings.Builder
	for _, r := range folded {
		if unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.IsMark(r) {
			b.WriteRune(unicode.ToLower(r))
		}
	}
	return b.String()
}

// oneEditApart reports whether a and b differ by exactly one inserted,
// deleted or substituted letter.
func oneEditApart(a, b string) bool {
	x, y := []rune(a), []rune(b)
	if len(x) < len(y) {
		x, y = y, x
	}
	if len(x)-len(y) > 1 || string(x) == string(y) {
		return false
	}
	i := 0
	for i < len(y) && x[i] == y[i] {
		i++
	}
	if len(x) == len(y) {
		return string(x[i+1:]) == string(y[i+1:])
	}
	return string(x[i+1:]) == string(y[i:])
}

// hasPicture reports whether a picture address names a real photo. Deezer
// answers an artist it has no photo of with the address of a stand-in whose
// image folder is empty.
func hasPicture(url string) bool {
	return url != "" && !strings.Contains(url, "/artist//")
}

type closeness int

const (
	tierNone  closeness = iota
	tierTypo            // one letter off, in a long name
	tierExact           // the same name once case, accents and punctuation are ignored
)

func tierOf(key, candidateKey string) closeness {
	switch {
	case candidateKey == key:
		return tierExact
	case utf8.RuneCountInString(key) >= minTypoLen && oneEditApart(key, candidateKey):
		return tierTypo
	}
	return tierNone
}

// Choose picks the artist a library name stands for, or reports that none of
// the candidates is close enough to trust. The closest name wins; among names
// equally close, the one with the most fans, provided it has clearly more than
// the next. A candidate that has no photo still wins on its name, so that a
// namesake that has a photo is never shown in its place.
func Choose(name string, candidates []Candidate) (Candidate, bool) {
	key := compact(name)
	if utf8.RuneCountInString(key) < minNameLen {
		return Candidate{}, false
	}
	best := tierNone
	var pool []Candidate
	for _, c := range candidates {
		switch tier := tierOf(key, compact(c.Name)); {
		case tier == tierNone:
		case tier > best:
			best, pool = tier, []Candidate{c}
		case tier == best:
			pool = append(pool, c)
		}
	}
	if len(pool) == 0 {
		return Candidate{}, false
	}
	sort.SliceStable(pool, func(i, j int) bool { return pool[i].Fans > pool[j].Fans })
	if len(pool) > 1 && (pool[0].Fans == 0 || pool[0].Fans < clearLead*pool[1].Fans) {
		return Candidate{}, false
	}
	return pool[0], true
}
