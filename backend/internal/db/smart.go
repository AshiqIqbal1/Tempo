package db

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	sqlite3 "modernc.org/sqlite/lib"
)

// Smart playlists. A smart playlist is a set of rules (models.SmartRules) that
// is run against the library each time the playlist is read, so it is always
// current. The rules that look at tags go through the shared track query (see
// Query), so a filter means the same here as in the track list and in search.
// The rules that look at the reader (plays, likes) always use the reader's own
// rows: no query here ever reads another user's plays or playlists.

const cursorSmart = "smart"

// likedSongsName is the playlist whose tracks the "liked" rule keeps. It is the
// one the app's "like this" adds to.
const likedSongsName = "Liked Songs"

// SmartQuery is one run of a set of rules, for one reader, at one time.
type SmartQuery struct {
	Rules  models.SmartRules
	UserID int64 // whose plays and likes the rules read
	Now    time.Time

	// Folders, when it is not nil, keeps only the tracks whose file is under one
	// of these absolute folders. An empty list keeps nothing. The built-in
	// audiobook playlist sets it; saved rules cannot.
	Folders []string

	// After is the Next cursor of the previous page, and Limit (at least 1) is
	// the page size.
	After string
	Limit int
	// Seed makes a random order repeatable. With none, a read from the start
	// picks one, and the cursor of each page carries it so that the pages of one
	// walk make one shuffle.
	Seed uint64
}

// spec turns the tag rules into the shared track query's own description, so
// the same words, accents and years match.
func (q SmartQuery) spec() (*spec, error) {
	r := q.Rules
	return newSpec(Query{
		Artist: r.Artist, Album: r.Album, Genre: r.Genre,
		Year: r.Year, YearMin: r.YearMin, YearMax: r.YearMax, Decade: r.Decade,
		Limit: 1, // the query layer wants a page size; smart playlists page on their own
	})
}

// conditions returns the rules the query layer has no filter for, as one
// " AND (...) AND (...)" string for the end of its SELECT (empty if there are
// none), with their arguments. Every one of them reads rows of q.UserID only.
func (q SmartQuery) conditions() (string, []any) {
	r := q.Rules
	var sb strings.Builder
	var args []any
	add := func(cond string, a ...any) {
		sb.WriteString(" AND (" + cond + ")")
		args = append(args, a...)
	}
	days := func(n int) int64 { return q.Now.Add(-time.Duration(n) * 24 * time.Hour).Unix() }

	// "Up to a year" means a track that has a year: the unknown year is stored
	// as 0 and is not before 1993.
	if r.YearMax > 0 {
		add("t.year > 0")
	}
	if q.Folders != nil {
		if len(q.Folders) == 0 {
			add("0")
		} else {
			var parts []string
			var fargs []any
			for _, f := range q.Folders {
				rng := prefixRange(strings.TrimRight(f, string(filepath.Separator)) + string(filepath.Separator))
				if rng.hi == "" {
					parts = append(parts, "t.path >= ?")
					fargs = append(fargs, rng.lo)
				} else {
					parts = append(parts, "(t.path >= ? AND t.path < ?)")
					fargs = append(fargs, rng.lo, rng.hi)
				}
			}
			add(strings.Join(parts, " OR "), fargs...)
		}
	}
	if r.AddedWithinDays > 0 {
		add("t.added_at >= ?", days(r.AddedWithinDays))
	}
	if r.PlayedWithinDays > 0 {
		add("t.id IN (SELECT track_id FROM play_events WHERE user_id = ? AND started_at >= ?)", q.UserID, days(r.PlayedWithinDays))
	}
	if r.MinPlays > 0 {
		add("t.id IN (SELECT track_id FROM play_events WHERE user_id = ? GROUP BY track_id HAVING COUNT(*) >= ?)", q.UserID, r.MinPlays)
	}
	if r.MaxPlays != nil {
		// At most N is not more than N. A track never played is in no row at all.
		if *r.MaxPlays == 0 {
			add("t.id NOT IN (SELECT track_id FROM play_events WHERE user_id = ?)", q.UserID)
		} else {
			add("t.id NOT IN (SELECT track_id FROM play_events WHERE user_id = ? GROUP BY track_id HAVING COUNT(*) > ?)", q.UserID, *r.MaxPlays)
		}
	}
	if r.Liked {
		add(`t.id IN (SELECT pt.track_id FROM playlist_tracks pt JOIN playlists l ON l.id = pt.playlist_id
			WHERE l.owner_id = ? AND l.kind = 'user' AND l.name = ? COLLATE NOCASE)`, q.UserID, likedSongsName)
	}
	return sb.String(), args
}

