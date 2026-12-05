package api

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// sseEvent is one parsed event of a text/event-stream body.
type sseEvent struct {
	name string
	data string
}

// readSSEEvent reads lines up to the blank line that ends one event. Comment
// lines are skipped. Several data lines are joined with a newline, as an
// EventSource client does.
func readSSEEvent(br *bufio.Reader) (sseEvent, error) {
	var ev sseEvent
	var data []string
	seen := false
	for {
		line, err := br.ReadString('\n')
		if err != nil {
			return sseEvent{}, err
		}
		line = strings.TrimSuffix(line, "\n")
		switch {
		case line == "":
			if seen {
				ev.data = strings.Join(data, "\n")
				return ev, nil
			}
		case strings.HasPrefix(line, ":"):
		case strings.HasPrefix(line, "event: "):
			ev.name = strings.TrimPrefix(line, "event: ")
			seen = true
		case strings.HasPrefix(line, "data: "):
			data = append(data, strings.TrimPrefix(line, "data: "))
			seen = true
		default:
			return sseEvent{}, fmt.Errorf("unexpected line in event stream: %q", line)
		}
	}
}

// readSSEWithin reads one event and fails the test if it takes longer than d.
func readSSEWithin(t *testing.T, br *bufio.Reader, d time.Duration, what string) sseEvent {
	t.Helper()
	type result struct {
		ev  sseEvent
		err error
	}
	got := make(chan result, 1)
	go func() {
		ev, err := readSSEEvent(br)
		got <- result{ev, err}
	}()
	select {
	case r := <-got:
		if r.err != nil {
			t.Fatalf("%s: %v", what, r.err)
		}
		return r.ev
	case <-time.After(d):
		t.Fatalf("%s: no event within %v", what, d)
		return sseEvent{}
	}
}

// sseServer serves e's router, with its auth, on a real listener, so a client
// reads the stream as it is flushed. The timeouts are the production ones
// unless a test shortens them through tune.
func sseServer(t *testing.T, e *testEnv, tune func(*http.Server)) string {
	t.Helper()
	srv := NewServer("", e.authed(), discardLogger())
	if tune != nil {
		tune(srv)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	addr, _ := startServer(t, ctx, srv, time.Second)
	return "http://" + addr
}

func shortTimeouts(d time.Duration) func(*http.Server) {
	return func(srv *http.Server) {
		srv.WriteTimeout = d
		srv.ReadTimeout = d
	}
}

// Criterion: the response is a Server-Sent Events stream, and the logging
// wrapper around it does not change the framing.
func TestEventStreamHeadersAndFraming(t *testing.T) {
	e := newEnv(t)
	e.handler.handle("GET /sse/frames", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		for _, ev := range []struct{ name, data string }{{"greeting", "hello"}, {"", "no name"}, {"empty", ""}} {
			if err := s.Send(ev.name, ev.data); err != nil {
				return err
			}
		}
		return nil
	})
	base := sseServer(t, e, nil)

	resp, err := http.Get(base + "/sse/frames")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	for k, want := range map[string]string{
		"Content-Type":           "text/event-stream",
		"Cache-Control":          "no-cache",
		"X-Accel-Buffering":      "no",
		"X-Content-Type-Options": "nosniff",
	} {
		if got := resp.Header.Get(k); got != want {
			t.Errorf("%s = %q, want %q", k, got, want)
		}
	}
	if resp.Header.Get("X-Request-Id") == "" {
		t.Errorf("the logging wrapper's X-Request-Id header is missing")
	}
	if resp.ContentLength != -1 || resp.Header.Get("Content-Length") != "" {
		t.Errorf("a stream must not carry a Content-Length: %d %q", resp.ContentLength, resp.Header.Get("Content-Length"))
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	const want = "event: greeting\ndata: hello\n\n" + "data: no name\n\n" + "event: empty\ndata: \n\n"
	if string(body) != want {
		t.Fatalf("body = %q, want %q", body, want)
	}
}

// Edge case: event text is data, never framing. A newline in a payload (a model
// reply has many) must not end the event or start a field of its own.
func TestEventStreamDataCannotInjectFields(t *testing.T) {
	e := newEnv(t)
	payload := "line one\n\nevent: evil\r\ndata: smuggled\rlast"
	e.handler.handle("GET /sse/inject", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		return s.Send("message", payload)
	})
	base := sseServer(t, e, nil)

	resp, err := http.Get(base + "/sse/inject")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	br := bufio.NewReader(resp.Body)
	ev := readSSEWithin(t, br, 2*time.Second, "the injected payload")
	if want := "line one\n\nevent: evil\ndata: smuggled\nlast"; ev.name != "message" || ev.data != want {
		t.Fatalf("event = %+v, want name message and data %q", ev, want)
	}
	if rest, err := io.ReadAll(br); err != nil || len(rest) != 0 {
		t.Fatalf("the payload produced extra output %q (err %v)", rest, err)
	}
}

