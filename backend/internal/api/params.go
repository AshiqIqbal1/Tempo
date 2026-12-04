package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
)

const (
	// maxLimit caps every limit parameter, whatever the client asks for.
	maxLimit = 500
	// maxBodyBytes caps request bodies; the API only accepts small JSON objects.
	maxBodyBytes = 1 << 20
)

// pathID parses a positive integer id from the named path segment.
func pathID(r *http.Request, name, what string) (int64, error) {
	id, err := strconv.ParseInt(r.PathValue(name), 10, 64)
	if err != nil || id <= 0 {
		return 0, badRequest(what + " id must be a positive whole number.")
	}
	return id, nil
}

// limitParam reads ?limit=, using def when it is absent and capping it at maxLimit.
func limitParam(q url.Values, def int) (int, error) {
	v := q.Get("limit")
	if v == "" {
		return def, nil
	}
	n, err := strconv.Atoi(v)
	if errors.Is(err, strconv.ErrRange) && !strings.HasPrefix(v, "-") {
		return maxLimit, nil
	}
	if err != nil || n < 1 {
		return 0, badRequest("The limit parameter must be a whole number from 1 to 500.")
	}
	return min(n, maxLimit), nil
}

// offsetParam reads ?offset=, defaulting to 0.
func offsetParam(q url.Values) (int, error) {
	v := q.Get("offset")
	if v == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < 0 {
		return 0, badRequest("The offset parameter must be a whole number of 0 or more.")
	}
	return n, nil
}

// decodeBody reads a JSON request body of at most maxBodyBytes into dst.
func decodeBody(w http.ResponseWriter, r *http.Request, dst any) error {
	return decodeJSON(w, r, dst)
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	err := json.NewDecoder(r.Body).Decode(dst)
	if err == nil {
		return nil
	}
	var tooBig *http.MaxBytesError
	if errors.As(err, &tooBig) {
		return &apiError{
			status:  http.StatusRequestEntityTooLarge,
			code:    "payload_too_large",
			message: "The request body is too large; the limit is 1 MB.",
		}
	}
	return badRequest("The request body must be a JSON object with the expected fields.")
}
