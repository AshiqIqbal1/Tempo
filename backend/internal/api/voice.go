package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/voice"
)

const (
	// maxVoiceBodyBytes caps a resolve request. A spoken sentence is short.
	maxVoiceBodyBytes = 4 << 10
	// maxVoiceTextRunes is the longest sentence the resolver reads.
	maxVoiceTextRunes = 300
)

var errVoiceUnavailable = &apiError{
	status: http.StatusServiceUnavailable, code: "voice_unavailable",
	message: "Voice commands are not available on this server.",
}

// voiceResolve reads what the signed-in user said, as the phone's recognizer
// wrote it, and answers with what to do and how sure it is. It changes nothing:
// the app carries the action out. A sentence that is not a command, or that
// names nothing in the library, is a 200 with "match":false, so the app can hand
// it to the assistant. The user is the session's user, and nothing in the body
// can name another.
//
// "voice":true says the sentence was said in voice mode, where a title with no
// play word is a request to play it. The typed chat leaves it out, and its
// sentences are read as they always were.
func (a *Router) voiceResolve(w http.ResponseWriter, r *http.Request) error {
	if a.voice == nil {
		return errVoiceUnavailable
	}
	var body struct {
		Text  string `json:"text"`
		Voice bool   `json:"voice"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxVoiceBodyBytes))
	dec.DisallowUnknownFields()
	err := dec.Decode(&body)
	if err == nil && dec.Decode(&struct{}{}) != io.EOF {
		err = errors.New("more than one JSON value")
	}
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return &apiError{status: http.StatusRequestEntityTooLarge, code: "payload_too_large", message: "That request is too large."}
		}
		return badRequest(`The request body must be a JSON object with a "text", and "voice" if it was said in voice mode, and nothing else.`)
	}
	text := strings.TrimSpace(body.Text)
	switch {
	case text == "":
		return badRequest("Say something first: text must not be empty.")
	case utf8.RuneCountInString(text) > maxVoiceTextRunes:
		return badRequest("That is too long for a voice command. Keep it under 300 characters.")
	case !utf8.ValidString(text) || strings.ContainsRune(text, 0):
		return badRequest("text must be valid UTF-8 without NUL characters.")
	}

	res, trace, err := a.voice.ResolveWith(r.Context(), principalFrom(r).user.ID, text, voice.Options{Spoken: body.Voice})
	if err != nil {
		if r.Context().Err() != nil {
			return nil
		}
		return internalError(err)
	}
	// The log says what was decided and how long each part took, and holds no
	// word of the sentence or of the library.
	a.logger.Info("voice resolve", append([]any{"request_id", infoFrom(r).id}, trace.Attrs()...)...)
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusOK, res)
}
