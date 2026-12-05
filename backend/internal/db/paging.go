package db

import (
	"bytes"
	"cmp"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Keyset pagination. A page is the rows that sort after the row the client
// last saw, so a page costs the same however deep it is, and rows added or
// removed between two requests never repeat or skip an item. The cursor
// (the "after" value) is the sort key of the last row, which clients treat as
// an opaque string.
//
// Every list fetches limit+1 rows. The extra row only tells whether another
// page exists, and is not returned.

// ErrInvalidCursor is returned when an after cursor is malformed, or was made
// for a different list.
var ErrInvalidCursor = errors.New("invalid page cursor")

var errBadLimit = errors.New("page limit must be at least 1")

// maxCursorLen bounds the size of a cursor, so a hostile one is not decoded.
const maxCursorLen = 2048

// maxArtistTagTerms is the most artist tags that one artist's track list reads
// with a merge of index lookups. SQLite allows 500 terms in a compound query.
// An artist with more distinct tags (every "feat." spelling is one) is read
// with a single IN query, which needs a temporary sort of just that artist's tracks.
const maxArtistTagTerms = 200

const (
	cursorTracks         = "tracks"
	cursorAlbums         = "albums"
	cursorArtists        = "artists"
	cursorArtistTracks   = "artist-tracks"
	cursorAlbumTracks    = "album-tracks"
	cursorPlaylistTracks = "playlist-tracks"
)

// cursorBody is what a cursor holds. Strings travel as bytes (base64 in JSON)
// because tags are not always valid UTF-8 and the cursor must return exactly
// the bytes that are stored.
type cursorBody struct {
	Kind    string   `json:"k"`
	Strings [][]byte `json:"s,omitempty"`
	Ints    []int64  `json:"i,omitempty"`
}

func encodeCursor(kind string, strs []string, ints ...int64) string {
	body := cursorBody{Kind: kind, Ints: ints}
	for _, s := range strs {
		body.Strings = append(body.Strings, []byte(s))
	}
	raw, err := json.Marshal(body)
	if err != nil {
		panic(err) // a struct of strings and integers always encodes
	}
	return base64.RawURLEncoding.EncodeToString(raw)
}

// decodeCursor returns the key of a cursor made for the list of this kind,
// which must hold the given number of strings and integers.
func decodeCursor(cursor, kind string, nStrings, nInts int) ([]string, []int64, error) {
	if len(cursor) > maxCursorLen {
		return nil, nil, ErrInvalidCursor
	}
	raw, err := base64.RawURLEncoding.Strict().DecodeString(cursor)
	if err != nil {
		return nil, nil, ErrInvalidCursor
	}
	var body cursorBody
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil || dec.More() {
		return nil, nil, ErrInvalidCursor
	}
	if body.Kind != kind || len(body.Strings) != nStrings || len(body.Ints) != nInts {
		return nil, nil, ErrInvalidCursor
	}
	strs := make([]string, nStrings)
	for i, b := range body.Strings {
		strs[i] = string(b)
	}
	return strs, body.Ints, nil
}

// makePage turns the rows of a query that asked for limit+1 into a page.
// cursorAt returns the cursor for the item at an index of items.
func makePage[T any](items []T, limit int, cursorAt func(i int) string) models.Page[T] {
	page := models.Page[T]{Items: items}
	if page.Items == nil {
		page.Items = []T{}
	}
	if len(items) > limit {
		page.Items = items[:limit]
		next := cursorAt(limit - 1)
		page.Next = &next
	}
	return page
}

func trackPage(tracks []models.Track, limit int, cursorOf func(models.Track) string) models.Page[models.Track] {
	return makePage(tracks, limit, func(i int) string { return cursorOf(tracks[i]) })
}

const trackColumns = "id, title, artist, album, path, year, genre, duration"

// ListTracks returns the tracks after the cursor, in id order.
func (db *DB) ListTracks(after string, limit int) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	if limit < 1 {
		return page, errBadLimit
	}
	var afterID int64
	if after != "" {
		_, ints, err := decodeCursor(after, cursorTracks, 0, 1)
		if err != nil {
			return page, err
		}
		afterID = ints[0]
	}
	query, args := tracksQuery(afterID, limit+1)
	tracks, err := db.queryTracks(query, args...)
	if err != nil {
		return page, err
	}
	return trackPage(tracks, limit, func(t models.Track) string {
		return encodeCursor(cursorTracks, nil, t.ID)
	}), nil
}

