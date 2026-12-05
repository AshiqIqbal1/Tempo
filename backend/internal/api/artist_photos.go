package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artistphoto"
	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
)

var (
	errPhotosUnavailable = &apiError{
		status: http.StatusServiceUnavailable, code: "unavailable",
		message: "Artist photos are not available on this server.",
	}
	errPhotosOff = &apiError{
		status: http.StatusConflict, code: "artist_photos_off",
		message: "Turn artist photos on before refreshing them.",
	}
)

// artistPhotosBody is the reply of the artist photo routes. Enabled is the
// admin's setting, which is off on a new server; while it is off the server
// sends no artist name to the photo service. State is "running" while artists
// are being looked up and "idle" otherwise. Artists is how many artists the
// app lists, and Found, Missing and Pending say how many of them have a photo,
// were looked up without finding one, and are still to look up. LastRunAt is
// when the last run ended and LastError why it stopped early; both are null
// when there is nothing to report. Status is the short outcome of a refresh:
// "refresh started" or "already running".
type artistPhotosBody struct {
	Status    string     `json:"status,omitempty"`
	Enabled   bool       `json:"enabled"`
	State     string     `json:"state"`
	Artists   int        `json:"artists"`
	Found     int        `json:"found"`
	Missing   int        `json:"missing"`
	Pending   int        `json:"pending"`
	LastRunAt *time.Time `json:"last_run_at"`
	LastError *string    `json:"last_error"`
}

func (a *Router) artistPhotosBody() (artistPhotosBody, error) {
	st, err := a.artistPhotos.Status()
	if err != nil {
		return artistPhotosBody{}, internalError(err)
	}
	b := artistPhotosBody{
		Enabled: st.Enabled, State: "idle",
		Artists: st.Artists, Found: st.Found, Missing: st.Missing, Pending: st.Pending,
		LastRunAt: st.LastRunAt,
	}
	if st.Running {
		b.State = "running"
	}
	if st.LastError != "" {
		b.LastError = &st.LastError
	}
	return b, nil
}

// artistPhotosStatus reports the setting and what the service has.
func (a *Router) artistPhotosStatus(w http.ResponseWriter, r *http.Request) error {
	if a.artistPhotos == nil {
		return errPhotosUnavailable
	}
	b, err := a.artistPhotosBody()
	if err != nil {
		return err
	}
	return writeJSON(w, r, http.StatusOK, b)
}

// setArtistPhotos turns the lookup of artist photos on or off. Turning it on
// starts the first run in the background and answers at once.
func (a *Router) setArtistPhotos(w http.ResponseWriter, r *http.Request) error {
	if a.artistPhotos == nil {
		return errPhotosUnavailable
	}
	var body struct {
		Enabled *bool `json:"enabled"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<10)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	err := dec.Decode(&body)
	if err == nil && dec.Decode(&struct{}{}) != io.EOF {
		err = errors.New("more than one JSON value")
	}
	if err != nil || body.Enabled == nil {
		return badRequest(`The request body must be a JSON object with "enabled" set to true or false and nothing else.`)
	}
	if err := a.artistPhotos.SetEnabled(*body.Enabled); err != nil {
		return internalError(err)
	}
	b, err := a.artistPhotosBody()
	if err != nil {
		return err
	}
	return writeJSON(w, r, http.StatusOK, b)
}

// refreshArtistPhotos starts a run for the artists that have no photo or an old
// result, unless one is running. It needs the setting on.
func (a *Router) refreshArtistPhotos(w http.ResponseWriter, r *http.Request) error {
	if a.artistPhotos == nil {
		return errPhotosUnavailable
	}
	started, err := a.artistPhotos.Refresh()
	if errors.Is(err, artistphoto.ErrDisabled) {
		return errPhotosOff
	}
	if err != nil {
		return internalError(err)
	}
	b, err := a.artistPhotosBody()
	if err != nil {
		return err
	}
	b.Status = "already running"
	if started {
		b.Status = "refresh started"
		b.State = "running"
	}
	return writeJSON(w, r, http.StatusOK, b)
}

// artistPhoto serves GET /api/v1/artist-photos/{hash}. A photo is named by the
// SHA-256 of its bytes, so the response never changes: it carries an ETag and
// an immutable year-long Cache-Control, and a client that sends the ETag back
// gets 304. It is private because the library is for signed-in users.
func (a *Router) artistPhoto(w http.ResponseWriter, r *http.Request) error {
	hash := r.PathValue("hash")
	if !artwork.ValidHash(hash) {
		return badRequest("The photo hash must be 64 lower-case hexadecimal characters.")
	}
	if a.artistPhotos == nil {
		return notFound("Artist photo not found.")
	}
	data, err := a.artistPhotos.Photo(hash)
	if errors.Is(err, artistphoto.ErrNoPhoto) {
		return notFound("Artist photo not found.")
	}
	if err != nil {
		return internalError(err)
	}
	h := w.Header()
	h.Set("Content-Type", imageContentType(data))
	h.Set("Cache-Control", immutableCacheControl)
	h.Set("ETag", `"`+hash+`"`)
	http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	return nil
}
