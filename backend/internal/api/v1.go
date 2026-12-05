package api

import (
	"errors"
	"net/http"
	"net/url"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Every list under /api/v1 answers {"items":[...],"next":"..."}. Lists that
// grow with the library are keyset-paginated: ?limit= (default 100, at most
// 500) sets the page size, and ?after= takes the next value of the previous
// page, which is an opaque string. next is null on the last page. There is no
// offset, so a deep page costs the same as the first.

// defaultPageSize is the page size when the client sends no limit. A search
// answers with fewer by default, as it always has.
const (
	defaultPageSize = 100
	searchPageSize  = 30
)

var errBadCursor = badRequest("The after parameter must be the next value from the previous page.")

// pageParams reads ?limit= and ?after=.
func pageParams(q url.Values) (after string, limit int, err error) {
	limit, err = limitParam(q, defaultPageSize)
	if err != nil {
		return "", 0, err
	}
	return q.Get("after"), limit, nil
}

// pageError maps a store error from a paginated list to an API error.
func pageError(err error) error {
	if errors.Is(err, db.ErrInvalidCursor) {
		return errBadCursor
	}
	if errors.Is(err, db.ErrInvalidQuery) {
		return errBadSearchText
	}
	return internalError(err)
}

// singlePage wraps a list that is returned whole: there is no next page.
func singlePage[T any](items []T) models.Page[T] {
	return models.Page[T]{Items: nonNil(items)}
}

// writeTrackPage sends a page of tracks with library-relative paths.
func (a *Router) writeTrackPage(w http.ResponseWriter, r *http.Request, page models.Page[models.Track]) error {
	for i := range page.Items {
		page.Items[i].Path = a.publicPath(page.Items[i].Path)
	}
	return writeJSON(w, r, http.StatusOK, page)
}

// v1ListTracks lists the tracks in id order, or in order of relevance when
// ?q= is given. The filters ?artist=, ?album=, ?genre=, ?year= and ?decade=
// narrow the list; see trackQuery.
func (a *Router) v1ListTracks(w http.ResponseWriter, r *http.Request) error {
	q, err := trackQuery(r.URL.Query(), defaultPageSize)
	if err != nil {
		return err
	}
	page, err := a.store.QueryTracks(q)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}

// v1SearchTracks lists the tracks that match ?q= and the filters, best first,
// keyset-paginated like every list. With no query and no filter it is empty.
func (a *Router) v1SearchTracks(w http.ResponseWriter, r *http.Request) error {
	q, err := trackQuery(r.URL.Query(), searchPageSize)
	if err != nil {
		return err
	}
	if !hasCriteria(q) {
		return a.writeTrackPage(w, r, singlePage[models.Track](nil))
	}
	page, err := a.store.QueryTracks(q)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}

// v1ShuffleTracks returns a random sample, at most limit tracks, in one page.
func (a *Router) v1ShuffleTracks(w http.ResponseWriter, r *http.Request) error {
	tracks, err := a.shuffleResults(r)
	if err != nil {
		return err
	}
	return a.writeTrackPage(w, r, singlePage(tracks))
}

// v1ListArtists lists every artist sorted by name. ?q= keeps the artists
// whose name contains the text.
func (a *Router) v1ListArtists(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	after, limit, err := pageParams(q)
	if err != nil {
		return err
	}
	page, err := a.store.ListArtists(q.Get("q"), after, limit)
	if err != nil {
		return pageError(err)
	}
	return writeJSON(w, r, http.StatusOK, page)
}

func (a *Router) v1ArtistTracks(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	name := q.Get("name")
	if name == "" {
		return badRequest("The name parameter is required.")
	}
	after, limit, err := pageParams(q)
	if err != nil {
		return err
	}
	page, err := a.store.ListArtistTracks(name, after, limit)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}

func (a *Router) v1ListAlbums(w http.ResponseWriter, r *http.Request) error {
	after, limit, err := pageParams(r.URL.Query())
	if err != nil {
		return err
	}
	page, err := a.store.ListAlbums(after, limit)
	if err != nil {
		return pageError(err)
	}
	return writeJSON(w, r, http.StatusOK, page)
}

func (a *Router) v1AlbumTracks(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	album := q.Get("album")
	if album == "" {
		return badRequest("The album parameter is required.")
	}
	after, limit, err := pageParams(q)
	if err != nil {
		return err
	}
	page, err := a.store.ListAlbumTracks(album, q.Get("artist"), after, limit)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}

func (a *Router) v1PlaylistTracks(w http.ResponseWriter, r *http.Request) error {
	id, err := playlistPathID(r)
	if err != nil {
		return err
	}
	after, limit, err := pageParams(r.URL.Query())
	if err != nil {
		return err
	}
	if id < 0 {
		b, ok, err := a.builtinByID(id)
		switch {
		case err != nil:
			return internalError(err)
		case !ok:
			return errPlaylistNotFound
		}
		return a.smartTrackPage(w, r, b.rules, b.folders, after, limit)
	}
	info, err := a.visiblePlaylist(r, id)
	if err != nil {
		return err
	}
	if info.rules != nil {
		return a.smartTrackPage(w, r, *info.rules, nil, after, limit)
	}
	page, err := a.store.ListPlaylistTracks(id, after, limit)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}
