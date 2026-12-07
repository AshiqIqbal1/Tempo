package db

import (
	"cmp"
	"slices"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// The closest search is for the moment a text search found nothing. Where the
// search wants every word and forgives a typo or two, this one is looser on
// purpose: a track qualifies when any one word of the query matches the title,
// the artist or the album, as the start of a word, as a part of one, or within
// a few edits of one. The tracks that match more of the words come first, then
// those that match them better (the same scores the ranking uses), then by
// title and id. It is only a guess at what was meant, so the caller must not
// treat the answer as a match.

// maxClosest bounds how many tracks one call may ask for.
const maxClosest = 100

// closestStopWords open too many titles to say anything about which track was
// meant. A query made of nothing else is still searched.
var closestStopWords = map[string]bool{
	"a": true, "an": true, "the": true, "of": true, "and": true, "or": true, "to": true,
	"in": true, "on": true, "at": true, "for": true, "by": true, "with": true, "from": true,
	"my": true, "me": true, "i": true, "is": true, "it": true, "you": true, "your": true,
	"feat": true, "ft": true,
}

// closestWords are the words of the query that the closest search looks for,
// each once.
func closestWords(words []word) []word {
	var content, all []word
	seen := map[string]bool{}
	for _, w := range words {
		if len(w.letter) < 2 || seen[w.fold] {
			continue
		}
		seen[w.fold] = true
		all = append(all, w)
		if !closestStopWords[w.fold] {
			content = append(content, w)
		}
	}
	if len(content) > 0 {
		return content
	}
	return all
}

// looseBudget is how many edits a word of this many letters may be off by in
// the closest search: one more than the exact search allows, for words long
// enough that it still means something. A short word must match as written.
func looseBudget(letters int) int {
	switch {
	case letters < 5:
		return 0
	case letters < 7:
		return 2
	}
	return 3
}

// closestColumns are the columns the closest search reads: the title, the
// artist and the album. A genre tag is too common to point at a track.
const closestColumns = 3

// closeScore scores how well one word of the query matches a candidate, or
// reports that it does not.
func (s *scorer) closeScore(c *candidate, w *word) (score int, ok bool) {
	best := -1
	consider := func(sc int) {
		if best < 0 || sc < best {
			best = sc
		}
	}
	for col := 0; col < closestColumns; col++ {
		k := matchKind(c.cols[col], w.fold)
		// Two letters are a word of their own or nothing: inside another word they
		// would match half the library.
		if k >= 0 && (len(w.letter) >= 3 || k == kindEqual || k == kindWord) {
			consider(k*kindCost + columnCost[col])
		}
	}
	if best >= 0 {
		return best, true
	}
	if budget := looseBudget(len(w.letter)); budget > 0 {
		wide := *w
		wide.budget = budget
		for col := 0; col < closestColumns; col++ {
			if d := s.nearest(c.cols[col], &wide); d >= 0 {
				consider((kindTypo+d)*kindCost + columnCost[col])
			}
		}
	}
	return best, best >= 0
}

// ClosestTracks returns the tracks that come nearest to text, at most limit of
// them, best first, for when a search found nothing. Tracks whose file is
// missing are left out and no path is returned. It returns ErrInvalidQuery for
// text that cannot be searched, and nothing for text with no word to look for.
func (db *DB) ClosestTracks(text string, limit int) ([]models.LibraryTrack, error) {
	sp, err := newSpec(Query{Text: text, Limit: 1})
	if err != nil {
		return nil, err
	}
	words := closestWords(sp.words)
	if len(words) == 0 || limit < 1 {
		return nil, nil
	}
	limit = min(limit, maxClosest)
	all, err := db.candidates(&spec{}, false)
	if err != nil {
		return nil, err
	}

	type hit struct {
		matched, score int
		title          string
		id             int64
	}
	sc := newScorer(&spec{})
	var hits []hit
	for i := range all {
		c := &all[i]
		h := hit{title: c.cols[colTitle], id: c.id}
		for j := range words {
			if score, ok := sc.closeScore(c, &words[j]); ok {
				h.matched++
				h.score += score
			}
		}
		if h.matched > 0 {
			hits = append(hits, h)
		}
	}
	slices.SortFunc(hits, func(a, b hit) int {
		return cmp.Or(cmp.Compare(b.matched, a.matched), cmp.Compare(a.score, b.score),
			strings.Compare(a.title, b.title), cmp.Compare(a.id, b.id))
	})
	ids := make([]int64, 0, min(len(hits), limit))
	for _, h := range hits[:min(len(hits), limit)] {
		ids = append(ids, h.id)
	}
	return db.TracksByIDs(ids)
}
