package api

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"runtime/debug"
	"strings"
	"time"
)

// requestInfo carries per-request details from handlers to the access log.
type requestInfo struct {
	id    string
	err   error  // cause of a 5xx response
	stack []byte // set when a handler panicked
	quiet bool   // log at debug level (health checks)
}

type requestInfoKey struct{}

// infoFrom returns the request's info, or a throwaway one outside ServeHTTP.
func infoFrom(r *http.Request) *requestInfo {
	if info, ok := r.Context().Value(requestInfoKey{}).(*requestInfo); ok {
		return info
	}
	return &requestInfo{}
}

// ServeHTTP wraps every request with a request id, panic recovery, JSON errors
// for unmatched routes and one structured access log line.
func (a *Router) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	info := &requestInfo{id: requestID(r.Header.Get("X-Request-Id"))}
	w.Header().Set("X-Request-Id", info.id)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	rec := &responseRecorder{ResponseWriter: w}

	// The pattern names the route without any ids or query values.
	_, pattern := a.mux.Handler(r)
	route := "unmatched"
	if pattern != "" {
		route = pattern
		if _, path, ok := strings.Cut(pattern, " "); ok {
			route = path // drop the method; it is logged separately
		}
	}
	r = r.WithContext(context.WithValue(r.Context(), requestInfoKey{}, info))

	defer func() {
		if p := recover(); p != nil {
			if p == http.ErrAbortHandler {
				a.logRequest(r, route, rec, info, time.Since(start))
				panic(p) // net/http aborts the response quietly
			}
			info.err = fmt.Errorf("panic: %v", p)
			info.stack = debug.Stack()
			if !rec.wroteHeader {
				writeError(rec, r, internalError(nil))
			}
		}
		a.logRequest(r, route, rec, info, time.Since(start))
	}()

	if pattern == "" {
		serveUnmatched(a.mux, rec, r)
		return
	}
	a.mux.ServeHTTP(rec, r)
}

func (a *Router) logRequest(r *http.Request, route string, rec *responseRecorder, info *requestInfo, d time.Duration) {
	status := rec.status
	if status == 0 {
		status = http.StatusOK
	}
	level := slog.LevelInfo
	switch {
	case status >= 500 || info.err != nil:
		level = slog.LevelError
	case info.quiet:
		level = slog.LevelDebug
	}
	if !a.logger.Enabled(context.Background(), level) {
		return
	}
	attrs := []slog.Attr{
		slog.String("request_id", info.id),
		slog.String("method", r.Method),
		slog.String("route", route),
		slog.Int("status", status),
		slog.Float64("duration_ms", float64(d.Microseconds())/1000),
		slog.Int64("bytes", rec.bytes),
	}
	if info.err != nil {
		attrs = append(attrs, slog.String("error", info.err.Error()))
	}
	if info.stack != nil {
		attrs = append(attrs, slog.String("stack", string(info.stack)))
	}
	a.logger.LogAttrs(context.Background(), level, "request", attrs...)
}

// serveUnmatched turns the mux's plain-text 404 and 405 replies into JSON errors.
func serveUnmatched(mux *http.ServeMux, w http.ResponseWriter, r *http.Request) {
	c := &captureWriter{header: http.Header{}}
	mux.ServeHTTP(c, r)
	switch c.status {
	case http.StatusMethodNotAllowed:
		w.Header().Set("Allow", c.header.Get("Allow"))
		writeError(w, r, &apiError{
			status:  http.StatusMethodNotAllowed,
			code:    "method_not_allowed",
			message: fmt.Sprintf("This endpoint does not accept %s requests.", r.Method),
		})
	case http.StatusNotFound, 0:
		writeError(w, r, notFound("No endpoint matches this path."))
	default: // for example a redirect to the canonical path
		for k, v := range c.header {
			w.Header()[k] = v
		}
		w.WriteHeader(c.status)
	}
}

// captureWriter records the status and headers of a reply and drops its body.
type captureWriter struct {
	header http.Header
	status int
}

func (c *captureWriter) Header() http.Header { return c.header }

func (c *captureWriter) WriteHeader(status int) {
	if c.status == 0 {
		c.status = status
	}
}

func (c *captureWriter) Write(b []byte) (int, error) {
	c.WriteHeader(http.StatusOK)
	return len(b), nil
}

// responseRecorder records the status and size of a response. It keeps the
// underlying writer reachable through Unwrap (for http.ResponseController) and
// forwards ReadFrom so file responses still use sendfile.
type responseRecorder struct {
	http.ResponseWriter
	status      int
	bytes       int64
	wroteHeader bool
}

func (r *responseRecorder) WriteHeader(status int) {
	if !r.wroteHeader {
		r.status = status
		r.wroteHeader = true
	}
	r.ResponseWriter.WriteHeader(status)
}

func (r *responseRecorder) Write(b []byte) (int, error) {
	if !r.wroteHeader {
		r.WriteHeader(http.StatusOK)
	}
	n, err := r.ResponseWriter.Write(b)
	r.bytes += int64(n)
	return n, err
}

func (r *responseRecorder) ReadFrom(src io.Reader) (int64, error) {
	if !r.wroteHeader {
		r.WriteHeader(http.StatusOK)
	}
	n, err := io.Copy(r.ResponseWriter, src)
	r.bytes += n
	return n, err
}

func (r *responseRecorder) Unwrap() http.ResponseWriter { return r.ResponseWriter }

// requestID returns the client's X-Request-Id when it is a short token, and a
// new random id otherwise, so ids can be correlated through a proxy without
// letting clients inject arbitrary text into the logs.
func requestID(incoming string) string {
	if validRequestID(incoming) {
		return incoming
	}
	var b [8]byte
	_, _ = rand.Read(b[:]) // crypto/rand.Read never fails
	return hex.EncodeToString(b[:])
}

func validRequestID(s string) bool {
	if s == "" || len(s) > 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !('a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9' || c == '-' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}