// Edge case: an event name with a line break would let the caller write a
// second field, so it is refused and nothing is written for it.
func TestEventStreamRejectsEventNamesWithLineBreaks(t *testing.T) {
	r := httptest.NewRequest(http.MethodGet, "/sse", nil)
	rec := httptest.NewRecorder()
	s, err := newEventStream(rec, r)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	before := rec.Body.Len()
	for _, name := range []string{"a\nb", "a\rb", "a\r\nb"} {
		if err := s.Send(name, "x"); err == nil {
			t.Errorf("Send(%q) succeeded, want an error", name)
		}
	}
	if rec.Body.Len() != before {
		t.Errorf("a refused event wrote %q", rec.Body.String()[before:])
	}
	if err := s.Send("ok", "x"); err != nil {
		t.Errorf("the stream is unusable after a refused event: %v", err)
	}
}

// Criterion: flush delivers each event immediately. The headers reach the
// client before the first event exists, and each event reaches it before the
// handler produces the next one.
func TestEventStreamFlushesEachEvent(t *testing.T) {
	e := newEnv(t)
	headersSeen := make(chan struct{})
	release := make(chan struct{})
	e.handler.handle("GET /sse/flush", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		<-headersSeen // the client must have the headers before any event is sent
		if err := s.Send("n", "1"); err != nil {
			return err
		}
		<-release // the client must have event 1 before event 2 exists
		if err := s.Send("n", "2"); err != nil {
			return err
		}
		<-release
		return s.Send("n", "3")
	})
	base := sseServer(t, e, nil)

	type result struct {
		resp *http.Response
		err  error
	}
	got := make(chan result, 1)
	go func() {
		resp, err := http.Get(base + "/sse/flush")
		got <- result{resp, err}
	}()
	var resp *http.Response
	select {
	case r := <-got:
		if r.err != nil {
			t.Fatal(r.err)
		}
		resp = r.resp
	case <-time.After(3 * time.Second):
		t.Fatal("the response headers were not flushed before the first event")
	}
	defer resp.Body.Close()
	close(headersSeen)

	br := bufio.NewReader(resp.Body)
	for _, want := range []string{"1", "2", "3"} {
		ev := readSSEWithin(t, br, 3*time.Second, "event "+want+" (it was not flushed)")
		if ev.name != "n" || ev.data != want {
			t.Fatalf("event = %+v, want data %q", ev, want)
		}
		if want != "3" {
			release <- struct{}{}
		}
	}
	if _, err := br.ReadByte(); err != io.EOF {
		t.Fatalf("after the last event the stream should end, got %v", err)
	}
}

