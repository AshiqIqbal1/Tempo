package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

var (
	errPlaylistNotFound = notFound("Playlist not found.")
	errPlaylistExists   = &apiError{status: http.StatusConflict, code: "conflict", message: "A playlist with this name already exists."}
)

func (a *Router) listPlaylists(w http.ResponseWriter, r *http.Request) error {
	playlists, err := a.store.GetPlaylists()
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(playlists))
}

func (a *Router) createPlaylist(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Name string `json:"name"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if strings.TrimSpace(body.Name) == "" {
		return badRequest("The playlist name must not be empty.")
	}
	id, err := a.store.CreatePlaylist(body.Name)
	if errors.Is(err, db.ErrPlaylistExists) {
		return errPlaylistExists
	}
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, map[string]int64{"id": id})
}

func (a *Router) playlistTracks(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "Playlist")
	if err != nil {
		return err
	}
	q := r.URL.Query()
	limit, err := limitParam(q, 20)
	if err != nil {
		return err
	}
	offset, err := offsetParam(q)
	if err != nil {
		return err
	}
	tracks, err := a.store.GetPlaylistTracks(id, limit, offset)
	if err != nil {
		return internalError(err)
	}
	if len(tracks) == 0 {
		// Only an empty page needs the extra lookup to tell "empty" from "missing".
		if err := a.requirePlaylist(id); err != nil {
			return err
		}
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) addToPlaylist(w http.ResponseWriter, r *http.Request) error {
	playlistID, err := pathID(r, "id", "Playlist")
	if err != nil {
		return err
	}
	var body struct {
		TrackID *int64 `json:"track_id"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if body.TrackID == nil || *body.TrackID <= 0 {
		return badRequest("The track_id field is required and must be a positive whole number.")
	}
	if err := a.requirePlaylist(playlistID); err != nil {
		return err
	}
	exists, err := a.store.TrackExists(*body.TrackID)
	if err != nil {
		return internalError(err)
	}
	if !exists {
		return notFound("Track not found.")
	}
	err = a.store.AddTrackToPlaylist(playlistID, *body.TrackID)
	if errors.Is(err, sql.ErrNoRows) {
		// The playlist or track was deleted after the checks above.
		return notFound("The playlist or the track no longer exists.")
	}
	if err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (a *Router) removeFromPlaylist(w http.ResponseWriter, r *http.Request) error {
	playlistID, err := pathID(r, "id", "Playlist")
	if err != nil {
		return err
	}
	trackID, err := pathID(r, "trackId", "Track")
	if err != nil {
		return err
	}
	if err := a.requirePlaylist(playlistID); err != nil {
		return err
	}
	if err := a.store.RemoveTrackFromPlaylist(playlistID, trackID); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (a *Router) deletePlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "Playlist")
	if err != nil {
		return err
	}
	if err := a.requirePlaylist(id); err != nil {
		return err
	}
	if err := a.store.DeletePlaylist(id); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

// requirePlaylist returns a 404 error when the playlist does not exist.
func (a *Router) requirePlaylist(id int64) error {
	exists, err := a.store.PlaylistExists(id)
	if err != nil {
		return internalError(err)
	}
	if !exists {
		return errPlaylistNotFound
	}
	return nil
}
