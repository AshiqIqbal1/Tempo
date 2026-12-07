package db

import (
	"database/sql"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Ranking. A text search finds its tracks in two stages and ranks them all
// with one score, where lower is better.
//
// The exact stage asks the trigram index for the tracks that contain every
// word of the query, folded, as a substring of a column (the words too short
// for the index are matched with LIKE). Those tracks are scored by how each
// word matches. If any of them matches every word at the start of a word of
// its title, artist, album or genre, the search is done.
//
// Otherwise the typo stage reads every track that passes the filters and adds
// the ones in which each word matches either exactly or within a few edits of
// a word of the track (a substitution, an insertion, a deletion, or two
// letters swapped each count as one edit). A word of 5 or 6 letters may be off
// by one edit, a word of 7 or more by two, and a shorter word must match
// exactly: a short word is within an edit of too many other words. The stage reads the whole filtered library, so its cost grows with
// the library, but it only runs when the exact stage found no good match.
//
// How a word matches a column decides its score, kind*4 plus a penalty for the
// column, so a better kind always beats a better column: the column is the
// title or equal to the word, starts with it, has it as a word, has a word
// that starts with it, has it inside a word, or has a typo of it at 1 or 2
// edits. The title counts most, then the artist and the album, and the genre
// least, so a genre never outranks an exact match in a name. A query of
// several words scores the sum of its words, each at its best column, or the
// score of the whole phrase in one column if that is lower. Ties go to the
// title, ignoring case and accents, and then to the id.

// colTitle is the index of the title in a candidate's columns, which are the
// title, artist, album and genre, in that order.
const colTitle = 0

// columnCost is added to the score of a word for the column it matched in, in
// the order title, artist, album, genre. It stays below kindCost for the name
// columns, and the genre's is above the worst exact kind so that a genre match
// ranks after a name match of the same word.
var columnCost = [4]int{0, 1, 2, 19}

// The kinds of match of a word in a column, best first.
const (
	kindEqual     = iota // the column is the word
	kindPrefix           // the column starts with the word
	kindWord             // the word is a whole word of the column
	kindWordStart        // the word starts a word of the column
	kindInside           // the word is inside a word of the column
	kindTypo             // a word of the column is within 0, 1 or 2 edits; kindTypo+edits

	kindCost = 4
	// alignedKind is the worst kind that counts as a good match.
	alignedKind = kindWordStart
	// unverified is the score of a word that the index matched but that
	// the ranking could not find again in the folded columns.
	unverified = kindInside * kindCost
)

// candidate is a track as the ranking sees it: its id and its folded title,
// artist, album and genre.
type candidate struct {
	id   int64
	cols [4]string
}

// candidates reads the tracks that satisfy the filters, and the text too if
// withText.
func (db *DB) candidates(sp *spec, withText bool) ([]candidate, error) {
	query, args := sp.selectSQL("t.id, t.title, t.artist, t.album, t.genre", withText, "")
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(rows *sql.Rows) (candidate, error) {
		var c candidate
		var raw [4]string
		if err := rows.Scan(&c.id, &raw[0], &raw[1], &raw[2], &raw[3]); err != nil {
			return c, err
		}
		for i, s := range raw {
			c.cols[i] = Fold(s)
		}
		return c, nil
	})
}

// rank returns the matches of the query, best first.
func (db *DB) rank(sp *spec) ([]rankKey, error) {
	sc := newScorer(sp)
	exact, err := db.candidates(sp, true)
	if err != nil {
		return nil, err
	}
	keys := make([]rankKey, 0, len(exact))
	seen := make(map[int64]bool, len(exact))
	good := false
	for i := range exact {
		c := &exact[i]
		score, aligned, _ := sc.score(c, false)
		keys = append(keys, rankKey{int64(score), c.cols[colTitle], c.id})
		seen[c.id] = true
		good = good || aligned
	}
	if !good {
		scan, err := db.candidates(sp, false)
		if err != nil {
			return nil, err
		}
		for i := range scan {
			c := &scan[i]
			if seen[c.id] {
				continue
			}
			if score, _, ok := sc.score(c, true); ok {
				keys = append(keys, rankKey{int64(score), c.cols[colTitle], c.id})
			}
		}
	}
	slices.SortFunc(keys, func(a, b rankKey) int { return a.compare(b) })
	return keys, nil
}

// tracksByID reads the tracks with these ids that are not missing.
func (db *DB) tracksByID(ids []int64) (map[int64]models.Track, error) {
	out := make(map[int64]models.Track, len(ids))
	for len(ids) > 0 {
		n := min(len(ids), idsPerStatement)
		args := make([]any, n)
		for i, id := range ids[:n] {
			args[i] = id
		}
		tracks, err := db.queryTracks("SELECT "+trackColumns+" FROM tracks WHERE "+notMissing+
			" AND id IN (?"+strings.Repeat(",?", n-1)+")", args...)
		if err != nil {
			return nil, err
		}
		for _, t := range tracks {
			out[t.ID] = t
		}
		ids = ids[n:]
	}
	return out, nil
}

// scorer scores candidates for one query. It keeps the buffers of the edit
// distance, so it must not be shared between goroutines.
type scorer struct {
	words  []word
	phrase string // the folded words joined by spaces; empty for fewer than two words
	prev2  []int
	prev   []int
	cur    []int
	runes  []rune
}