// Criterion: a stream that runs longer than the normal write timeout keeps
// going while the client reads. The server runs with a 300 ms write and read
// timeout, the stream lasts about 1.5 s, and the control handler, which does
// not use the stream helper, is cut off by the same timeout.
func TestEventStreamOutlivesWriteTimeout(t *testing.T) {
	const (
		timeout = 300 * time.Millisecond
		events  = 30
		gap     = 50 * time.Millisecond
	)
	e := newEnv(t)
	e.handler.handle("GET /sse/long", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		for i := range events {
			if err := s.Send("tick", strconv.Itoa(i)); err != nil {
				return err
			}
			select {
			case <-time.After(gap):
			case <-s.Context().Done():
				return nil
			}
		}
		return nil
	})
	e.handler.handle("GET /sse/control", func(w http.ResponseWriter, r *http.Request) error {
		h := w.Header()
		h.Set("Content-Type", "text/event-stream")
		rc := http.NewResponseController(w)
		for i := range events {
			if _, err := fmt.Fprintf(w, "data: %d\n\n", i); err != nil {
				return nil
			}
			if err := rc.Flush(); err != nil {
				return nil
			}
			time.Sleep(gap)
		}
		return nil
	})
	base := sseServer(t, e, shortTimeouts(timeout))

	readAll := func(path string) (n int, took time.Duration, err error) {
		begin := time.Now()
		resp, err := http.Get(base + path)
		if err != nil {
			return 0, time.Since(begin), err
		}
		defer resp.Body.Close()
		br := bufio.NewReader(resp.Body)
		for {
			ev, err := readSSEEvent(br)
			if err == io.EOF {
				return n, time.Since(begin), nil
			}
			if err != nil {
				return n, time.Since(begin), err
			}
			if ev.data != strconv.Itoa(n) {
				return n, time.Since(begin), fmt.Errorf("event %d carries %q", n, ev.data)
			}
			n++
		}
	}

	n, took, err := readAll("/sse/long")
	if err != nil || n != events {
		t.Fatalf("stream delivered %d of %d events, err %v", n, events, err)
	}
	if took < 4*timeout {
		t.Fatalf("stream took %v, too short to prove it outlives the %v write timeout", took, timeout)
	}

	// Control: without the helper the same stream is cut when the timeout passes.
	n, _, err = readAll("/sse/control")
	if err == nil && n == events {
		t.Fatalf("control stream was not cut off by the write timeout; the timeout is not active in this test")
	}
}

// Criterion: the read timeout does not end a quiet stream either. A model can
// think for longer than ReadTimeout before its first token, and that must not
// look like a client disconnect.
func TestEventStreamOutlivesReadTimeout(t *testing.T) {
	const timeout = 300 * time.Millisecond
	e := newEnv(t)
	var canceled atomic.Bool
	e.handler.handle("GET /sse/quiet", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		select {
		case <-time.After(4 * timeout): // quiet, as a stream is while a model thinks
		case <-s.Context().Done():
			canceled.Store(true)
			return nil
		}
		return s.Send("done", "finished")
	})
	base := sseServer(t, e, func(srv *http.Server) { srv.ReadTimeout = timeout })

	resp, err := http.Get(base + "/sse/quiet")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	ev := readSSEWithin(t, bufio.NewReader(resp.Body), 5*time.Second, "the event after a quiet period")
	if canceled.Load() || ev.name != "done" {
		t.Fatalf("the stream was canceled by the read timeout (canceled=%v, event %+v)", canceled.Load(), ev)
	}
}

