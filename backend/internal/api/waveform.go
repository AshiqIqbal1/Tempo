package api

import (
	"database/sql"
	"errors"
	"io/fs"
	"net/http"

	"github.com/AshiqIqbal1/Tempo/backend/internal/waveform"
)

// waveformBody is the answer to GET /api/v1/tracks/{id}/waveform. Peaks is
// null unless Status is "ready".
type waveformBody struct {
	Status waveform.Status `json:"status"`
	Peaks  []int           `json:"peaks"`
}

// trackWaveform answers with the track's 120 peaks. It returns 200 when the
// analysis has finished (ready, failed or unavailable) and 202 while it is
// still running, so the app can keep a plain seek bar and ask again.
func (a *Router) trackWaveform(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "Track")
	if err != nil {
		return err
	}
	track, err := a.store.GetTrack(id)
	if errors.Is(err, sql.ErrNoRows) {
		return notFound("Track not found.")
	}
	if err != nil {
		return internalError(err)
	}

	f, realFile, err := a.openAudio(track.Path)
	switch {
	case errors.Is(err, errOutsideMusicDir):
		a.logger.Warn("refused to analyse a file outside MUSIC_DIR",
			"request_id", infoFrom(r).id, "track_id", id, "path", track.Path)
		return notFound("The audio file for this track is not available.")
	case errors.Is(err, fs.ErrNotExist):
		return notFound("The audio file for this track is not available.")
	case err != nil:
		return internalError(err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return internalError(err)
	}
	if !info.Mode().IsRegular() {
		return notFound("The audio file for this track is not available.")
	}

	res := a.waveforms.Get(r.Context(), waveform.Source{
		TrackID: id,
		Path:    realFile,
		Size:    info.Size(),
		ModTime: info.ModTime().UnixNano(),
	})
	body := waveformBody{Status: res.Status}
	if res.Status == waveform.Ready {
		body.Peaks = make([]int, len(res.Peaks))
		for i, v := range res.Peaks {
			body.Peaks[i] = int(v)
		}
	}
	status := http.StatusOK
	if res.Status == waveform.Pending {
		status = http.StatusAccepted
	}
	return writeJSON(w, r, status, body)
}
