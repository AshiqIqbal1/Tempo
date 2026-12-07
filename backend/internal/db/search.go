package db

import (
	"cmp"
	"errors"
	"sort"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// ErrInvalidQuery is returned for a Query that cannot be run: text that is not
// valid UTF-8 or holds a NUL character, or a negative year.
var ErrInvalidQuery = errors.New("invalid track query")

// Query selects tracks from the library. It is the one description of "which
// tracks" that the REST routes and, later, the assistant's tools share. The
// zero value selects every track.
//
// Text is looked for in the title, artist, album and genre of each track. The
// artist, album and genre filters each look in one of those fields; all of
// them ignore case, accents and apostrophes, and a track must match every
// word. Year, Decade and the YearMin and YearMax range narrow the tracks by
// their year tag. Filters are exact, so only Text finds a track despite a typo.
//
// With Text the tracks come in order of relevance. Without it they come in id
// order. Either way After and Limit page through them with keysets: After is
// the Next cursor of the previous page, and Limit (at least 1) is the page
// size.
type Query struct {
	Text   string
	Artist string
	Album  string
	Genre  string
	Year   int // 0 for any year
	Decade int // the first year of a decade, 1990 for 1990 to 1999; 0 for any

	YearMin int // the earliest year; 0 leaves the range open
	YearMax int // the latest year; 0 leaves the range open

	After string
	Limit int
}

const (
	cursorSearch = "search"

	// maxQueryWords is the most words of Text or of one filter that are read.
	// More would only make a query that matches the same tracks.
	maxQueryWords = 16
	// trigramLen is the length of a word that the index can look up. A shorter
	// word is matched against the folded columns.
	trigramLen = 3
	// maxPhraseRunes bounds a phrase sent to the index; a longer word is also
	// matched in full against the folded columns of the rows it finds.
	maxPhraseRunes = 64
)

// word is one word of a query.
type word struct {
	raw    string // as typed
	fold   string // folded, which is what the index holds
	letter []rune // the letters and digits of fold, for typo matching
	long   bool   // fold is long enough for the trigram index
	whole  bool   // fold fits in one phrase sent to the index
	budget int    // the edits a typo match may be off by
}

func newWord(raw string) word {
	w := word{raw: raw, fold: Fold(raw)}
	w.letter = []rune(alnum(w.fold))
	n := utf8.RuneCountInString(w.fold)
	w.long = n >= trigramLen
	w.whole = n <= maxPhraseRunes
	switch n := len(w.letter); {
	case n < 5:
		w.budget = 0
	case n < 7:
		w.budget = 1
	default:
		w.budget = 2
	}
	return w
}

// indexed reports whether the index alone checks the word in full.
func (w word) indexed() bool { return w.long && w.whole }

func newWords(text string) []word {
	fields := strings.Fields(text)
	fields = fields[:min(len(fields), maxQueryWords)]
	words := make([]word, len(fields))
	for i, f := range fields {
		words[i] = newWord(f)
	}
	return words
}

// filter limits one column to rows that contain every word.
type filter struct {
	column string
	words  []word
}

// spec is a Query that has been checked and split into words.
type spec struct {
	Query
	words   []word
	filters []filter
}

func newSpec(q Query) (*spec, error) {
	if q.Limit < 1 {
		return nil, errBadLimit
	}
	if q.Year < 0 || q.Decade < 0 || q.YearMin < 0 || q.YearMax < 0 {
		return nil, ErrInvalidQuery
	}
	for _, s := range []string{q.Text, q.Artist, q.Album, q.Genre} {
		if !utf8.ValidString(s) || strings.ContainsRune(s, 0) {
			return nil, ErrInvalidQuery
		}
	}
	sp := &spec{Query: q, words: newWords(q.Text)}
	for _, f := range []filter{
		{"artist", newWords(q.Artist)}, {"album", newWords(q.Album)}, {"genre", newWords(q.Genre)},
	} {
		if len(f.words) > 0 {
			sp.filters = append(sp.filters, f)
		}
	}
	return sp, nil
}

// ftsPhrase quotes a folded word as an FTS5 phrase. Inside the quotes nothing
// is syntax except the quote itself, which is doubled.
func ftsPhrase(fold string) string {
	if r := []rune(fold); len(r) > maxPhraseRunes {
		fold = string(r[:maxPhraseRunes])
	}
	return `"` + strings.ReplaceAll(fold, `"`, `""`) + `"`
}

// match returns the FTS5 expression that the long words of the filters (and of
// the text, if withText) must satisfy, or "" if there are none. The text may
// match in any column; a filter's words must match in its column.
func (sp *spec) match(withText bool) string {
	var parts []string
	if withText {
		if terms := longPhrases(sp.words); len(terms) > 0 {
			parts = append(parts, "("+strings.Join(terms, " AND ")+")")
		}
	}
	for _, f := range sp.filters {
		if terms := longPhrases(f.words); len(terms) > 0 {
			parts = append(parts, f.column+" : ("+strings.Join(terms, " AND ")+")")
		}
	}
	return strings.Join(parts, " AND ")
}

func longPhrases(words []word) []string {
	var terms []string
	for _, w := range words {
		if w.long {
			terms = append(terms, ftsPhrase(w.fold))
		}
	}
	return terms
}

// conditions returns the SQL conditions on the tracks table (aliased t) for
// the words that the index cannot check in full and for the year, and their
// arguments.
func (sp *spec) conditions(withText bool) (conds []string, args []any) {
	contains := func(col string) string { return "instr(" + foldFunc + "(t." + col + "), ?) > 0" }
	if withText {
		for _, w := range sp.words {
			if w.indexed() {
				continue
			}
			conds = append(conds, "("+contains("title")+" OR "+contains("artist")+" OR "+contains("album")+" OR "+contains("genre")+")")
			args = append(args, w.fold, w.fold, w.fold, w.fold)
		}
	}
	for _, f := range sp.filters {
		for _, w := range f.words {
			if !w.indexed() {
				conds = append(conds, contains(f.column))
				args = append(args, w.fold)
			}
		}
	}
	if sp.Year > 0 {
		conds = append(conds, "t.year = ?")
		args = append(args, sp.Year)
	}
	if sp.Decade > 0 {
		start := sp.Decade - sp.Decade%10
		conds = append(conds, "t.year >= ? AND t.year < ?")
		args = append(args, max(start, 1), start+10)
	}
	if sp.YearMin > 0 {
		conds = append(conds, "t.year >= ?")
		args = append(args, sp.YearMin)
	}
	if sp.YearMax > 0 {
		conds = append(conds, "t.year > 0 AND t.year <= ?")
		args = append(args, sp.YearMax)
	}
	return conds, args
}

// qualifiedTrackColumns is trackColumns with every column of the tracks table
// written as alias.column, for queries that join the search index, which has
// columns of the same names. A test keeps it equal to trackColumns.
func qualifiedTrackColumns(alias string) string {
	a := alias + "."
	return a + "id, " + a + "title, " + a + "artist, " + a + "album, " + a + "path, " + a + "year, " + a + "genre, " + a + "duration, COALESCE(" + a + "art_hash, ''), " +
		accentOf(alias)
}

// selectSQL returns a query for the columns of the tracks that satisfy the
// spec: the filters, and the text too if withText. The tail is appended after
// the conditions. Rows from the index are read in rowid order, which is id
// order, so an ORDER BY id needs no sort.
func (sp *spec) selectSQL(columns string, withText bool, extra string, extraArgs ...any) (string, []any) {
	match := sp.match(withText)
	conds, args := sp.conditions(withText)
	var sb strings.Builder
	var out []any
	sb.WriteString("SELECT " + columns)
	if match != "" {
		sb.WriteString(" FROM track_search JOIN tracks t ON t.id = track_search.rowid WHERE track_search MATCH ? AND t." + notMissing)
		out = append(out, match)
	} else {
		sb.WriteString(" FROM tracks t WHERE t." + notMissing)
	}
	for _, c := range conds {
		sb.WriteString(" AND " + c)
	}
	out = append(out, args...)
	sb.WriteString(extra)
	return sb.String(), append(out, extraArgs...)
}

// listSQL returns the tracks of a query without text, in id order after afterID.
func (sp *spec) listSQL(afterID int64, limit int) (string, []any) {
	if sp.match(false) == "" {
		if conds, _ := sp.conditions(false); len(conds) == 0 {
			return tracksQuery(afterID, limit)
		}
	}
	order := "t.id"
	if sp.match(false) != "" {
		order = "track_search.rowid"
	}
	return sp.selectSQL(qualifiedTrackColumns("t"), false,
		" AND "+order+" > ? ORDER BY "+order+" LIMIT ?", afterID, limit)
}

// QueryTracks returns one page of the tracks that match q. It returns
// ErrInvalidCursor for a cursor that was not made for this kind of list, and
// ErrInvalidQuery for text it cannot search.
func (db *DB) QueryTracks(q Query) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	sp, err := newSpec(q)
	if err != nil {
		return page, err
	}
	if len(sp.words) == 0 {
		return db.listPage(sp)
	}
	return db.searchPage(sp)
}