// Criterion: a client disconnect cancels the work promptly, for a GET and for
// a POST whose JSON body the handler has read, and the access log still gets
// its line through the logging wrapper.
func TestEventStreamClientDisconnectCancelsWork(t *testing.T) {
	for _, tc := range []struct {
		name, method, path, body string
	}{
		{"GET", http.MethodGet, "/sse/work", ""},
		{"POST with a JSON body", http.MethodPost, "/sse/chat", `{"prompt":"hello"}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			canceledAfter := make(chan time.Duration, 1)
			sendErr := make(chan error, 1)
			disconnected := make(chan time.Time, 1)
			handler := func(w http.ResponseWriter, r *http.Request) error {
				if tc.method == http.MethodPost {
					var in struct{ Prompt string }
					if err := decodeBody(w, r, &in); err != nil {
						return err
					}
				}
				s, err := newEventStream(w, r)
				if err != nil {
					return err
				}
				defer s.Close()
				if err := s.Send("ready", "go"); err != nil {
					return err
				}
				select { // the work: it only ends when it is canceled
				case <-s.Context().Done():
					canceledAfter <- time.Since(<-disconnected)
				case <-time.After(15 * time.Second):
					canceledAfter <- time.Hour
				}
				sendErr <- s.Send("late", "too late")
				return nil
			}
			e.handler.handle(tc.method+" "+tc.path, handler)
			base := sseServer(t, e, nil)

			req, err := http.NewRequest(tc.method, base+tc.path, strings.NewReader(tc.body))
			if err != nil {
				t.Fatal(err)
			}
			req.Header.Set("Content-Type", "application/json")
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			readSSEWithin(t, bufio.NewReader(resp.Body), 3*time.Second, "the first event")
			disconnected <- time.Now()
			resp.Body.Close() // drops the connection while the work is still running

			select {
			case after := <-canceledAfter:
				if after > 2*time.Second {
					t.Fatalf("the work was canceled %v after the disconnect, want it prompt", after)
				}
				t.Logf("work canceled %v after the client disconnected", after)
			case <-time.After(5 * time.Second):
				t.Fatal("the work was never canceled after the client disconnected")
			}
			if err := <-sendErr; err == nil {
				t.Errorf("Send after the disconnect succeeded, want an error")
			}
			logs := e.logs.waitForRequestLog(t, 1)
			if got := logs[0]["route"]; got != tc.path {
				t.Errorf("access log route = %v, want %s", got, tc.path)
			}
		})
	}
}

// Edge case: a client that stays connected but stops reading is cut off after
// the per-event write deadline, instead of holding the handler for good, and
// the stream's context is canceled so the work behind it stops.
func TestEventStreamStalledClientIsCutAtWriteDeadline(t *testing.T) {
	e := newEnv(t)
	type outcome struct {
		err    error
		sent   int
		ctxErr error
	}
	done := make(chan outcome, 1)
	e.handler.handle("GET /sse/stalled", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		s.writeTimeout = 200 * time.Millisecond
		chunk := strings.Repeat("x", 256<<10)
		var out outcome
		for out.sent < 2000 {
			if out.err = s.Send("blob", chunk); out.err != nil {
				break
			}
			out.sent++
		}
		out.ctxErr = s.Context().Err()
		done <- out
		return nil
	})
	base := sseServer(t, e, nil)

	resp, err := http.Get(base + "/sse/stalled")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close() // the client never reads the body

	select {
	case out := <-done:
		if out.err == nil {
			t.Fatalf("Send never failed after %d events to a client that does not read", out.sent)
		}
		if out.ctxErr == nil {
			t.Errorf("the stream's context was not canceled after the failed write (%v)", out.err)
		}
		t.Logf("Send failed after %d KiB: %v", out.sent*256, out.err)
	case <-time.After(10 * time.Second):
		t.Fatal("Send to a stalled client never returned; the write deadline is not applied per event")
	}
}

// Edge case: after Close, or once the work is canceled, Send fails at once and
// writes nothing.
func TestEventStreamSendFailsAfterClose(t *testing.T) {
	r := httptest.NewRequest(http.MethodGet, "/sse", nil)
	rec := httptest.NewRecorder()
	s, err := newEventStream(rec, r)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Send("a", "1"); err != nil {
		t.Fatal(err)
	}
	s.Close()
	s.Close() // closing twice is fine
	if s.Context().Err() == nil {
		t.Errorf("Close did not cancel the stream's context")
	}
	before := rec.Body.Len()
	err = s.Send("b", "2")
	if err == nil || !errors.Is(err, context.Canceled) {
		t.Errorf("Send after Close = %v, want context.Canceled", err)
	}
	if rec.Body.Len() != before {
		t.Errorf("Send after Close wrote %q", rec.Body.String()[before:])
	}
}

// Edge case: if the writer cannot flush, nothing is streamed. The handler gets
// an error to return, which becomes the usual JSON 500, with no event-stream
// headers left on it.
func TestEventStreamNeedsAWriterThatCanFlush(t *testing.T) {
	r := httptest.NewRequest(http.MethodGet, "/sse", nil)
	rec := httptest.NewRecorder()
	// Embedding the interface hides Flush and Unwrap, as a middleware that
	// forgets them would.
	bare := struct{ http.ResponseWriter }{rec}
	s, err := newEventStream(bare, r)
	if err == nil {
		s.Close()
		t.Fatal("newEventStream succeeded on a writer that cannot flush")
	}
	writeError(rec, r, err)
	assertError(t, rec, http.StatusInternalServerError, "internal_error")
	if ct := rec.Header().Get("Content-Type"); strings.Contains(ct, "event-stream") {
		t.Errorf("Content-Type = %q", ct)
	}
	if rec.Header().Get("Cache-Control") != "" || rec.Header().Get("X-Accel-Buffering") != "" {
		t.Errorf("stream headers leaked into the error reply: %v", rec.Header())
	}
}

// Criterion: the access log line for a stream is written through the logging
// wrapper when the stream ends, with the bytes that were flushed.
func TestEventStreamAccessLogCountsFlushedBytes(t *testing.T) {
	e := newEnv(t)
	e.handler.handle("GET /sse/logged", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		for i := range 3 {
			if err := s.Send("n", strconv.Itoa(i)); err != nil {
				return err
			}
		}
		return nil
	})
	base := sseServer(t, e, nil)

	resp, err := http.Get(base + "/sse/logged")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	logs := e.logs.waitForRequestLog(t, 1)
	l := logs[0]
	if l["route"] != "/sse/logged" || l["status"] != float64(200) || l["bytes"] != float64(len(body)) {
		t.Errorf("access log = %v, want route /sse/logged, status 200 and %d bytes", l, len(body))
	}
	if l["request_id"] != resp.Header.Get("X-Request-Id") {
		t.Errorf("request_id %v does not match the response header %q", l["request_id"], resp.Header.Get("X-Request-Id"))
	}
}

// Edge case: a handler that panics after the stream started, before or after
// its first event. The logging wrapper must know the reply has begun, so it
// logs the panic and ends the stream instead of writing a JSON error into it.
func TestEventStreamPanicDoesNotAppendAJSONError(t *testing.T) {
	for _, tc := range []struct {
		name, wantBody string
		sendFirst      bool
	}{
		{"before the first event", "", false},
		{"after the first event", "event: n\ndata: 1\n\n", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			e.handler.handle("GET /sse/panic", func(w http.ResponseWriter, r *http.Request) error {
				s, err := newEventStream(w, r)
				if err != nil {
					return err
				}
				defer s.Close()
				if tc.sendFirst {
					if err := s.Send("n", "1"); err != nil {
						return err
					}
				}
				panic("boom: simulated bug")
			})
			base := sseServer(t, e, nil)

			resp, err := http.Get(base + "/sse/panic")
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusOK || !strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream") {
				t.Fatalf("status %d, Content-Type %q: the stream had started, so the reply cannot become an error",
					resp.StatusCode, resp.Header.Get("Content-Type"))
			}
			body, _ := io.ReadAll(resp.Body)
			if string(body) != tc.wantBody {
				t.Fatalf("body = %q, want %q", body, tc.wantBody)
			}
			logs := e.logs.waitForRequestLog(t, 1)
			if logs[0]["level"] != "ERROR" || !strings.Contains(fmt.Sprint(logs[0]["error"]), "boom: simulated bug") {
				t.Errorf("the panic was not logged as an error: %v", logs[0])
			}
		})
	}
}

// failingWriter is a response writer whose writes or flushes can be made to
// fail, as they do once a client has gone.
type failingWriter struct {
	header               http.Header
	failWrite, failFlush bool
	written              int
}

func (f *failingWriter) Header() http.Header { return f.header }
func (f *failingWriter) WriteHeader(int)     {}

func (f *failingWriter) Write(p []byte) (int, error) {
	if f.failWrite {
		return 0, io.ErrClosedPipe
	}
	f.written += len(p)
	return len(p), nil
}

func (f *failingWriter) FlushError() error {
	if f.failFlush {
		return io.ErrClosedPipe
	}
	return nil
}

// Edge case: a failed write or flush is reported to the handler and cancels
// the stream's context at once, so the work behind the stream stops without
// waiting for net/http to notice the dead connection.
func TestEventStreamFailedWriteCancelsTheContext(t *testing.T) {
	for _, tc := range []string{"write", "flush"} {
		t.Run(tc, func(t *testing.T) {
			w := &failingWriter{header: http.Header{}}
			s, err := newEventStream(w, httptest.NewRequest(http.MethodGet, "/sse", nil))
			if err != nil {
				t.Fatal(err)
			}
			defer s.Close()
			if err := s.Send("n", "1"); err != nil {
				t.Fatal(err)
			}
			w.failWrite, w.failFlush = tc == "write", tc == "flush"
			if err := s.Send("n", "2"); !errors.Is(err, io.ErrClosedPipe) {
				t.Fatalf("Send = %v, want the %s error", err, tc)
			}
			if s.Context().Err() == nil {
				t.Errorf("the context is still live after a failed %s", tc)
			}
			w.failWrite, w.failFlush = false, false
			before := w.written
			if err := s.Send("n", "3"); !errors.Is(err, context.Canceled) || w.written != before {
				t.Errorf("Send after the failure = %v, wrote %d bytes; want context.Canceled and no write", err, w.written-before)
			}
		})
	}
	t.Run("opening flush", func(t *testing.T) {
		w := &failingWriter{header: http.Header{}, failFlush: true}
		if s, err := newEventStream(w, httptest.NewRequest(http.MethodGet, "/sse", nil)); err == nil {
			s.Close()
			t.Fatal("newEventStream succeeded though the headers could not be flushed")
		}
	})
}

// Criterion: existing routes behave the same. The deadlines a stream changes
// belong to its own request: on the same keep-alive connection, the next
// ordinary request is still cut off by the write timeout.
func TestEventStreamLeavesOtherRoutesTimeouts(t *testing.T) {
	const timeout = 300 * time.Millisecond
	big := []byte(strings.Repeat("Z", 24<<20))
	e := newEnv(t)
	e.handler.handle("GET /sse/short", func(w http.ResponseWriter, r *http.Request) error {
		s, err := newEventStream(w, r)
		if err != nil {
			return err
		}
		defer s.Close()
		return s.Send("n", "1")
	})
	e.handler.handle("GET /plain/big", func(w http.ResponseWriter, r *http.Request) error {
		_, _ = w.Write(big)
		return nil
	})
	base := sseServer(t, e, shortTimeouts(timeout))

	client := &http.Client{Transport: &http.Transport{MaxIdleConnsPerHost: 1}}
	defer client.CloseIdleConnections()
	var reused atomic.Bool
	get := func(path string) *http.Response {
		t.Helper()
		trace := &httptrace.ClientTrace{GotConn: func(i httptrace.GotConnInfo) { reused.Store(i.Reused) }}
		req, err := http.NewRequestWithContext(httptrace.WithClientTrace(context.Background(), trace), http.MethodGet, base+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}

	resp := get("/sse/short")
	if _, err := io.Copy(io.Discard, resp.Body); err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()

	resp = get("/plain/big")
	defer resp.Body.Close()
	if !reused.Load() {
		t.Skip("the second request did not reuse the connection, so this run cannot show the deadlines are per request")
	}
	buf := make([]byte, 256<<10)
	total := 0
	var readErr error
	for readErr == nil {
		var n int
		n, readErr = resp.Body.Read(buf)
		total += n
		time.Sleep(15 * time.Millisecond) // about 1.5 s for the whole body
	}
	if readErr == io.EOF && total == len(big) {
		t.Fatalf("an ordinary route after a stream on the same connection was not cut off by the write timeout")
	}
}
