package assistanttest

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"sync"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
)

// Library is an in-memory assistant.LibraryQuery over a list of tracks.
type Library struct {
	mu       sync.Mutex
	tracks   []assistant.Track
	caps     assistant.Capabilities
	history  assistant.HistoryResult
	histBy   map[string][]assistant.HistoryRow
	searches []assistant.SearchParams
	closest  []string
	histUser []int64
}

// NewLibrary returns a library of these tracks. Ids and album ids are the
// caller's.
func NewLibrary(tracks ...assistant.Track) *Library {
	return &Library{tracks: tracks, history: assistant.HistoryResult{Note: "Listening history is not recorded on this server yet."}}
}

// Standard is a small library used by the assistant's tests. Ids 1 to 3 are by
// Daft Punk, 4 and 5 by Nirvana, 6 and 7 by Radiohead, 8 by The Beatles.
func Standard() *Library {
	t := func(id int64, title, artist, album string, albumID int64, year int) assistant.Track {
		return assistant.Track{ID: id, Title: title, Artist: artist, Album: album, AlbumID: albumID, Year: year, Seconds: 200 + int(id)}
	}
	return NewLibrary(
		t(1, "Get Lucky", "Daft Punk", "Random Access Memories", 1, 2013),
		t(2, "Instant Crush", "Daft Punk", "Random Access Memories", 1, 2013),
		t(3, "Around the World", "Daft Punk", "Homework", 3, 1997),
		t(4, "Smells Like Teen Spirit", "Nirvana", "Nevermind", 4, 1991),
		t(5, "Come As You Are", "Nirvana", "Nevermind", 4, 1991),
		t(6, "Airbag", "Radiohead", "OK Computer", 6, 1997),
		t(7, "Paranoid Android", "Radiohead", "OK Computer", 6, 1997),
		t(8, "Come Together", "The Beatles", "Abbey Road", 8, 1969),
	)
}

// Add appends a track.
func (l *Library) Add(t assistant.Track) *Library {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.tracks = append(l.tracks, t)
	return l
}

// WithGenre makes the library report that it knows genres.
func (l *Library) WithGenre() *Library {
	l.caps.Genre = true
	return l
}

// WithHistory makes the library report listening history.
func (l *Library) WithHistory(rows ...assistant.HistoryRow) *Library {
	l.caps.History = true
	l.history = assistant.HistoryResult{Available: true, Rows: rows}
	return l
}

// WithHistoryBy sets the history rows that answer a lookup that ranks by "tracks",
// "artists" or "recent". A lookup by something else gets the rows of
// WithHistory.
func (l *Library) WithHistoryBy(by string, rows ...assistant.HistoryRow) *Library {
	l.caps.History = true
	if l.histBy == nil {
		l.histBy = map[string][]assistant.HistoryRow{}
	}
	l.histBy[by] = rows
	return l
}

// Searches returns the searches that were run.
func (l *Library) Searches() []assistant.SearchParams {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]assistant.SearchParams(nil), l.searches...)
}

// HistoryUsers returns the user id of every history lookup.
func (l *Library) HistoryUsers() []int64 {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]int64(nil), l.histUser...)
}

func (l *Library) Capabilities() assistant.Capabilities { return l.caps }

func (l *Library) Summary(context.Context) (assistant.Summary, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	artists, albums := map[string]bool{}, map[int64]bool{}
	for _, t := range l.tracks {
		artists[t.Artist] = true
		albums[t.AlbumID] = true
	}
	return assistant.Summary{Tracks: len(l.tracks), Artists: len(artists), Albums: len(albums)}, nil
}

func fold(s string) string { return strings.ToLower(s) }

func (l *Library) Search(_ context.Context, p assistant.SearchParams) (assistant.SearchResult, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.searches = append(l.searches, p)
	var out []assistant.Track
next:
	for _, t := range l.tracks {
		if p.Artist != "" && !strings.Contains(fold(t.Artist), fold(p.Artist)) {
			continue
		}
		if p.Album != "" && !strings.Contains(fold(t.Album), fold(p.Album)) {
			continue
		}
		if p.Genre != "" && !strings.Contains(fold(t.Genre), fold(p.Genre)) {
			continue
		}
		if p.YearMin > 0 && t.Year < p.YearMin || p.YearMax > 0 && t.Year > p.YearMax {
			continue
		}
		hay := fold(t.Title + " " + t.Artist + " " + t.Album)
		for _, w := range strings.Fields(fold(p.Query)) {
			if !strings.Contains(hay, w) {
				continue next
			}
		}
		out = append(out, t)
	}
	switch p.Sort {
	case "year_asc":
		sort.SliceStable(out, func(i, j int) bool { return out[i].Year < out[j].Year })
	case "year_desc":
		sort.SliceStable(out, func(i, j int) bool { return out[i].Year > out[j].Year })
	}
	total := len(out)
	if p.Limit > 0 && len(out) > p.Limit {
		out = out[:p.Limit]
	}
	return assistant.SearchResult{Total: total, Tracks: out}, nil
}

