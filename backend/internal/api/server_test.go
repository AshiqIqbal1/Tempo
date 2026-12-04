//go:build unix

package api

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os/signal"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func discardLogger() *slog.Logger { return slog.New(slog.DiscardHandler) }

// Criterion: read-header, read, write and idle timeouts are set.
func TestServerTimeoutsAreSet(t *testing.T) {
	srv := NewServer(":0", http.NotFoundHandler(), discardLogger())
	for name, d := range map[string]time.Duration{
		"ReadHeaderTimeout": srv.ReadHeaderTimeout,
		"ReadTimeout":       srv.ReadTimeout,
		"WriteTimeout":      srv.WriteTimeout,
		"IdleTimeout":       srv.IdleTimeout,
	} {
		if d <= 0 || d > 5*time.Minute {
			t.Errorf("%s = %v, want a positive bound", name, d)
		}
	}
	if srv.ReadHeaderTimeout > srv.ReadTimeout {
		t.Errorf("ReadHeaderTimeout %v exceeds ReadTimeout %v", srv.ReadHeaderTimeout, srv.ReadTimeout)
	}
	if srv.ErrorLog == nil {
		t.Errorf("ErrorLog is not routed to the structured logger")
	}
}

// startServer runs Serve on a loopback listener and returns its address.
func startServer(t *testing.T, ctx context.Context, srv *http.Server, shutdownTimeout time.Duration) (string, <-chan error) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- Serve(ctx, srv, ln, discardLogger(), shutdownTimeout) }()
	return ln.Addr().String(), done
}

// Criterion: given SIGTERM, in-flight requests complete and new connections are refused.
func TestSIGTERMDrainsInFlightRequestsAndRefusesNewConnections(t *testing.T) {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM)
	defer stop()

	started := make(chan struct{})
	release := make(chan struct{})
	h := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-release
		_, _ = io.WriteString(w, "finished")
	})
	addr, done := startServer(t, ctx, NewServer("", h, discardLogger()), 10*time.Second)

	type result struct {
		body string
		err  error
	}
	inFlight := make(chan result, 1)
	go func() {
		resp, err := http.Get("http://" + addr + "/slow")
		if err != nil {
			inFlight <- result{err: err}
			return
		}
		defer resp.Body.Close()
		b, err := io.ReadAll(resp.Body)
		inFlight <- result{string(b), err}
	}()
	<-started

	if err := syscall.Kill(syscall.Getpid(), syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}

	// New connections are refused while the request is still in flight.
	deadline := time.Now().Add(3 * time.Second)
	for {
		c, err := net.DialTimeout("tcp", addr, 200*time.Millisecond)
		if err != nil {
			if !errors.Is(err, syscall.ECONNREFUSED) {
				t.Logf("dial error after SIGTERM: %v", err)
			}
			break
		}
		c.Close()
		if time.Now().After(deadline) {
			t.Fatal("server still accepts connections 3s after SIGTERM")
		}
		time.Sleep(10 * time.Millisecond)
	}
	select {
	case err := <-done:
		t.Fatalf("Serve returned before the in-flight request finished: %v", err)
	case <-time.After(100 * time.Millisecond):
	}

	close(release)
	res := <-inFlight
	if res.err != nil || res.body != "finished" {
		t.Fatalf("in-flight request: body %q err %v", res.body, res.err)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Serve returned %v after a clean drain", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Serve did not return after the drain")
	}
}

// Criterion: in-flight requests get at most the shutdown timeout (8 s in production).
func TestShutdownForceClosesAfterTimeout(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	started := make(chan struct{})
	h := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done() // never finishes on its own
	})
	addr, done := startServer(t, ctx, NewServer("", h, discardLogger()), 300*time.Millisecond)

	clientErr := make(chan error, 1)
	go func() {
		resp, err := http.Get("http://" + addr + "/hang")
		if err == nil {
			_, err = io.ReadAll(resp.Body)
			resp.Body.Close()
		}
		clientErr <- err
	}()
	<-started
	begin := time.Now()
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("Serve did not return after the shutdown timeout")
	}
	if took := time.Since(begin); took < 250*time.Millisecond || took > 3*time.Second {
		t.Errorf("shutdown took %v, want about the 300ms timeout", took)
	}
	if err := <-clientErr; err == nil {
		t.Errorf("hung request completed normally; expected the connection to be closed")
	}
}

func TestServeReturnsListenErrors(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ln.Close()
	err = Serve(context.Background(), NewServer("", http.NotFoundHandler(), discardLogger()), ln, discardLogger(), time.Second)
	if err == nil {
		t.Fatal("Serve on a closed listener returned nil")
	}
}

// Criterion: the write timeout is streaming-safe. A slow reader of a long
// audio stream is not cut off by WriteTimeout, while a normal handler is.
func TestWriteTimeoutIsStreamingSafe(t *testing.T) {
	e := newEnv(t)
	big := bytes.Repeat([]byte{0x5A}, 24<<20)
	id := e.addTrack(models.Track{Title: "long", Path: e.addFile("long.m4b", big)})

	mux := http.NewServeMux()
	mux.Handle("/tracks/", e.authed())
	mux.HandleFunc("/plain", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(big) // a handler that does not opt out of the deadline
	})
	srv := NewServer("", mux, discardLogger())
	srv.WriteTimeout = 300 * time.Millisecond
	srv.ReadTimeout = 300 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr, _ := startServer(t, ctx, srv, time.Second)

	slowRead := func(url string) (int, error) {
		resp, err := http.Get(url)
		if err != nil {
			return 0, err
		}
		defer resp.Body.Close()
		buf := make([]byte, 256<<10)
		total := 0
		for {
			n, err := resp.Body.Read(buf)
			total += n
			if err == io.EOF {
				return total, nil
			}
			if err != nil {
				return total, err
			}
			time.Sleep(15 * time.Millisecond) // about 1.5 s for the whole file
		}
	}

	n, err := slowRead(fmt.Sprintf("http://%s/tracks/%d/stream", addr, id))
	if err != nil || n != len(big) {
		t.Fatalf("slow stream read %d of %d bytes, err %v", n, len(big), err)
	}
	// Control: the same slow read of a normal handler is cut off, which proves
	// the timeout is active and the stream handler is what opts out.
	n, err = slowRead("http://" + addr + "/plain")
	if err == nil && n == len(big) {
		t.Fatalf("control handler was not cut off by WriteTimeout")
	}
	if err != nil && !strings.Contains(err.Error(), "unexpected EOF") && !strings.Contains(err.Error(), "reset") {
		t.Logf("control read ended with: %v", err)
	}
}