func tracksQuery(afterID int64, limit int) (string, []any) {
	return `SELECT ` + trackColumns + ` FROM tracks WHERE ` + notMissing + ` AND id > ? ORDER BY id LIMIT ?`, []any{afterID, limit}
}

// albumKey is the sort key of an album: the pair that identifies it.
type albumKey struct{ album, artist string }

// ListAlbums returns the albums after the cursor, ordered by album title and
// then artist, both compared byte by byte.
func (db *DB) ListAlbums(after string, limit int) (models.Page[models.AlbumGroup], error) {
	var page models.Page[models.AlbumGroup]
	if limit < 1 {
		return page, errBadLimit
	}
	var key *albumKey
	if after != "" {
		strs, _, err := decodeCursor(after, cursorAlbums, 2, 0)
		if err != nil {
			return page, err
		}
		key = &albumKey{strs[0], strs[1]}
	}
	query, args := albumsQuery(key, limit+1)
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return page, err
	}
	albums, err := collect(rows, func(rows *sql.Rows) (models.AlbumGroup, error) {
		var a models.AlbumGroup
		err := rows.Scan(&a.Album, &a.Artist, &a.TrackCount, &a.Year, &a.FirstTrackID)
		return a, err
	})
	if err != nil {
		return page, err
	}
	return makePage(albums, limit, func(i int) string {
		return encodeCursor(cursorAlbums, []string{albums[i].Album, albums[i].Artist})
	}), nil
}

// albumsQuery reads albums in index order from idx_tracks_album_artist: the
// row-value comparison seeks to the cursor, and GROUP BY and ORDER BY follow
// the index, so nothing is sorted and only the page's rows are read.
func albumsQuery(after *albumKey, limit int) (string, []any) {
	var args []any
	where := " WHERE " + notMissing
	if after != nil {
		where += " AND (album, artist) > (?, ?)"
		args = append(args, after.album, after.artist)
	}
	return `SELECT album, artist, COUNT(*), MAX(year), MIN(id) FROM tracks` + where +
		` GROUP BY album, artist ORDER BY album, artist LIMIT ?`, append(args, limit)
}

// ListArtists returns the artists after the cursor, sorted by name without
// regard to case. Every artist is listed, however few tracks they have.
// A non-empty search keeps the artists whose name contains it, in any case.
// Tracks are grouped under their lead artist (see PrimaryArtist), so "A / B"
// and "A feat. C" count for A.
func (db *DB) ListArtists(search, after string, limit int) (models.Page[models.ArtistGroup], error) {
	var page models.Page[models.ArtistGroup]
	if limit < 1 {
		return page, errBadLimit
	}
	var afterName string
	if after != "" {
		strs, _, err := decodeCursor(after, cursorArtists, 1, 0)
		if err != nil {
			return page, err
		}
		afterName = strs[0]
	}
	counts, err := db.artistCounts()
	if err != nil {
		return page, err
	}

	type entry struct {
		fold  string
		group models.ArtistGroup
	}
	needle := strings.ToLower(strings.TrimSpace(search))
	afterFold := strings.ToLower(afterName)
	compare := func(aFold, aName, bFold, bName string) int {
		return cmp.Or(cmp.Compare(aFold, bFold), cmp.Compare(aName, bName))
	}
	entries := make([]entry, 0, len(counts))
	for name, n := range counts {
		fold := strings.ToLower(name)
		if needle != "" && !strings.Contains(fold, needle) {
			continue
		}
		if after != "" && compare(fold, name, afterFold, afterName) <= 0 {
			continue
		}
		entries = append(entries, entry{fold, models.ArtistGroup{Artist: name, TrackCount: n}})
	}
	slices.SortFunc(entries, func(a, b entry) int { return compare(a.fold, a.group.Artist, b.fold, b.group.Artist) })

	items := make([]models.ArtistGroup, 0, min(len(entries), limit+1))
	for _, e := range entries[:min(len(entries), limit+1)] {
		items = append(items, e.group)
	}
	return makePage(items, limit, func(i int) string {
		return encodeCursor(cursorArtists, []string{items[i].Artist})
	}), nil
}

// artistCounts counts tracks per lead artist. Grouping by the tag first lets
// SQLite read the artist index alone.
func (db *DB) artistCounts() (map[string]int, error) {
	rows, err := db.read.Query("SELECT artist, COUNT(*) FROM tracks WHERE " + notMissing + " GROUP BY artist")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	counts := map[string]int{}
	for rows.Next() {
		var tag string
		var n int
		if err := rows.Scan(&tag, &n); err != nil {
			return nil, err
		}
		counts[PrimaryArtist(tag)] += n
	}
	return counts, rows.Err()
}