// Closest finds the tracks that share a word with text: a word of three letters
// or more that starts a word of the title, artist or album, or is started by
// one. The tracks that share more words come first, then the earlier ones.
func (l *Library) Closest(_ context.Context, text string, limit int) ([]assistant.Track, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.closest = append(l.closest, text)
	var words []string
	for _, w := range strings.Fields(fold(text)) {
		if len(w) >= 3 {
			words = append(words, w)
		}
	}
	type hit struct {
		t       assistant.Track
		matched int
	}
	var hits []hit
	for _, t := range l.tracks {
		tokens := strings.Fields(fold(t.Title + " " + t.Artist + " " + t.Album))
		matched := 0
		for _, w := range words {
			for _, tok := range tokens {
				if strings.HasPrefix(tok, w) || strings.HasPrefix(w, tok) && len(tok) >= 3 {
					matched++
					break
				}
			}
		}
		if matched > 0 {
			hits = append(hits, hit{t, matched})
		}
	}
	sort.SliceStable(hits, func(i, j int) bool { return hits[i].matched > hits[j].matched })
	var out []assistant.Track
	for _, h := range hits {
		if limit > 0 && len(out) >= limit {
			break
		}
		out = append(out, h.t)
	}
	return out, nil
}

// ClosestTexts returns the text of every closest search that was run.
func (l *Library) ClosestTexts() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]string(nil), l.closest...)
}

func (l *Library) Album(_ context.Context, p assistant.AlbumParams) (assistant.AlbumResult, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	groups := map[int64][]assistant.Track{}
	var order []int64
	for _, t := range l.tracks {
		match := p.AlbumID != 0 && t.AlbumID == p.AlbumID ||
			p.AlbumID == 0 && p.Title != "" && strings.Contains(fold(t.Album), fold(p.Title)) &&
				(p.Artist == "" || strings.Contains(fold(t.Artist), fold(p.Artist)))
		if !match {
			continue
		}
		if _, ok := groups[t.AlbumID]; !ok {
			order = append(order, t.AlbumID)
		}
		groups[t.AlbumID] = append(groups[t.AlbumID], t)
	}
	refs := make([]assistant.AlbumRef, 0, len(order))
	for _, id := range order {
		g := groups[id]
		refs = append(refs, assistant.AlbumRef{ID: id, Title: g[0].Album, Artist: g[0].Artist, Year: g[0].Year, TrackCount: len(g)})
	}
	switch len(refs) {
	case 0:
		return assistant.AlbumResult{}, nil
	case 1:
		return assistant.AlbumResult{Album: &refs[0], Tracks: groups[order[0]]}, nil
	}
	return assistant.AlbumResult{Candidates: refs}, nil
}

func (l *Library) Facets(_ context.Context, kind string, limit int) ([]assistant.Facet, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	counts := map[string]int{}
	for _, t := range l.tracks {
		switch kind {
		case "artist":
			counts[t.Artist]++
		case "genre":
			counts[t.Genre]++
		case "decade":
			counts[decade(t.Year)]++
		}
	}
	var out []assistant.Facet
	for k, v := range counts {
		out = append(out, assistant.Facet{Name: k, Count: v})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Count != out[j].Count {
			return out[i].Count > out[j].Count
		}
		return out[i].Name < out[j].Name
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func decade(year int) string { return fmt.Sprintf("%ds", year/10*10) }

func (l *Library) Tracks(_ context.Context, ids []int64) ([]assistant.Track, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	var out []assistant.Track
	for _, id := range ids {
		for _, t := range l.tracks {
			if t.ID == id {
				out = append(out, t)
				break
			}
		}
	}
	return out, nil
}

func (l *Library) History(_ context.Context, userID int64, p assistant.HistoryParams) (assistant.HistoryResult, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.histUser = append(l.histUser, userID)
	if rows, ok := l.histBy[p.By]; ok {
		rows = rows[:min(len(rows), max(p.Limit, 0))]
		return assistant.HistoryResult{Available: true, Rows: rows}, nil
	}
	return l.history, nil
}
