package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

const (
	// maxPlayedMs is the longest listening time one play may report, a week.
	// It only guards against garbage; an audiobook in one file can run for
	// many hours.
	maxPlayedMs = 7 * 24 * 60 * 60 * 1000
	// maxPlaySourceBytes bounds the free-text source of a play.
	maxPlaySourceBytes = 32
	// playClockSkew is how far ahead of the server a phone's clock may be
	// before a play it says started then is refused.
	playClockSkew = 5 * time.Minute
)

// recordPlay stores one play of one track for the signed-in user.
//
// The body is {"track_id": 7, "started_at": "2026-12-04T09:00:00Z",
// "played_ms": 31000, "source": "album"}. Only track_id is required. started_at
// is an RFC 3339 time and defaults to now, played_ms is how long the user
// listened and defaults to 0, and source says where the play came from (an
// album, a playlist, a search) and defaults to empty. The reply is 201 with the
// id of the stored play. A track that does not exist is a 404.
func (a *Router) recordPlay(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		TrackID   *int64  `json:"track_id"`
		StartedAt *string `json:"started_at"`
		PlayedMs  *int64  `json:"played_ms"`
		Source    string  `json:"source"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if body.TrackID == nil || *body.TrackID <= 0 {
		return badRequest("The track_id field is required and must be a positive whole number.")
	}

	now := a.now()
	startedAt := now
	if body.StartedAt != nil {
		t, err := time.Parse(time.RFC3339, *body.StartedAt)
		if err != nil {
			return badRequest("The started_at field must be a time such as 2026-12-04T09:00:00Z.")
		}
		if t.After(now.Add(playClockSkew)) {
			return badRequest("The started_at field must not be in the future.")
		}
		startedAt = t
	}
	var playedMs int64
	if body.PlayedMs != nil {
		playedMs = *body.PlayedMs
		if playedMs < 0 || playedMs > maxPlayedMs {
			return badRequest("The played_ms field must be a whole number of milliseconds from 0 to 604800000.")
		}
	}
	source := strings.TrimSpace(body.Source)
	if len(source) > maxPlaySourceBytes {
		return badRequest("The source field must be at most 32 bytes.")
	}

	id, err := a.store.RecordPlay(db.NewPlay{
		UserID:    principalFrom(r).user.ID,
		TrackID:   *body.TrackID,
		StartedAt: startedAt,
		PlayedMs:  playedMs,
		Source:    source,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return notFound("Track not found.")
	}
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusCreated, map[string]int64{"id": id})
}
