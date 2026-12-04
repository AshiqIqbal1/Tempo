package api

import (
	"net/http"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func (a *Router) listTracks(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	limit, err := limitParam(q, 20)
	if err != nil {
		return err
	}
	offset, err := offsetParam(q)
	if err != nil {
		return err
	}
	tracks, err := a.store.GetTracks(limit, offset)
	if err != nil {
		return internalError(err)
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) shuffleTracks(w http.ResponseWriter, r *http.Request) error {
	tracks, err := a.shuffleResults(r)
	if err != nil {
		return err
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) shuffleResults(r *http.Request) ([]models.Track, error) {
	limit, err := limitParam(r.URL.Query(), 100)
	if err != nil {
		return nil, err
	}
	tracks, err := a.store.GetRandomTracks(limit)
	if err != nil {
		return nil, internalError(err)
	}
	return tracks, nil
}

func (a *Router) searchTracks(w http.ResponseWriter, r *http.Request) error {
	tracks, err := a.searchResults(r)
	if err != nil {
		return err
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) searchResults(r *http.Request) ([]models.Track, error) {
	q := r.URL.Query()
	limit, err := limitParam(q, 30)
	if err != nil {
		return nil, err
	}
	text := q.Get("q")
	if text == "" {
		return nil, nil
	}
	// SQLite reads a NUL as the end of the LIKE pattern, and invalid UTF-8
	// can never match a stored title.
	if !utf8.ValidString(text) || strings.ContainsRune(text, 0) {
		return nil, badRequest("The search text must be valid UTF-8 without NUL characters.")
	}
	tracks, err := a.store.SearchTracks(text, limit)
	if err != nil {
		return nil, internalError(err)
	}
	return tracks, nil
}

func (a *Router) listArtists(w http.ResponseWriter, r *http.Request) error {
	artists, err := a.store.GetArtists()
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(artists))
}

func (a *Router) artistTracks(w http.ResponseWriter, r *http.Request) error {
	name := r.URL.Query().Get("name")
	if name == "" {
		return badRequest("The name parameter is required.")
	}
	tracks, err := a.store.GetTracksByArtist(name)
	if err != nil {
		return internalError(err)
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) listAlbums(w http.ResponseWriter, r *http.Request) error {
	albums, err := a.store.GetAlbums()
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(albums))
}

func (a *Router) albumTracks(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	album := q.Get("album")
	if album == "" {
		return badRequest("The album parameter is required.")
	}
	tracks, err := a.store.GetTracksByAlbum(album, q.Get("artist"))
	if err != nil {
		return internalError(err)
	}
	return a.writeTracks(w, r, tracks)
}

// writeTracks sends a track list with library-relative paths.
func (a *Router) writeTracks(w http.ResponseWriter, r *http.Request, tracks []models.Track) error {
	for i := range tracks {
		tracks[i].Path = a.publicPath(tracks[i].Path)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(tracks))
}

// publicPath returns p relative to the music folder, using forward slashes,
// so clients never see absolute server paths. A path outside the music folder
// is reduced to its file name.
func (a *Router) publicPath(p string) string {
	if rel, err := filepath.Rel(a.musicDir, p); err == nil && filepath.IsLocal(rel) {
		return filepath.ToSlash(rel)
	}
	return filepath.Base(p)
}
