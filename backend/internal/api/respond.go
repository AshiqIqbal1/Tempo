package api

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// apiError is an error with the HTTP status, stable code and human-readable
// message sent to the client. cause is logged, never sent.
type apiError struct {
	status  int
	code    string
	message string
	cause   error
	header  http.Header // extra response headers, such as Retry-After
	// challenge is the one-time sign-in challenge of a 401 mfa_required answer.
	// It is sent beside the error, not inside it.
	challenge *mfaChallenge
}

// mfaChallenge is what a client needs to answer the second step of a sign-in:
// the opaque token, and when the server stops accepting it.
type mfaChallenge struct {
	token   string
	expires time.Time
}

func (e *apiError) Error() string {
	if e.cause != nil {
		return e.message + ": " + e.cause.Error()
	}
	return e.message
}

func (e *apiError) Unwrap() error { return e.cause }

func badRequest(message string) *apiError {
	return &apiError{status: http.StatusBadRequest, code: "bad_request", message: message}
}

func notFound(message string) *apiError {
	return &apiError{status: http.StatusNotFound, code: "not_found", message: message}
}

func internalError(cause error) *apiError {
	return &apiError{
		status:  http.StatusInternalServerError,
		code:    "internal_error",
		message: "The server could not complete this request. Try again, and check the server log if it keeps happening.",
		cause:   cause,
	}
}

type errorBody struct {
	Error errorDetail `json:"error"`
	// MFAToken and MFAExpiresAt are set only on a 401 mfa_required answer, which
	// carries the challenge for the code step next to the error.
	MFAToken     string     `json:"mfa_token,omitempty"`
	MFAExpiresAt *time.Time `json:"mfa_expires_at,omitempty"`
}

type errorDetail struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

// writeError sends err as {"error":{"code","message"}}. Errors that are not an
// *apiError become a 500 whose cause goes to the access log.
func writeError(w http.ResponseWriter, r *http.Request, err error) {
	var ae *apiError
	if !errors.As(err, &ae) {
		ae = internalError(err)
	}
	if ae.status >= 500 && ae.cause != nil {
		infoFrom(r).err = ae.cause
	}
	for k, v := range ae.header {
		w.Header()[k] = v
	}
	body := errorBody{Error: errorDetail{Code: ae.code, Message: ae.message}}
	if ae.challenge != nil {
		expires := ae.challenge.expires.UTC()
		body.MFAToken, body.MFAExpiresAt = ae.challenge.token, &expires
	}
	_ = writeJSON(w, r, ae.status, body)
}

const (
	// gzipMinBytes is the smallest JSON body worth compressing.
	gzipMinBytes = 1024
	// gzipLevel 3 compresses the 486 KB album list of a 50k-track library to
	// 46 KB in about 1.2 ms, as fast as level 1 and 17% smaller.
	gzipLevel = 3
)

var (
	gzipWriters = sync.Pool{New: func() any {
		zw, _ := gzip.NewWriterLevel(nil, gzipLevel)
		return zw
	}}
	gzipBuffers = sync.Pool{New: func() any { return new(bytes.Buffer) }}
)

// writeJSON encodes v and writes it with the given status. Bodies over
// gzipMinBytes are gzip-encoded when the client accepts it. A nil slice must
// not be passed for a list; use nonNil so clients get [] rather than null.
func writeJSON(w http.ResponseWriter, r *http.Request, status int, v any) error {
	body, err := json.Marshal(v)
	if err != nil {
		return internalError(err)
	}
	body = append(body, '\n')

	h := w.Header()
	h.Set("Content-Type", "application/json; charset=utf-8")
	h.Add("Vary", "Accept-Encoding")
	if len(body) > gzipMinBytes && acceptsGzip(r) {
		buf := gzipBuffers.Get().(*bytes.Buffer)
		buf.Reset()
		defer gzipBuffers.Put(buf)
		zw := gzipWriters.Get().(*gzip.Writer)
		zw.Reset(buf)
		_, _ = zw.Write(body) // writes to a bytes.Buffer cannot fail
		_ = zw.Close()
		gzipWriters.Put(zw)
		body = buf.Bytes()
		h.Set("Content-Encoding", "gzip")
	}
	h.Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	_, _ = w.Write(body) // a write error means the client went away
	return nil
}

// acceptsGzip reports whether the request's Accept-Encoding allows gzip,
// honoring q=0 and the * wildcard.
func acceptsGzip(r *http.Request) bool {
	gzipQ, anyQ := -1.0, -1.0
	for _, header := range r.Header.Values("Accept-Encoding") {
		for part := range strings.SplitSeq(header, ",") {
			coding, params, _ := strings.Cut(part, ";")
			coding = strings.TrimSpace(coding)
			q := 1.0
			for param := range strings.SplitSeq(params, ";") {
				key, val, ok := strings.Cut(param, "=")
				if ok && strings.EqualFold(strings.TrimSpace(key), "q") {
					f, err := strconv.ParseFloat(strings.TrimSpace(val), 64)
					if err != nil {
						f = 0
					}
					q = f
				}
			}
			switch {
			case strings.EqualFold(coding, "gzip"), strings.EqualFold(coding, "x-gzip"):
				gzipQ = q
			case coding == "*":
				anyQ = q
			}
		}
	}
	if gzipQ >= 0 {
		return gzipQ > 0
	}
	return anyQ > 0
}

// nonNil returns an empty slice for nil so it encodes as [] instead of null.
func nonNil[T any](s []T) []T {
	if s == nil {
		return []T{}
	}
	return s
}