// orderBy returns the ORDER BY of a rule set, without the keyword. A random
// order is made after the query, from the ids in track order.
func (q SmartQuery) orderBy() (string, []any) {
	switch q.Rules.Order {
	case models.SmartOrderRecentlyAdded:
		return "t.added_at DESC, t.id DESC", nil
	case models.SmartOrderMostPlayed:
		return `(SELECT COUNT(*) FROM play_events p WHERE p.user_id = ? AND p.track_id = t.id) DESC,
			(SELECT MAX(p.started_at) FROM play_events p WHERE p.user_id = ? AND p.track_id = t.id) DESC, t.id`,
			[]any{q.UserID, q.UserID}
	case models.SmartOrderPath:
		return "t.path, t.id", nil
	}
	return "t.id", nil
}

// SmartTracks returns one page of the tracks the rules keep, for the reader, in
// the order of the rules, and never one whose file is missing. It returns
// ErrInvalidCursor for a cursor that a smart playlist did not make, and
// ErrInvalidQuery for rule text it cannot search.
//
// Most orders (the play counts, the shuffle) are not a column that a keyset
// could seek to, and the list is evaluated again on each page, so the cursor
// holds a position in the list rather than the last key. A track added or
// played between two pages can move the rest of the list by one place.
func (db *DB) SmartTracks(q SmartQuery) (models.Page[models.Track], error) {
	var page models.Page[models.Track]
	if q.Limit < 1 {
		return page, errBadLimit
	}
	offset, seed := 0, q.Seed
	if q.After != "" {
		_, ints, err := decodeCursor(q.After, cursorSmart, 0, 2)
		if err != nil {
			return page, err
		}
		if ints[0] < 0 {
			return page, ErrInvalidCursor
		}
		offset, seed = int(min(ints[0], 1<<40)), uint64(ints[1])
	}
	random := q.Rules.Order == models.SmartOrderRandom
	if random && q.After == "" && seed == 0 {
		seed = rand.Uint64()
	}
	sp, err := q.spec()
	if err != nil {
		return page, err
	}

	// The rules' limit cuts the whole list, so a page asks for no more than is left.
	want := q.Limit + 1
	if cut := q.Rules.Limit; cut > 0 {
		want = min(want, cut-offset)
	}
	var ids []int64
	if want > 0 {
		if random {
			ids, err = db.shuffledSmartIDs(q, sp, seed, offset, want)
		} else {
			ids, err = db.smartIDs(q, sp, offset, want)
		}
		if err != nil {
			return page, err
		}
	}

	byID, err := db.tracksByID(ids)
	if err != nil {
		return page, err
	}
	tracks := make([]models.Track, 0, len(ids))
	for _, id := range ids {
		if t, ok := byID[id]; ok { // a track gone since the query is skipped
			tracks = append(tracks, t)
		}
	}
	return makePage(tracks, q.Limit, func(i int) string {
		return encodeCursor(cursorSmart, nil, int64(offset+i+1), int64(seed))
	}), nil
}

// smartIDs reads the ids of limit tracks from offset on, in the rules' order.
func (db *DB) smartIDs(q SmartQuery, sp *spec, offset, limit int) ([]int64, error) {
	conds, args := q.conditions()
	order, orderArgs := q.orderBy()
	query, qargs := sp.selectSQL("t.id", false, conds+" ORDER BY "+order+" LIMIT ? OFFSET ?",
		append(append(args, orderArgs...), limit, offset)...)
	return db.queryIDs(query, qargs...)
}

