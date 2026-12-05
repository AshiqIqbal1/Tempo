package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var (
	errPlaylistNotFound       = notFound("Playlist not found.")
	errPlaylistExists         = &apiError{status: http.StatusConflict, code: "conflict", message: "A playlist with this name already exists."}
	errSystemPlaylistReadOnly = &apiError{
		status:  http.StatusForbidden,
		code:    "system_playlist_read_only",
		message: "The auto playlists are shared. Only an administrator can change them.",
	}
	errSmartPlaylistReadOnly = &apiError{
		status:  http.StatusForbidden,
		code:    "smart_playlist_read_only",
		message: "A smart playlist fills itself from its rules, so its tracks cannot be added or removed by hand. Change its rules to change its tracks.",
	}
	errBuiltInSmartPlaylist = &apiError{
		status:  http.StatusForbidden,
		code:    "smart_playlist_built_in",
		message: "The built-in smart playlists belong to everyone. They cannot be renamed, edited or deleted.",
	}
)

func (a *Router) listPlaylists(w http.ResponseWriter, r *http.Request) error {
	playlists, err := a.store.GetPlaylists(principalFrom(r).user.ID)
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
	id, err := a.store.CreatePlaylist(principalFrom(r).user.ID, body.Name)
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
	info, err := a.visiblePlaylist(r, id)
	if err != nil {
		return err
	}
	if info.rules != nil {
		return errPlaylistNotFound // the unprefixed routes do not know smart playlists
	}
	tracks, err := a.store.GetPlaylistTracks(id, limit, offset)
	if err != nil {
		return internalError(err)
	}
	return a.writeTracks(w, r, tracks)
}

func (a *Router) addToPlaylist(w http.ResponseWriter, r *http.Request) error {
	playlistID, err := playlistPathID(r)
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
	if err := a.requireEditablePlaylist(r, playlistID); err != nil {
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
	playlistID, err := playlistPathID(r)
	if err != nil {
		return err
	}
	trackID, err := pathID(r, "trackId", "Track")
	if err != nil {
		return err
	}
	if err := a.requireEditablePlaylist(r, playlistID); err != nil {
		return err
	}
	if err := a.store.RemoveTrackFromPlaylist(playlistID, trackID); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (a *Router) deletePlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := playlistPathID(r)
	if err != nil {
		return err
	}
	if err := a.requireDeletablePlaylist(r, id); err != nil {
		return err
	}
	if err := a.store.DeletePlaylist(id); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

// playlistPathID reads a playlist id from the path. A negative id names a
// built-in smart playlist (see builtinByID); zero is no playlist.
func playlistPathID(r *http.Request) (int64, error) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id == 0 {
		return 0, badRequest("Playlist id must be a positive whole number.")
	}
	return id, nil
}

// playlistInfo is what a user may know about a playlist they can see.
type playlistInfo struct {
	system bool // one of the shared system playlists
	// rules is set for a smart playlist of the user's, and nil for an ordinary one.
	rules *models.SmartRules
}

// visiblePlaylist returns what the user may know about a playlist. It is a 404
// when the playlist does not exist and when it belongs to another user, with
// the same answer for both: nobody learns which ids are in use. Admins are
// users here too, so they do not see other people's playlists either.
func (a *Router) visiblePlaylist(r *http.Request, id int64) (playlistInfo, error) {
	system, err := a.store.PlaylistAccess(id, principalFrom(r).user.ID)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return playlistInfo{}, errPlaylistNotFound
	case err != nil:
		return playlistInfo{}, internalError(err)
	}
	rules, err := a.store.PlaylistRules(id)
	if err != nil {
		return playlistInfo{}, internalError(err)
	}
	return playlistInfo{system: system, rules: rules}, nil
}

// requireBuiltIn returns errPlaylistNotFound for a negative id that is not a
// built-in smart playlist the server has, and nil for one that is.
func (a *Router) requireBuiltIn(id int64) error {
	_, ok, err := a.builtinByID(id)
	switch {
	case err != nil:
		return internalError(err)
	case !ok:
		return errPlaylistNotFound
	}
	return nil
}

// requireEditablePlaylist is for changing the tracks of a playlist. It returns
// 404 for a playlist the user cannot see, 403 for a smart playlist (its tracks
// come from its rules, for everyone, administrators included), and 403 when a
// regular user asks to change a shared system playlist. Only an administrator
// may change those.
func (a *Router) requireEditablePlaylist(r *http.Request, id int64) error {
	if id < 0 {
		if err := a.requireBuiltIn(id); err != nil {
			return err
		}
		return errSmartPlaylistReadOnly
	}
	info, err := a.visiblePlaylist(r, id)
	if err != nil {
		return err
	}
	if info.rules != nil {
		return errSmartPlaylistReadOnly
	}
	if info.system && principalFrom(r).user.Role != models.RoleAdmin {
		return errSystemPlaylistReadOnly
	}
	return nil
}

// requireDeletablePlaylist is for deleting a playlist. It is requireEditable
// without the smart rule: a user deletes their own smart playlist as they
// delete any of theirs. The built-in ones are nobody's to delete.
func (a *Router) requireDeletablePlaylist(r *http.Request, id int64) error {
	if id < 0 {
		if err := a.requireBuiltIn(id); err != nil {
			return err
		}
		return errBuiltInSmartPlaylist
	}
	info, err := a.visiblePlaylist(r, id)
	if err != nil {
		return err
	}
	if info.system && principalFrom(r).user.Role != models.RoleAdmin {
		return errSystemPlaylistReadOnly
	}
	return nil
}