func newScorer(sp *spec) *scorer {
	s := &scorer{words: sp.words}
	if len(sp.words) > 1 {
		folds := make([]string, len(sp.words))
		for i, w := range sp.words {
			folds[i] = w.fold
		}
		if s.phrase = strings.Join(folds, " "); strings.Contains(s.phrase, "  ") {
			s.phrase = "" // a word that folds to nothing
		}
	}
	return s
}

// score ranks a candidate. With typos set, a word that matches nowhere
// exactly may match within its edit budget; without it, a word that the
// index matched but the ranking cannot find still scores, as unverified. ok is
// false when a word cannot be matched at all. aligned is true when every word
// matches exactly at the start of a word or better.
func (s *scorer) score(c *candidate, typos bool) (score int, aligned, ok bool) {
	aligned = true
	for i := range s.words {
		w := &s.words[i]
		ws, wordAligned, found := s.wordScore(&c.cols, w, typos)
		if !found {
			if typos {
				return 0, false, false
			}
			ws, wordAligned = unverified, false
		}
		score += ws
		aligned = aligned && wordAligned
	}
	if s.phrase != "" {
		for col, text := range c.cols {
			if k := matchKind(text, s.phrase); k >= 0 {
				score = min(score, k*kindCost+columnCost[col])
			}
		}
	}
	return score, aligned, true
}

// wordScore scores one word at its best column.
func (s *scorer) wordScore(cols *[4]string, w *word, typos bool) (score int, aligned, found bool) {
	if w.fold == "" {
		return unverified, false, true // an apostrophe on its own: nothing to match
	}
	best, bestKind := -1, 0
	for col, text := range cols {
		if k := matchKind(text, w.fold); k >= 0 {
			if sc := k*kindCost + columnCost[col]; best < 0 || sc < best {
				best, bestKind = sc, k
			}
		}
	}
	if best >= 0 {
		return best, bestKind <= alignedKind, true
	}
	if !typos || len(w.letter) == 0 {
		return 0, false, false
	}
	for col, text := range cols {
		if d := s.nearest(text, w); d >= 0 {
			if sc := (kindTypo+d)*kindCost + columnCost[col]; best < 0 || sc < best {
				best = sc
			}
		}
	}
	return best, false, best >= 0
}

// matchKind returns how word w (folded, punctuation included) matches the
// folded column text, as one of the kinds up to kindInside, or -1.
func matchKind(text, w string) int {
	if w == "" || len(text) < len(w) {
		return -1
	}
	if text == w {
		return kindEqual
	}
	best := -1
	for from := 0; from+len(w) <= len(text); {
		i := strings.Index(text[from:], w)
		if i < 0 {
			break
		}
		i += from
		startsWord := i == 0 || !endsWithWordRune(text[:i])
		endsWord := i+len(w) == len(text) || !startsWithWordRune(text[i+len(w):])
		var k int
		switch {
		case i == 0:
			k = kindPrefix
		case startsWord && endsWord:
			k = kindWord
		case startsWord:
			k = kindWordStart
		default:
			k = kindInside
		}
		if best < 0 || k < best {
			best = k
		}
		if best == kindPrefix {
			break
		}
		_, size := utf8.DecodeRuneInString(text[i:])
		from = i + size
	}
	return best
}

func endsWithWordRune(s string) bool {
	r, _ := utf8.DecodeLastRuneInString(s)
	return isWordRune(r)
}

func startsWithWordRune(s string) bool {
	r, _ := utf8.DecodeRuneInString(s)
	return isWordRune(r)
}

// nearest returns the fewest edits, up to the word's budget, between the word
// and a word of text, or -1 if no word of text is that close. Zero edits means
// they differ only in punctuation.
func (s *scorer) nearest(text string, w *word) int {
	best := -1
	bound := w.budget
	start := -1
	check := func(end int) {
		tok := text[start:end]
		start = -1
		if bound < 0 {
			return
		}
		if n := utf8.RuneCountInString(tok); n < len(w.letter)-bound || n > len(w.letter)+bound {
			return
		}
		s.runes = s.runes[:0]
		for _, r := range tok {
			s.runes = append(s.runes, r)
		}
		if d := s.distance(w.letter, s.runes, bound); d >= 0 {
			best, bound = d, d-1
		}
	}
	for i, r := range text {
		switch {
		case isWordRune(r) && start < 0:
			start = i
		case !isWordRune(r) && start >= 0:
			check(i)
		}
	}
	if start >= 0 {
		check(len(text))
	}
	return best
}

// distance returns the number of edits between a and b if it is at most
// bound, and -1 otherwise. An edit is the insertion, deletion or substitution
// of a letter, or the swap of two neighbours (optimal string alignment).
func (s *scorer) distance(a, b []rune, bound int) int {
	n, m := len(a), len(b)
	if n-m > bound || m-n > bound {
		return -1
	}
	if cap(s.prev) < m+1 {
		s.prev2, s.prev, s.cur = make([]int, m+1), make([]int, m+1), make([]int, m+1)
	}
	prev2, prev, cur := s.prev2[:m+1], s.prev[:m+1], s.cur[:m+1]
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