// shuffledSmartIDs shuffles every id the rules keep with the seed, cuts the
// list at the rules' limit, and returns limit ids from offset on. The same
// seed over the same tracks is the same shuffle.
func (db *DB) shuffledSmartIDs(q SmartQuery, sp *spec, seed uint64, offset, limit int) ([]int64, error) {
	conds, args := q.conditions()
	query, qargs := sp.selectSQL("t.id", false, conds+" ORDER BY t.id", args...)
	ids, err := db.queryIDs(query, qargs...)
	if err != nil {
		return nil, err
	}
	rng := rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15))
	rng.Shuffle(len(ids), func(i, j int) { ids[i], ids[j] = ids[j], ids[i] })
	if cut := q.Rules.Limit; cut > 0 && len(ids) > cut {
		ids = ids[:cut]
	}
	ids = ids[min(offset, len(ids)):]
	return ids[:min(len(ids), limit)], nil
}

func (db *DB) queryIDs(query string, args ...any) ([]int64, error) {
	rows, err := db.read.Query(query, args...)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (int64, error) {
		var id int64
		return id, r.Scan(&id)
	})
}

// CountSmartTracks returns how many tracks the rules keep, after the limit.
func (db *DB) CountSmartTracks(q SmartQuery) (int, error) {
	sp, err := q.spec()
	if err != nil {
		return 0, err
	}
	conds, args := q.conditions()
	query, qargs := sp.selectSQL("COUNT(*)", false, conds, args...)
	var n int
	if err := db.read.QueryRow(query, qargs...).Scan(&n); err != nil {
		return 0, err
	}
	if cut := q.Rules.Limit; cut > 0 {
		n = min(n, cut)
	}
	return n, nil
}

// DecadeCount is a decade (1990 for the nineties) and how many tracks it has.
type DecadeCount struct{ Decade, Count int }

// DecadeCounts lists the decades the library has tracks from, oldest first,
// with their track counts. A track with no year, one whose year is not a four
// digit year, and one whose file is missing are not counted.
func (db *DB) DecadeCounts() ([]DecadeCount, error) {
	rows, err := db.read.Query(`
		SELECT (year / 10) * 10, COUNT(*) FROM tracks
		WHERE ` + notMissing + ` AND year BETWEEN 1000 AND 9999
		GROUP BY 1 ORDER BY 1`)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(r *sql.Rows) (DecadeCount, error) {
		var d DecadeCount
		return d, r.Scan(&d.Decade, &d.Count)
	})
}

// SmartPlaylist is a smart playlist a user saved.
type SmartPlaylist struct {
	ID    int64
	Name  string
	Rules models.SmartRules
}

func decodeRules(raw string) (models.SmartRules, error) {
	var r models.SmartRules
	if err := json.Unmarshal([]byte(raw), &r); err != nil {
		return r, fmt.Errorf("stored smart playlist rules: %w", err)
	}
	return r, nil
}

func scanSmartPlaylist(r *sql.Rows) (SmartPlaylist, error) {
	var p SmartPlaylist
	var raw string
	if err := r.Scan(&p.ID, &p.Name, &raw); err != nil {
		return p, err
	}
	rules, err := decodeRules(raw)
	p.Rules = rules
	return p, err
}

// CreateSmartPlaylist saves a smart playlist for a user and returns its id. It
// is a playlist like any other for naming: it returns ErrPlaylistExists if the
// user already has a playlist, smart or not, with that exact name. The caller
// validates the name and the rules.
func (db *DB) CreateSmartPlaylist(ownerID int64, name string, rules models.SmartRules) (int64, error) {
	raw, err := json.Marshal(rules)
	if err != nil {
		return 0, err
	}
	var id int64
	err = db.inTx(func(tx *sql.Tx) error {
		if err := tx.QueryRow("INSERT INTO playlists (name, owner_id) VALUES (?, ?) RETURNING id", name, ownerID).Scan(&id); err != nil {
			return err
		}
		_, err := tx.Exec("INSERT INTO smart_playlists (playlist_id, rules) VALUES (?, ?)", id, string(raw))
		return err
	})
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_UNIQUE {
		return 0, ErrPlaylistExists
	}
	if err != nil {
		return 0, err
	}
	return id, nil
}

