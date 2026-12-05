package api

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
)

// maxChatBodyBytes caps a chat request. A message is at most 2,000 characters.
const maxChatBodyBytes = 64 << 10

// chatBodyTimeout is how long a client has to send the request body.
const chatBodyTimeout = 15 * time.Second

// eventSink sends the assistant's events down the stream, each as JSON.
type eventSink struct{ s *eventStream }

func (k eventSink) Send(ev assistant.Event) error {
	data, err := json.Marshal(ev)
	if err != nil {
		return err
	}
	return k.s.Send(ev.EventName(), string(data))
}

// assistantStatus reports whether the assistant is on and how it is doing.
func (a *Router) assistantStatus(w http.ResponseWriter, r *http.Request) error {
	st := assistant.Status{Health: "off"}
	if a.assistant != nil {
		st = a.assistant.Status(principalFrom(r).user.ID)
	}
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusOK, st)
}

// assistantConsent returns the text the app shows before the first use.
func (a *Router) assistantConsent(w http.ResponseWriter, r *http.Request) error {
	if a.assistant == nil {
		return assistantAPIError(&assistant.Error{
			Status: http.StatusServiceUnavailable, Code: "assistant_unavailable", Message: "The assistant is turned off on this server."})
	}
	c, err := a.assistant.Consent()
	if err != nil {
		return assistantAPIError(err)
	}
	return writeJSON(w, r, http.StatusOK, c)
}

// assistantChat answers one message as a stream of server-sent events. Anything
// that goes wrong before the first event is the JSON error envelope, and
// anything after it is an error event. The user is the session's user and
// nothing in the body can name another.
func (a *Router) assistantChat(w http.ResponseWriter, r *http.Request) error {
	if a.assistant == nil || !a.assistant.Enabled() {
		return assistantAPIError(&assistant.Error{
			Status: http.StatusServiceUnavailable, Code: "assistant_unavailable", Message: "The assistant is turned off on this server."})
	}
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(chatBodyTimeout))
	var req assistant.ChatRequest
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxChatBodyBytes))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return &apiError{status: http.StatusRequestEntityTooLarge, code: "payload_too_large",
				message: "That request is too large."}
		}
		return badRequest("The request body must be a JSON object with a message, and only the fields the assistant accepts.")
	}
	req.RequestID = infoFrom(r).id

	// Begin checks the limits and loads the conversation. It runs before the
	// stream opens, so a refusal is still a JSON error with a status code.
	beginCtx, cancelBegin := context.WithCancel(r.Context())
	defer cancelBegin()
	defer context.AfterFunc(a.baseCtx, cancelBegin)()

	turn, err := a.assistant.Begin(beginCtx, principalFrom(r).user.ID, req)
	if err != nil {
		if r.Context().Err() != nil {
			return nil
		}
		return assistantAPIError(err)
	}
	defer turn.Close()

	// The body is read, so the deadline for reading it is done with. The
	// stream gives each event its own write deadline.
	_ = rc.SetReadDeadline(time.Time{})
	stream, err := newEventStream(w, r)
	if err != nil {
		return err
	}
	defer stream.Close()

	// The turn ends when the client leaves, a write fails or the server shuts
	// down, and the model call stops with it.
	ctx, cancel := context.WithCancel(stream.Context())
	defer cancel()
	defer context.AfterFunc(a.baseCtx, cancel)()

	// Run reports a failure to the client as an error event, so there is
	// nothing more to write. A client that left needs nothing either.
	_ = turn.Run(ctx, eventSink{stream})
	return nil
}

// assistantAPIError turns an assistant error into the JSON error envelope, with
// Retry-After when the client should wait.
func assistantAPIError(err error) error {
	var ae *assistant.Error
	if !errors.As(err, &ae) {
		return internalError(err)
	}
	if ae.Code == "internal" {
		return internalError(nil)
	}
	e := &apiError{status: ae.Status, code: ae.Code, message: ae.Message}
	if ae.RetryAfter > 0 {
		secs := max(1, int((ae.RetryAfter+time.Second-1)/time.Second))
		e.header = http.Header{"Retry-After": {strconv.Itoa(secs)}}
	}
	return e
}
