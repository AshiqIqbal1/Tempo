package assistant

import (
	"net/http"
	"strconv"
	"strings"
	"unicode/utf8"
)

// ChatRequest is one message of the user. The user is never part of it: it is
// the session's user, which the caller passes alongside.
type ChatRequest struct {
	// ConversationID continues a conversation, or is 0 to start one.
	ConversationID int64  `json:"conversation_id,omitempty"`
	Message        string `json:"message"`
	// Voice says the reply will be spoken, so it should be short.
	Voice bool `json:"voice,omitempty"`
	// NowPlaying is the player's state as the app reports it.
	NowPlaying *NowPlaying `json:"now_playing,omitempty"`
	// FailedActions are actions of earlier turns that the app could not carry
	// out, so the assistant does not claim they worked.
	FailedActions []FailedAction `json:"failed_actions,omitempty"`
	// RequestID ties the turn's log record to the HTTP request.
	RequestID string `json:"-"`
}

// NowPlaying is what the app says its player is doing. The server trusts none of
// the text in it: track ids are looked up in the library and the rest is
// checked against fixed values.
type NowPlaying struct {
	// State is playing, paused or stopped.
	State           string  `json:"state"`
	TrackID         int64   `json:"track_id,omitempty"`
	PositionSeconds float64 `json:"position_seconds,omitempty"`
	QueueIDs        []int64 `json:"queue_ids,omitempty"`
	QueueLength     int     `json:"queue_length,omitempty"`
	// Repeat is off, all or one.
	Repeat  string `json:"repeat,omitempty"`
	Shuffle bool   `json:"shuffle,omitempty"`
	// Volume is 0 to 100.
	Volume int `json:"volume,omitempty"`
}

// FailedAction is an action the app was asked for and could not do.
type FailedAction struct {
	ActionID string `json:"action_id"`
	Type     string `json:"type"`
	Reason   string `json:"reason,omitempty"`
}

const (
	maxQueueIDs      = 100
	maxFailedActions = 5
)

func badRequest(msg string) *Error {
	return &Error{Status: http.StatusBadRequest, Code: "bad_request", Message: msg}
}

// validate checks a request and returns it with its text cleaned.
func (r ChatRequest) validate(maxChars int) (ChatRequest, error) {
	r.Message = strings.TrimSpace(cleanUserText(r.Message))
	switch n := utf8.RuneCountInString(r.Message); {
	case n == 0:
		return r, badRequest("Say something to the assistant first.")
	case n > maxChars:
		return r, badRequest("That message is too long. Keep it under " + strconv.Itoa(maxChars) + " characters.")
	}
	if r.ConversationID < 0 {
		return r, badRequest("conversation_id is not valid.")
	}
	if np := r.NowPlaying; np != nil {
		switch np.State {
		case "playing", "paused", "stopped":
		default:
			return r, badRequest("now_playing.state must be playing, paused or stopped.")
		}
		switch np.Repeat {
		case "", "off", "all", "one":
		default:
			return r, badRequest("now_playing.repeat must be off, all or one.")
		}
		if np.Volume < 0 || np.Volume > 100 {
			return r, badRequest("now_playing.volume must be between 0 and 100.")
		}
		if len(np.QueueIDs) > maxQueueIDs {
			return r, badRequest("now_playing.queue_ids holds more than " + strconv.Itoa(maxQueueIDs) + " ids.")
		}
		if np.QueueLength < 0 || np.PositionSeconds < 0 {
			return r, badRequest("now_playing has a negative number.")
		}
	}
	if len(r.FailedActions) > maxFailedActions {
		r.FailedActions = r.FailedActions[:maxFailedActions]
	}
	return r, nil
}