// UpdateSmartPlaylist renames a smart playlist (name is not nil), replaces its
// rules (rules is not nil), or both, in one transaction. It returns
// sql.ErrNoRows when the playlist does not exist, is not a smart playlist, or
// belongs to another user, and ErrPlaylistExists when the new name is taken.
func (db *DB) UpdateSmartPlaylist(id, ownerID int64, name *string, rules *models.SmartRules) error {
	var raw []byte
	if rules != nil {
		var err error
		if raw, err = json.Marshal(*rules); err != nil {
			return err
		}
	}
	err := db.inTx(func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRow(`
			SELECT 1 FROM playlists p JOIN smart_playlists s ON s.playlist_id = p.id
			WHERE p.id = ? AND p.owner_id = ?`, id, ownerID).Scan(&one); err != nil {
			return err
		}
		if name != nil {
			if _, err := tx.Exec("UPDATE playlists SET name = ? WHERE id = ?", *name, id); err != nil {
				return err
			}
		}
		if rules != nil {
			if _, err := tx.Exec("UPDATE smart_playlists SET rules = ? WHERE playlist_id = ?", string(raw), id); err != nil {
				return err
			}
		}
		return nil
	})
	if sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_UNIQUE {
		return ErrPlaylistExists
	}
	return err
}

// GetSmartPlaylist returns one smart playlist of a user. It returns
// sql.ErrNoRows for a playlist that does not exist, is not smart, or is
// another user's.
func (db *DB) GetSmartPlaylist(id, userID int64) (SmartPlaylist, error) {
	rows, err := db.read.Query(`
		SELECT p.id, p.name, s.rules FROM playlists p JOIN smart_playlists s ON s.playlist_id = p.id
		WHERE p.id = ? AND p.owner_id = ?`, id, userID)
	if err != nil {
		return SmartPlaylist{}, err
	}
	found, err := collect(rows, scanSmartPlaylist)
	if err != nil {
		return SmartPlaylist{}, err
	}
	if len(found) == 0 {
		return SmartPlaylist{}, sql.ErrNoRows
	}
	return found[0], nil
}

// ListSmartPlaylists returns the smart playlists a user saved, in name order.
// It never returns another user's.
func (db *DB) ListSmartPlaylists(userID int64) ([]SmartPlaylist, error) {
	rows, err := db.read.Query(`
		SELECT p.id, p.name, s.rules FROM playlists p JOIN smart_playlists s ON s.playlist_id = p.id
		WHERE p.owner_id = ? ORDER BY p.name, p.id`, userID)
	if err != nil {
		return nil, err
	}
	return collect(rows, scanSmartPlaylist)
}

// PlaylistRules returns the rules of a playlist, or nil when it is an ordinary
// playlist or does not exist. It does not check who may read the playlist; use
// PlaylistAccess first.
func (db *DB) PlaylistRules(id int64) (*models.SmartRules, error) {
	var raw string
	err := db.read.QueryRow("SELECT rules FROM smart_playlists WHERE playlist_id = ?", id).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	rules, err := decodeRules(raw)
	if err != nil {
		return nil, err
	}
	return &rules, nil
}

const settingAudiobookFolders = "audiobook_folders"

// AudiobookFolders returns the folders, relative to the music folder, that hold
// audiobooks. It is empty until an administrator sets some: nothing is assumed.
func (db *DB) AudiobookFolders() ([]string, error) {
	var raw string
	err := db.read.QueryRow("SELECT value FROM settings WHERE key = ?", settingAudiobookFolders).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return []string{}, nil
	}
	if err != nil {
		return nil, err
	}
	var folders []string
	if err := json.Unmarshal([]byte(raw), &folders); err != nil {
		return nil, fmt.Errorf("stored audiobook folders: %w", err)
	}
	return slices.Clip(append([]string{}, folders...)), nil
}

// SetAudiobookFolders replaces the audiobook folders. The caller has checked
// that each one is a clean path relative to the music folder.
func (db *DB) SetAudiobookFolders(folders []string) error {
	if folders == nil {
		folders = []string{}
	}
	raw, err := json.Marshal(folders)
	if err != nil {
		return err
	}
	_, err = db.write.Exec(`
		INSERT INTO settings (key, value) VALUES (?, ?)
		ON CONFLICT (key) DO UPDATE SET value = excluded.value`, settingAudiobookFolders, string(raw))
	return err
}
