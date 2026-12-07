package voice

import (
	"strconv"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// An entity is one thing a sentence can name: a song, an album, an artist or a
// playlist. The library holds a row for every track, so rows are folded into
// entities first: the same song on two albums, or with and without a note
// after its title, is one song.
type entity struct {
	kind      Kind
	name      string // as the library writes it
	subtitle  string // the artist of a song or an album
	id        int64  // the track of a song, the playlist of a playlist
	album     string // the album of an album: its title as written
	rawArtist string // the artist tag of an album as written
	tracks    int    // the tracks of a playlist

	key        string // two entities with one key are the same thing
	nameFold   string // the squashed name; for a song, without its notes
	titleFold  string // for an album, the squashed name without its notes
	artistFold string // the squashed lead artist; for an artist, its own name

	forms       *forms // the name, and for songs and albums the artist as well
	artistForms *forms // the artist's name, for "by ..."
}

func playlistEntity(p Playlist) *entity {
	return &entity{
		kind: KindPlaylist, name: p.Name, id: p.ID, tracks: p.Tracks,
		key: "p|" + strconv.FormatInt(p.ID, 10), nameFold: newText(p.Name).squash, forms: nameForms(p.Name),
	}
}

// index is the entities of a set of library rows.
type index struct {
	version                string
	songs, albums, artists []*entity
}

// artistInfo is what is worked out once for each artist tag.
type artistInfo struct {
	forms     *forms // the tag as written, and its lead artist
	primary   string // the lead artist, as written
	primarySq string
}

// buildIndex folds rows, in id order, into entities.
func buildIndex(rows []Row) *index {
	ix := &index{}
	songs := map[string]*entity{}
	albums := map[string]bool{}
	artists := map[string]bool{}
	artistOf := map[string]*artistInfo{}
	type triple [3]string
	seen := map[triple]bool{}

	for _, row := range rows {
		t := triple{row.Title, row.Artist, row.Album}
		if seen[t] {
			continue
		}
		seen[t] = true

		info := artistOf[row.Artist]
		if info == nil {
			info = &artistInfo{primary: db.PrimaryArtist(row.Artist)}
			info.forms = nameForms(row.Artist)
			if p := newText(info.primary); p.squash != info.forms.full.squash && info.forms.core == nil {
				info.forms.core = p
			}
			info.primarySq = newText(info.primary).squash
			artistOf[row.Artist] = info

			if info.primarySq != "" && !artists[info.primarySq] {
				artists[info.primarySq] = true
				ix.artists = append(ix.artists, &entity{
					kind: KindArtist, name: info.primary, key: "r|" + info.primarySq,
					nameFold: info.primarySq, artistFold: info.primarySq, forms: nameForms(info.primary),
				})
			}
		}

		title := nameForms(row.Title)
		base := title.full
		if title.core != nil {
			base = title.core
		}
		if base.squash != "" {
			key := "s|" + base.squash + "|" + info.primarySq
			song := &entity{
				kind: KindSong, name: row.Title, subtitle: row.Artist, id: row.ID, album: row.Album,
				key: key, nameFold: base.squash, artistFold: info.primarySq,
				forms: title.withArtist(row.Artist), artistForms: info.forms,
			}
			if prev := songs[key]; prev == nil {
				songs[key] = song
				ix.songs = append(ix.songs, song)
			} else if prev.forms.core != nil && title.core == nil {
				*prev = *song // the same song written without a note is the one to show
			}
		}

		if album := newText(row.Album); album.squash != "" {
			key := "a|" + album.squash + "|" + newText(row.Artist).squash
			if !albums[key] {
				albums[key] = true
				forms := nameForms(row.Album)
				// A single is an album of its own with the song's name and the same
				// note after it ("Nethu (From "Jagame Thandhiram")"), so the album
				// is also known by its name without the note.
				titleFold := album.squash
				if forms.core != nil {
					titleFold = forms.core.squash
				}
				ix.albums = append(ix.albums, &entity{
					kind: KindAlbum, name: row.Album, subtitle: row.Artist, id: row.ID, album: row.Album, rawArtist: row.Artist,
					key: key, nameFold: album.squash, titleFold: titleFold, artistFold: info.primarySq,
					forms: forms.withArtist(row.Artist), artistForms: info.forms,
				})
			}
		}
	}
	return ix
}

// groups returns the entities a sentence may mean, by the kind it names.
func (ix *index) groups(kind Kind) [][]*entity {
	switch kind {
	case KindSong:
		return [][]*entity{ix.songs}
	case KindAlbum:
		return [][]*entity{ix.albums}
	case KindArtist:
		return [][]*entity{ix.artists}
	case KindPlaylist:
		return nil
	}
	return [][]*entity{ix.songs, ix.albums, ix.artists}
}

// A cand is an entity with the score of the best reading of the sentence.
type cand struct {
	e     *entity
	score int
}

// keepScore is the lowest score worth remembering: a runner-up under it never
// changes whether the best match is confident.
const keepScore = 50

// scoreAll compares every entity of the groups with each reading of the sentence.
// A reading with an artist can only mean a song or an album.
func scoreAll(interps []interp, groups ...[]*entity) []*cand {
	var out []*cand
	for _, g := range groups {
		for _, e := range g {
			best := 0
			for _, in := range interps {
				best = max(best, scoreEntity(e, in))
			}
			if best >= keepScore {
				out = append(out, &cand{e: e, score: best})
			}
		}
	}
	return out
}

func scoreEntity(e *entity, in interp) int {
	switch e.kind {
	case KindSong, KindAlbum:
		s := similarity(in.q, e.forms)
		if in.artist == nil {
			return s
		}
		if s == 0 {
			return 0
		}
		return (7*s + 3*similarity(in.artist, e.artistForms)) / 10
	}
	if in.artist != nil {
		return 0
	}
	return similarity(in.q, e.forms)
}

// kindPriority breaks a tie between different kinds of thing that score the same:
// "daft punk" is the artist before it is an album of that name, and "thriller" is
// the song before it is the album.
func kindPriority(k Kind) int {
	switch k {
	case KindArtist:
		return 0
	case KindSong:
		return 1
	case KindAlbum:
		return 2
	}
	return 3
}

// better orders candidates: score, then kind, then name and id, so that the
// same library always gives the same answer.
func better(a, b *cand) bool {
	switch {
	case a.score != b.score:
		return a.score > b.score
	case kindPriority(a.e.kind) != kindPriority(b.e.kind):
		return kindPriority(a.e.kind) < kindPriority(b.e.kind)
	case a.e.nameFold != b.e.nameFold:
		return a.e.nameFold < b.e.nameFold
	case a.e.artistFold != b.e.artistFold:
		return a.e.artistFold < b.e.artistFold
	}
	return a.e.id < b.e.id
}

// pick returns the best candidate and the score of the best one that is a
// different thing, which is the runner-up. A thing and the same thing in another
// form (the song and the album it is the title track of) do not count as rivals.
func pick(cands []*cand) (top *cand, runnerUp int) {
	for _, c := range cands {
		if top == nil || better(c, top) {
			top = c
		}
	}
	if top == nil {
		return nil, 0
	}
	for _, c := range cands {
		if c != top && !sameThing(top.e, c.e) {
			runnerUp = max(runnerUp, c.score)
		}
	}
	return top, runnerUp
}

func sameThing(a, b *entity) bool {
	if a.key == b.key {
		return true
	}
	if a.kind > b.kind {
		a, b = b, a
	}
	switch {
	case a.kind == KindSong && b.kind == KindAlbum: // the title track of an album, or of a single
		return a.nameFold == b.titleFold && a.artistFold == b.artistFold
	case a.kind == KindAlbum && b.kind == KindArtist: // an album named after its artist
		return a.nameFold == b.nameFold && a.artistFold == b.nameFold
	}
	return false
}