// artistTags returns the artist tags whose lead artist is name. A tag's lead
// artist is its text after leading whitespace, cut at the first separator, so
// every such tag starts with name or with a whitespace character. Those ranges
// of idx_tracks_artist are read, and the tags in them are matched exactly.
func (db *DB) artistTags(name string) ([]string, error) {
	query, args := artistTagsQuery(name)
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return nil, err
	}
	tags, err := collect(rows, func(rows *sql.Rows) (string, error) {
		var tag string
		err := rows.Scan(&tag)
		return tag, err
	})
	if err != nil {
		return nil, err
	}
	slices.Sort(tags)
	tags = slices.Compact(tags)
	return slices.DeleteFunc(tags, func(tag string) bool { return PrimaryArtist(tag) != name }), nil
}

// tagRange holds the tags from lo up to but not including hi. An empty hi has
// no upper bound.
type tagRange struct{ lo, hi string }

// leadingSpaceRanges hold every tag that starts with whitespace, as
// strings.TrimSpace sees it: the empty tag and those starting with a byte up
// to ' ', then one range for each non-ASCII whitespace character.
var leadingSpaceRanges = func() []tagRange {
	ranges := []tagRange{{"", "!"}}
	for _, r16 := range unicode.White_Space.R16 {
		for r := rune(r16.Lo); r <= rune(r16.Hi); r += rune(r16.Stride) {
			if r >= utf8.RuneSelf {
				ranges = append(ranges, prefixRange(string(r)))
			}
		}
	}
	return ranges
}()

// prefixRange is the range of the tags that start with prefix.
func prefixRange(prefix string) tagRange {
	for i := len(prefix) - 1; i >= 0; i-- {
		if prefix[i] != 0xff {
			return tagRange{prefix, prefix[:i] + string([]byte{prefix[i] + 1})}
		}
	}
	return tagRange{prefix, ""}
}

// artistTagsQuery reads the distinct tags in each range from idx_tracks_artist.
func artistTagsQuery(name string) (string, []any) {
	ranges := leadingSpaceRanges
	if name != "" {
		ranges = append(slices.Clip(ranges), prefixRange(name))
	}
	var sb strings.Builder
	var args []any
	for i, r := range ranges {
		if i > 0 {
			sb.WriteString(" UNION ALL ")
		}
		sb.WriteString("SELECT DISTINCT artist FROM tracks WHERE " + notMissing + " AND artist >= ?")
		args = append(args, r.lo)
		if r.hi != "" {
			sb.WriteString(" AND artist < ?")
			args = append(args, r.hi)
		}
	}
	return sb.String(), args
}

// artistTrackKey is the sort key of a track in an artist's list.
type artistTrackKey struct {
	album, title string
	id           int64
}

// ListArtistTracks returns the tracks of an artist after the cursor, ordered
// by album, title and id. It includes tracks whose tag only starts with the
// artist, such as "A / B", the same way ListArtists counts them.
func (db *DB) ListArtistTracks(artist, after string, limit int) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	if limit < 1 {
		return page, errBadLimit
	}
	var key *artistTrackKey
	if after != "" {
		strs, ints, err := decodeCursor(after, cursorArtistTracks, 2, 1)
		if err != nil {
			return page, err
		}
		key = &artistTrackKey{strs[0], strs[1], ints[0]}
	}
	tags, err := db.artistTags(artist)
	if err != nil {
		return page, err
	}
	if len(tags) == 0 {
		return makePage[models.Track](nil, limit, nil), nil
	}
	query, args := artistTracksQuery(tags, key, limit+1)
	tracks, err := db.queryTracks(query, args...)
	if err != nil {
		return page, err
	}
	return trackPage(tracks, limit, func(t models.Track) string {
		return encodeCursor(cursorArtistTracks, []string{t.Album, t.Title}, t.ID)
	}), nil
}