// listPage serves a query without text: its tracks in id order.
func (db *DB) listPage(sp *spec) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	var afterID int64
	if sp.After != "" {
		_, ints, err := decodeCursor(sp.After, cursorTracks, 0, 1)
		if err != nil {
			return page, err
		}
		afterID = ints[0]
	}
	query, args := sp.listSQL(afterID, sp.Limit+1)
	tracks, err := db.queryTracks(query, args...)
	if err != nil {
		return page, err
	}
	return trackPage(tracks, sp.Limit, func(t models.Track) string {
		return encodeCursor(cursorTracks, nil, t.ID)
	}), nil
}

// rankedLibraryTracks returns the best matches for q.Text in order of
// relevance, at most q.Limit of them as the assistant's library rows, and how
// many tracks match in all. It is the search behind FindTracks. q.After is not
// used.
func (db *DB) rankedLibraryTracks(q Query) ([]models.LibraryTrack, int, error) {
	sp, err := newSpec(q)
	if err != nil {
		return nil, 0, err
	}
	keys, err := db.rank(sp)
	if err != nil || len(keys) == 0 {
		return nil, 0, err
	}
	total := len(keys)
	keys = keys[:min(total, q.Limit)]
	ids := make([]int64, len(keys))
	for i, k := range keys {
		ids[i] = k.id
	}
	tracks, err := db.TracksByIDs(ids)
	return tracks, total, err
}

