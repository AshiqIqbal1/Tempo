package db

import (
	"regexp"
	"strings"
)

// artistSeparator splits a multi-artist tag such as "A / B", "A/B" or
// "A feat. B" into its parts.
var artistSeparator = regexp.MustCompile(`(?i)\s*/\s*|\s+(?:feat\.?|ft\.?|featuring)\s+`)

// PrimaryArtist returns the lead artist of a tag. The artist list and the
// artist detail query both use it so a listed artist always opens its tracks.
func PrimaryArtist(tag string) string {
	trimmed := strings.TrimSpace(tag)
	first := strings.TrimSpace(artistSeparator.Split(trimmed, 2)[0])
	if first == "" {
		return trimmed
	}
	return first
}