// artistTracksQuery reads each tag from idx_tracks_artist, which holds a tag's
// tracks in album and title order, and merges the tags in that order, so
// nothing is sorted. A tag that sorts before the cursor is skipped by a seek.
func artistTracksQuery(tags []string, after *artistTrackKey, limit int) (string, []any) {
	var sb strings.Builder
	var args []any
	keyset := ""
	if after != nil {
		keyset = " AND (album, title, id) > (?, ?, ?)"
	}
	addKey := func() {
		if after != nil {
			args = append(args, after.album, after.title, after.id)
		}
	}
	if len(tags) <= maxArtistTagTerms {
		for i, tag := range tags {
			if i > 0 {
				sb.WriteString(" UNION ALL ")
			}
			sb.WriteString("SELECT " + trackColumns + " FROM tracks WHERE " + notMissing + " AND artist = ?" + keyset)
			args = append(args, tag)
			addKey()
		}
	} else {
		sb.WriteString("SELECT " + trackColumns + " FROM tracks WHERE " + notMissing + " AND artist IN (?" + strings.Repeat(", ?", len(tags)-1) + ")" + keyset)
		for _, tag := range tags {
			args = append(args, tag)
		}
		addKey()
	}
	sb.WriteString(" ORDER BY album, title, id LIMIT ?")
	return sb.String(), append(args, limit)
}

// ListAlbumTracks returns the tracks of an album by an artist after the
// cursor, in id order. The album and artist are matched exactly, as tags.
func (db *DB) ListAlbumTracks(album, artist, after string, limit int) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	if limit < 1 {
		return page, errBadLimit
	}
	var afterID int64
	if after != "" {
		_, ints, err := decodeCursor(after, cursorAlbumTracks, 0, 1)
		if err != nil {
			return page, err
		}
		afterID = ints[0]
	}
	query, args := albumTracksQuery(album, artist, afterID, limit+1)
	tracks, err := db.queryTracks(query, args...)
	if err != nil {
		return page, err
	}
	return trackPage(tracks, limit, func(t models.Track) string {
		return encodeCursor(cursorAlbumTracks, nil, t.ID)
	}), nil
}

func albumTracksQuery(album, artist string, afterID int64, limit int) (string, []any) {
	return `SELECT ` + trackColumns + ` FROM tracks WHERE ` + notMissing + ` AND album = ? AND artist = ? AND id > ? ORDER BY id LIMIT ?`,
		[]any{album, artist, afterID, limit}
}

// playlistKey is the sort key of an entry in a playlist. Positions are
// unique within a playlist; the track id only makes the order total.
type playlistKey struct{ position, trackID int64 }

// ListPlaylistTracks returns the tracks of a playlist after the cursor, in
// playlist order. It does not check who may read the playlist, and returns an
// empty page for one that does not exist; use PlaylistAccess first.
func (db *DB) ListPlaylistTracks(playlistID int64, after string, limit int) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	if limit < 1 {
		return page, errBadLimit
	}
	var key *playlistKey
	if after != "" {
		_, ints, err := decodeCursor(after, cursorPlaylistTracks, 0, 2)
		if err != nil {
			return page, err
		}
		key = &playlistKey{ints[0], ints[1]}
	}
	query, args := playlistTracksQuery(playlistID, key, limit+1)
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return page, err
	}
	type entry struct {
		track    models.Track
		position int64
	}
	entries, err := collect(rows, func(rows *sql.Rows) (entry, error) {
		var e entry
		t := &e.track
		err := rows.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.Path, &t.Year, &t.Genre, &t.Duration, &e.position)
		return e, err
	})
	if err != nil {
		return page, err
	}
	tracks := make([]models.Track, len(entries))
	for i, e := range entries {
		tracks[i] = e.track
	}
	return makePage(tracks, limit, func(i int) string {
		return encodeCursor(cursorPlaylistTracks, nil, entries[i].position, entries[i].track.ID)
	}), nil
}

// playlistTracksQuery walks idx_playlist_tracks_position, which holds a
// playlist's entries in position order and already contains the track id, then
// looks each track up by primary key.
func playlistTracksQuery(playlistID int64, after *playlistKey, limit int) (string, []any) {
	args := []any{playlistID}
	where := ""
	if after != nil {
		where = " AND (pt.position, pt.track_id) > (?, ?)"
		args = append(args, after.position, after.trackID)
	}
	return `SELECT t.id, t.title, t.artist, t.album, t.path, t.year, t.genre, t.duration, pt.position
		FROM playlist_tracks pt
		JOIN tracks t ON t.id = pt.track_id
		WHERE pt.playlist_id = ? AND t.` + notMissing + where + `
		ORDER BY pt.position, pt.track_id
		LIMIT ?`, append(args, limit)
}