// SearchTracks returns the best matches for text, at most limit of them. No
// text matches nothing. It is QueryTracks for a caller that wants one page.
func (db *DB) SearchTracks(text string, limit int) ([]models.Track, error) {
	if strings.TrimSpace(text) == "" {
		return nil, nil
	}
	page, err := db.QueryTracks(Query{Text: text, Limit: limit})
	return page.Items, err
}

// rankKey is where a track sorts in a text search: by score, then by folded
// title, then by id, which makes the order total.
type rankKey struct {
	score int64
	title string
	id    int64
}

func (a rankKey) compare(b rankKey) int {
	return cmp.Or(cmp.Compare(a.score, b.score), strings.Compare(a.title, b.title), cmp.Compare(a.id, b.id))
}

// searchPage serves a query with text: the matches in order of relevance,
// after the cursor. Each request ranks every match and keeps one page, so a
// page deep in the list costs what the first does, and the order depends on
// nothing but the query and the tracks, so it holds from page to page.
func (db *DB) searchPage(sp *spec) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	var after *rankKey
	if sp.After != "" {
		strs, ints, err := decodeCursor(sp.After, cursorSearch, 1, 2)
		if err != nil {
			return page, err
		}
		after = &rankKey{ints[0], strs[0], ints[1]}
	}

	keys, err := db.rank(sp)
	if err != nil {
		return page, err
	}
	if after != nil {
		i := sort.Search(len(keys), func(i int) bool { return keys[i].compare(*after) > 0 })
		keys = keys[i:]
	}
	keys = keys[:min(len(keys), sp.Limit+1)]

	ids := make([]int64, len(keys))
	for i, k := range keys {
		ids[i] = k.id
	}
	byID, err := db.tracksByID(ids)
	if err != nil {
		return page, err
	}
	var tracks []models.Track
	var kept []rankKey
	for _, k := range keys {
		if t, ok := byID[k.id]; ok { // a track gone since the ranking is skipped
			tracks = append(tracks, t)
			kept = append(kept, k)
		}
	}
	return makePage(tracks, sp.Limit, func(i int) string {
		return encodeCursor(cursorSearch, []string{kept[i].title}, kept[i].score, kept[i].id)
	}), nil
}
