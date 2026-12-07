package api

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

// eventWriteTimeout is how long one event may take to reach the client. A
// stream lives much longer than the server's WriteTimeout, so each event gets
// a fresh deadline instead; a client that stops reading is cut off after this
// long rather than holding the handler for good.
const eventWriteTimeout = 30 * time.Second

// eventStream writes a Server-Sent Events response. It is the groundwork for
// handlers that stream their reply, such as the assistant.
//
// Create one with newEventStream, defer Close, and do the work with the
// stream's Context so it stops when the client goes away. A stream is for one
// goroutine: Send must not be called concurrently.
type eventStream struct {
	w            http.ResponseWriter
	rc           *http.ResponseController
	ctx          context.Context
	cancel       context.CancelFunc
	writeTimeout time.Duration
}

// newEventStream starts an event stream on w: it sends the headers at once, so
// the client sees the stream open before the first event exists, and returns a
// stream that flushes every event as it is sent.
//
// It must be called before anything is written to w. It fails with an error
// for the handler to return, with nothing written, if w cannot flush, which
// means a wrapper in between hides Flush and Unwrap.
func newEventStream(w http.ResponseWriter, r *http.Request) (*eventStream, error) {
	if !canFlush(w) {
		return nil, internalError(errors.New("event stream: the response writer cannot flush"))
	}
	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-cache")
	h.Set("X-Accel-Buffering", "no") // stop nginx from buffering the stream

	ctx, cancel := context.WithCancel(r.Context())
	s := &eventStream{
		w:            w,
		rc:           http.NewResponseController(w),
		ctx:          ctx,
		cancel:       cancel,
		writeTimeout: eventWriteTimeout,
	}
	s.extendDeadline()
	// WriteHeader goes through w, so the logging wrapper knows the reply has
	// started and does not try to add a JSON error to it.
	w.WriteHeader(http.StatusOK)
	if err := s.rc.Flush(); err != nil {
		cancel()
		return nil, err
	}
	return s, nil
}

// canFlush reports whether http.ResponseController can flush w, without
// flushing it. It follows the same rules: a FlushError or Flush method, or a
// writer reachable through Unwrap that has one.
func canFlush(w http.ResponseWriter) bool {
	for {
		switch t := w.(type) {
		case interface{ FlushError() error }:
			return true
		case http.Flusher:
			return true
		case interface{ Unwrap() http.ResponseWriter }:
			w = t.Unwrap()
		default:
			return false
		}
	}
}

// Context is canceled when the client disconnects, when a write to it fails
// and when the stream is closed. Work done for the stream should run on it.
func (s *eventStream) Context() context.Context { return s.ctx }

// Close cancels the stream's context. It is safe to call more than once.
func (s *eventStream) Close() { s.cancel() }

// extendDeadline gives the next write a fresh deadline of its own, in place of
// the server-wide WriteTimeout, which counts from the start of the request.
func (s *eventStream) extendDeadline() {
	_ = s.rc.SetWriteDeadline(time.Now().Add(s.writeTimeout))
}

var lineBreaks = strings.NewReplacer("\r\n", "\n", "\r", "\n")

// Send writes one event and flushes it, so the client has it when Send returns.
// An empty event name sends an event without an "event:" field. data may hold
// line breaks; each line is sent as its own data field, so text from a model or
// a track tag cannot end the event or add fields of its own.
//
// Send fails without writing once the stream's context is canceled, and a
// failed write cancels it, so a handler can stop at the first error.
func (s *eventStream) Send(event, data string) error {
	if strings.ContainsAny(event, "\r\n") {
		return errors.New("event stream: an event name cannot contain a line break")
	}
	if err := s.ctx.Err(); err != nil {
		return err
	}
	var b strings.Builder
	if event != "" {
		b.WriteString("event: ")
		b.WriteString(event)
		b.WriteByte('\n')
	}
	for line := range strings.SplitSeq(lineBreaks.Replace(data), "\n") {
		b.WriteString("data: ")
		b.WriteString(line)
		b.WriteByte('\n')
	}
	b.WriteByte('\n')

	s.extendDeadline()
	if _, err := io.WriteString(s.w, b.String()); err != nil {
		s.cancel()
		return fmt.Errorf("event stream: write: %w", err)
	}
	if err := s.rc.Flush(); err != nil {
		s.cancel()
		return fmt.Errorf("event stream: flush: %w", err)
	}
	return nil
}
