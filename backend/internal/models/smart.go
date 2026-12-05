package models

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// Orders a smart playlist can list its tracks in. The empty order is library
// order, which is track id.
const (
	SmartOrderRecentlyAdded = "recently_added" // newest first
	SmartOrderMostPlayed    = "most_played"    // most plays by the user first, then the latest play
	SmartOrderRandom        = "random"         // a fresh shuffle, kept stable while a client pages through it
	// SmartOrderPath is by file path, which keeps the chapters of an audiobook
	// in order. Only the built-in playlists use it; saved rules cannot.
	SmartOrderPath = "path"
)

// The most a rule may ask for. They keep a typo from becoming a query that
// reads years of history, and keep a stored rule set small.
const (
	MaxSmartLimit    = 5000
	MaxSmartDays     = 3650
	MaxSmartPlays    = 100000
	MaxSmartTextLen  = 200
	MaxSmartNameLen  = 120
	smartYearFloor   = 1
	smartYearCeiling = 9999
)

// SmartRules is the rule set of a smart playlist. Every rule that is set must
// match for a track to be in the playlist (they combine with AND), and a rule
// left at its zero value is not set. The playlist is evaluated again each time
// it is read, so it follows the library and the listening history.
//
// The first group of rules look at the track's tags, and are the filters that
// the track list and search take: a name or genre matches as a part of the tag
// without regard to case or accents, a year is exact, a range holds its two
// ends, and a decade is its first year (1990 for the nineties). The rest look
// at the person who reads the playlist: only that person's plays and likes are
// counted.
type SmartRules struct {
	Artist  string `json:"artist,omitempty"`
	Album   string `json:"album,omitempty"`
	Genre   string `json:"genre,omitempty"`
	Year    int    `json:"year,omitempty"`
	YearMin int    `json:"year_min,omitempty"`
	YearMax int    `json:"year_max,omitempty"`
	Decade  int    `json:"decade,omitempty"`

	// PlayedWithinDays keeps tracks the reader played in the last N days.
	PlayedWithinDays int `json:"played_within_days,omitempty"`
	// MinPlays keeps tracks the reader has played at least N times.
	MinPlays int `json:"min_plays,omitempty"`
	// MaxPlays keeps tracks the reader has played at most N times. It is a
	// pointer because 0 means something: a track that was never played.
	MaxPlays *int `json:"max_plays,omitempty"`
	// Liked keeps tracks in the reader's Liked Songs playlist.
	Liked bool `json:"liked,omitempty"`
	// AddedWithinDays keeps tracks that joined the library in the last N days.
	AddedWithinDays int `json:"added_within_days,omitempty"`

	// Order is one of the SmartOrder values, or empty for library order.
	Order string `json:"order,omitempty"`
	// Limit keeps the first N tracks of the order. 0 keeps them all.
	Limit int `json:"limit,omitempty"`
}

// InvalidRulesError says which rule is wrong, in a sentence a person can read.
type InvalidRulesError struct{ Message string }

func (e *InvalidRulesError) Error() string { return e.Message }

func invalidRules(msg string) error { return &InvalidRulesError{Message: msg} }

// Validate checks a rule set that a person wrote. It returns an
// *InvalidRulesError for the first problem it finds.
func (r SmartRules) Validate() error {
	for _, f := range []struct{ name, value string }{
		{"artist", r.Artist}, {"album", r.Album}, {"genre", r.Genre},
	} {
		switch {
		case !utf8.ValidString(f.value) || strings.ContainsRune(f.value, 0):
			return invalidRules("The " + f.name + " rule must be valid UTF-8 text without NUL characters.")
		case utf8.RuneCountInString(f.value) > MaxSmartTextLen:
			return invalidRules("The " + f.name + " rule must be at most 200 characters.")
		}
	}
	for _, f := range []struct {
		name  string
		value int
	}{
		{"year", r.Year}, {"year_min", r.YearMin}, {"year_max", r.YearMax}, {"decade", r.Decade},
	} {
		if f.value != 0 && (f.value < smartYearFloor || f.value > smartYearCeiling) {
			return invalidRules("The " + f.name + " rule must be a whole year from 1 to 9999.")
		}
	}
	if r.YearMin != 0 && r.YearMax != 0 && r.YearMin > r.YearMax {
		return invalidRules("The year_min rule must not be later than year_max.")
	}
	for _, f := range []struct {
		name  string
		value int
		max   int
	}{
		{"played_within_days", r.PlayedWithinDays, MaxSmartDays},
		{"added_within_days", r.AddedWithinDays, MaxSmartDays},
		{"min_plays", r.MinPlays, MaxSmartPlays},
		{"limit", r.Limit, MaxSmartLimit},
	} {
		if f.value < 0 || f.value > f.max {
			return invalidRules("The " + f.name + " rule must be a whole number from 0 to " + strconv.Itoa(f.max) + ".")
		}
	}
	if r.MaxPlays != nil {
		if *r.MaxPlays < 0 || *r.MaxPlays > MaxSmartPlays {
			return invalidRules("The max_plays rule must be a whole number from 0 to " + strconv.Itoa(MaxSmartPlays) + ".")
		}
		if r.MinPlays > *r.MaxPlays {
			return invalidRules("The min_plays rule must not be more than max_plays.")
		}
	}
	switch r.Order {
	case "", SmartOrderRecentlyAdded, SmartOrderMostPlayed, SmartOrderRandom:
	default:
		return invalidRules("The order rule must be recently_added, most_played or random, or left out for library order.")
	}
	return nil
}

// ValidateSmartName checks the name of a smart playlist.
func ValidateSmartName(name string) error {
	switch {
	case strings.TrimSpace(name) == "":
		return invalidRules("The playlist name must not be empty.")
	case !utf8.ValidString(name) || strings.ContainsRune(name, 0):
		return invalidRules("The playlist name must be valid UTF-8 text without NUL characters.")
	case utf8.RuneCountInString(name) > MaxSmartNameLen:
		return invalidRules("The playlist name must be at most 120 characters.")
	}
	return nil
}
