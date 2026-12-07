package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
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
	return decodeJSONBody(w, r, dst, false)
}

// decodeStrictBody is decodeBody for a body that must not carry a field the
// API does not know. A smart playlist's rules are one: a misspelled rule that
// was silently ignored would save a playlist that does not mean what it says.
func decodeStrictBody(w http.ResponseWriter, r *http.Request, dst any) error {
	return decodeJSONBody(w, r, dst, true)
}

func decodeJSONBody(w http.ResponseWriter, r *http.Request, dst any, strict bool) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	if strict {
		dec.DisallowUnknownFields()
	}
	err := dec.Decode(dst)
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
	if field, ok := strings.CutPrefix(err.Error(), "json: unknown field "); ok && strict {
		return badRequest("The request body has a field that is not understood: " + field + ".")
	}
	return badRequest("The request body must be a JSON object with the expected fields.")
}

// errBadSearchText is returned for text that cannot be searched: SQLite reads
// a NUL as the end of a pattern, and invalid UTF-8 can never match a stored tag.
var errBadSearchText = badRequest("The search text must be valid UTF-8 without NUL characters.")

// searchText returns the named parameter, or errBadSearchText if it cannot be searched.
func searchText(q url.Values, name string) (string, error) {
	v := q.Get(name)
	if !utf8.ValidString(v) || strings.ContainsRune(v, 0) {
		return "", errBadSearchText
	}
	return v, nil
}

// yearParam reads a whole number of years from 1 to 9999. An empty value is
// the same as leaving the parameter out and gives 0.
func yearParam(q url.Values, name string) (int, error) {
	v := strings.TrimSpace(q.Get(name))
	if name == "decade" {
		v = strings.TrimSuffix(strings.TrimSuffix(v, "s"), "S") // 1990s
	}
	if v == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < 1 || n > 9999 {
		return 0, badRequest("The " + name + " parameter must be a whole year from 1 to 9999, such as 1994 or 1990s.")
	}
	return n, nil
}

// trackQuery reads what the track lists share: q (words to find in the title,
// artist, album or genre), the artist, album and genre filters, year, decade,
// limit and after. A missing limit is defaultLimit.
func trackQuery(q url.Values, defaultLimit int) (db.Query, error) {
	limit, err := limitParam(q, defaultLimit)
	if err != nil {
		return db.Query{}, err
	}
	query := db.Query{After: q.Get("after"), Limit: limit}
	for name, dst := range map[string]*string{"q": &query.Text, "artist": &query.Artist, "album": &query.Album, "genre": &query.Genre} {
		if *dst, err = searchText(q, name); err != nil {
			return db.Query{}, err
		}
	}
	if query.Year, err = yearParam(q, "year"); err != nil {
		return db.Query{}, err
	}
	if query.Decade, err = yearParam(q, "decade"); err != nil {
		return db.Query{}, err
	}
	return query, nil
}

// hasCriteria reports whether the query says anything about which tracks it wants.
func hasCriteria(q db.Query) bool {
	for _, s := range []string{q.Text, q.Artist, q.Album, q.Genre} {
		if strings.TrimSpace(s) != "" {
			return true
		}
	}
	return q.Year != 0 || q.Decade != 0
}
