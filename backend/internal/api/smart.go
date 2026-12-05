package api

import (
	"cmp"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Smart playlists are playlists that fill themselves from rules and are read
// live. A user's own are rows of the playlists table with their rules saved
// beside them, so they share the id space, the owner, the name rule and the
// delete of ordinary playlists. The built-in ones are not stored: they are the
// rules below, for whoever asks, and they have negative ids so they never meet
// a stored id:
//
//	-1  Recently added   the newest 100 tracks
//	-2  Most played      the 100 tracks the reader played most
//	-3  Never played     tracks the reader never played, newest first
//	-4  Audiobooks       the tracks under the folders an admin set (none until then)
//	-D  the decade D     -1990 is the nineties; only decades the library has
const (
	idRecentlyAdded int64 = -1
	idMostPlayed    int64 = -2
	idNeverPlayed   int64 = -3
	idAudiobooks    int64 = -4

	// builtinLimit is how many tracks Recently added and Most played keep.
	builtinLimit = 100
	// firstDecadeID is the id of the oldest decade a playlist is made for, the
	// year 1000 negated; the ids above it belong to the other built-ins.
	firstDecadeID int64 = -1000
)

// builtin is a built-in smart playlist.
type builtin struct {
	id    int64
	name  string
	rules models.SmartRules
	// folders are the absolute folders the tracks must be under; nil for the
	// playlists that look at the whole library.
	folders []string
	// count is the number of tracks when the list already knows it, else -1.
	count int
}

func maxPlaysNever() *int { n := 0; return &n }

func fixedBuiltin(id int64) (builtin, bool) {
	switch id {
	case idRecentlyAdded:
		return builtin{id: id, name: "Recently added", count: -1,
			rules: models.SmartRules{Order: models.SmartOrderRecentlyAdded, Limit: builtinLimit}}, true
	case idMostPlayed:
		return builtin{id: id, name: "Most played", count: -1,
			rules: models.SmartRules{MinPlays: 1, Order: models.SmartOrderMostPlayed, Limit: builtinLimit}}, true
	case idNeverPlayed:
		return builtin{id: id, name: "Never played", count: -1,
			rules: models.SmartRules{MaxPlays: maxPlaysNever(), Order: models.SmartOrderRecentlyAdded}}, true
	}
	return builtin{}, false
}

func decadeBuiltin(decade, count int) builtin {
	return builtin{id: -int64(decade), name: fmt.Sprintf("%ds", decade), rules: models.SmartRules{Decade: decade}, count: count}
}

// audiobookFolders returns the configured folders as absolute paths in the
// music folder. It is empty until an administrator sets some.
func (a *Router) audiobookFolders() ([]string, error) {
	rel, err := a.store.AudiobookFolders()
	if err != nil {
		return nil, err
	}
	abs := make([]string, len(rel))
	for i, f := range rel {
		abs[i] = filepath.Join(a.musicDir, filepath.FromSlash(f))
	}
	return abs, nil
}

func audiobooksBuiltin(folders []string) builtin {
	return builtin{id: idAudiobooks, name: "Audiobooks", rules: models.SmartRules{Order: models.SmartOrderPath}, folders: folders, count: -1}
}

// builtinByID returns the built-in smart playlist with this id, and false when
// there is none: an id nothing uses, Audiobooks before its folders are set, or
// a decade the library has no track from.
func (a *Router) builtinByID(id int64) (builtin, bool, error) {
	if b, ok := fixedBuiltin(id); ok {
		return b, true, nil
	}
	if id == idAudiobooks {
		folders, err := a.audiobookFolders()
		if err != nil || len(folders) == 0 {
			return builtin{}, false, err
		}
		return audiobooksBuiltin(folders), true, nil
	}
	if id > firstDecadeID || id < -9990 || id%10 != 0 {
		return builtin{}, false, nil
	}
	decades, err := a.store.DecadeCounts()
	if err != nil {
		return builtin{}, false, err
	}
	for _, d := range decades {
		if int64(d.Decade) == -id {
			return decadeBuiltin(d.Decade, d.Count), true, nil
		}
	}
	return builtin{}, false, nil
}

// builtinList returns every built-in smart playlist the server has now, in the
// order they are listed: the fixed ones, Audiobooks once it has folders, then
// the decades of the library, oldest first.
func (a *Router) builtinList() ([]builtin, error) {
	var list []builtin
	for _, id := range []int64{idRecentlyAdded, idMostPlayed, idNeverPlayed} {
		b, _ := fixedBuiltin(id)
		list = append(list, b)
	}
	folders, err := a.audiobookFolders()
	if err != nil {
		return nil, err
	}
	if len(folders) > 0 {
		list = append(list, audiobooksBuiltin(folders))
	}
	decades, err := a.store.DecadeCounts()
	if err != nil {
		return nil, err
	}
	for _, d := range decades {
		list = append(list, decadeBuiltin(d.Decade, d.Count))
	}
	return list, nil
}

// smartQuery is a run of rules for the signed-in user, now.
func (a *Router) smartQuery(r *http.Request, rules models.SmartRules, folders []string) db.SmartQuery {
	return db.SmartQuery{Rules: rules, UserID: principalFrom(r).user.ID, Now: a.now(), Folders: folders}
}

// smartTrackPage writes one page of the tracks of a smart playlist.
func (a *Router) smartTrackPage(w http.ResponseWriter, r *http.Request, rules models.SmartRules, folders []string, after string, limit int) error {
	q := a.smartQuery(r, rules, folders)
	q.After, q.Limit = after, limit
	page, err := a.store.SmartTracks(q)
	if err != nil {
		return pageError(err)
	}
	return a.writeTrackPage(w, r, page)
}

// v1ListPlaylists lists everything the user can open as a playlist: the
// built-in smart playlists first, then their own playlists, ordinary and
// smart, and the shared auto playlists, by name. A smart playlist says so
// (smart), and one that was made by the user carries its rules.
func (a *Router) v1ListPlaylists(w http.ResponseWriter, r *http.Request) error {
	user := principalFrom(r).user.ID
	plain, err := a.store.GetPlaylists(user)
	if err != nil {
		return internalError(err)
	}
	saved, err := a.store.ListSmartPlaylists(user)
	if err != nil {
		return internalError(err)
	}
	built, err := a.builtinList()
	if err != nil {
		return internalError(err)
	}

	items := make([]models.Playlist, 0, len(built)+len(plain)+len(saved))
	for _, b := range built {
		n := b.count
		if n < 0 {
			if n, err = a.store.CountSmartTracks(a.smartQuery(r, b.rules, b.folders)); err != nil {
				return internalError(err)
			}
		}
		items = append(items, models.Playlist{ID: b.id, Name: b.name, TrackCount: n, Smart: true, BuiltIn: true})
	}
	rest := slices.Clone(plain)
	for _, sp := range saved {
		n, err := a.store.CountSmartTracks(a.smartQuery(r, sp.Rules, nil))
		if err != nil {
			return internalError(err)
		}
		rules := sp.Rules
		rest = append(rest, models.Playlist{ID: sp.ID, Name: sp.Name, TrackCount: n, Smart: true, Rules: &rules})
	}
	slices.SortStableFunc(rest, func(x, y models.Playlist) int {
		return cmp.Or(strings.Compare(x.Name, y.Name), cmp.Compare(x.ID, y.ID))
	})
	return writeJSON(w, r, http.StatusOK, singlePage(append(items, rest...)))
}

// rulesError turns a validation error into a 400 that says what is wrong.
func rulesError(err error) error {
	var bad *models.InvalidRulesError
	if errors.As(err, &bad) {
		return badRequest(bad.Message)
	}
	return internalError(err)
}

var errRulesRequired = badRequest("The rules field is required: send an object of rules, which may be empty.")

// writeSmartPlaylist answers with a smart playlist the user owns, as the list
// shows it.
func (a *Router) writeSmartPlaylist(w http.ResponseWriter, r *http.Request, status int, sp db.SmartPlaylist) error {
	n, err := a.store.CountSmartTracks(a.smartQuery(r, sp.Rules, nil))
	if err != nil {
		return internalError(err)
	}
	rules := sp.Rules
	return writeJSON(w, r, status, models.Playlist{ID: sp.ID, Name: sp.Name, TrackCount: n, Smart: true, Rules: &rules})
}

// createSmartPlaylist saves a smart playlist for the user:
// {"name": "...", "rules": {...}}.
func (a *Router) createSmartPlaylist(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Name  string             `json:"name"`
		Rules *models.SmartRules `json:"rules"`
	}
	if err := decodeStrictBody(w, r, &body); err != nil {
		return err
	}
	name := strings.TrimSpace(body.Name)
	if err := models.ValidateSmartName(name); err != nil {
		return rulesError(err)
	}
	if body.Rules == nil {
		return errRulesRequired
	}
	if err := body.Rules.Validate(); err != nil {
		return rulesError(err)
	}
	id, err := a.store.CreateSmartPlaylist(principalFrom(r).user.ID, name, *body.Rules)
	if errors.Is(err, db.ErrPlaylistExists) {
		return errPlaylistExists
	}
	if err != nil {
		return internalError(err)
	}
	return a.writeSmartPlaylist(w, r, http.StatusCreated, db.SmartPlaylist{ID: id, Name: name, Rules: *body.Rules})
}

// updateSmartPlaylist renames a smart playlist of the user's, replaces its
// rules, or both: {"name": "...", "rules": {...}}, each optional.
func (a *Router) updateSmartPlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := playlistPathID(r)
	if err != nil {
		return err
	}
	if id < 0 {
		if err := a.requireBuiltIn(id); err != nil {
			return err
		}
		return errBuiltInSmartPlaylist
	}
	var body struct {
		Name  *string            `json:"name"`
		Rules *models.SmartRules `json:"rules"`
	}
	if err := decodeStrictBody(w, r, &body); err != nil {
		return err
	}
	if body.Name == nil && body.Rules == nil {
		return badRequest("Send a name, rules, or both to change.")
	}
	if body.Name != nil {
		name := strings.TrimSpace(*body.Name)
		if err := models.ValidateSmartName(name); err != nil {
			return rulesError(err)
		}
		body.Name = &name
	}
	if body.Rules != nil {
		if err := body.Rules.Validate(); err != nil {
			return rulesError(err)
		}
	}
	user := principalFrom(r).user.ID
	err = a.store.UpdateSmartPlaylist(id, user, body.Name, body.Rules)
	switch {
	case errors.Is(err, db.ErrPlaylistExists):
		return errPlaylistExists
	case errors.Is(err, sql.ErrNoRows):
		return errSmartPlaylistNotFound
	case err != nil:
		return internalError(err)
	}
	sp, err := a.store.GetSmartPlaylist(id, user)
	if errors.Is(err, sql.ErrNoRows) {
		return errSmartPlaylistNotFound // deleted a moment ago
	}
	if err != nil {
		return internalError(err)
	}
	return a.writeSmartPlaylist(w, r, http.StatusOK, sp)
}

var errSmartPlaylistNotFound = notFound("Smart playlist not found.")

// previewSmartPlaylist counts the tracks a rule set would keep for the user,
// without saving anything: {"rules": {...}} gives {"count": 12}. The editor
// shows it as the rules are changed.
func (a *Router) previewSmartPlaylist(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Rules *models.SmartRules `json:"rules"`
	}
	if err := decodeStrictBody(w, r, &body); err != nil {
		return err
	}
	if body.Rules == nil {
		return errRulesRequired
	}
	if err := body.Rules.Validate(); err != nil {
		return rulesError(err)
	}
	n, err := a.store.CountSmartTracks(a.smartQuery(r, *body.Rules, nil))
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, map[string]int{"count": n})
}

// Limits on the audiobook folder setting.
const (
	maxAudiobookFolders  = 50
	maxAudiobookFolderBy = 255
)

type folderSettings struct {
	Folders []string `json:"folders"`
}

// getAudiobookFolders reports the folders Audiobooks is made from. It is empty
// until an administrator sets some.
func (a *Router) getAudiobookFolders(w http.ResponseWriter, r *http.Request) error {
	folders, err := a.store.AudiobookFolders()
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, folderSettings{Folders: nonNil(folders)})
}

// putAudiobookFolders replaces the folders: {"folders": ["Books/Piranesi"]},
// each a folder inside the music folder. An empty list takes Audiobooks away.
func (a *Router) putAudiobookFolders(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Folders *[]string `json:"folders"`
	}
	if err := decodeStrictBody(w, r, &body); err != nil {
		return err
	}
	if body.Folders == nil {
		return badRequest("The folders field is required: send a list of folder names, which may be empty.")
	}
	folders, err := cleanFolders(*body.Folders)
	if err != nil {
		return err
	}
	if err := a.store.SetAudiobookFolders(folders); err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, folderSettings{Folders: folders})
}

// cleanFolders checks a list of audiobook folders and returns them as clean
// slash-separated paths relative to the music folder, without repeats. A
// folder outside the music folder, or the music folder itself, is refused.
func cleanFolders(in []string) ([]string, error) {
	if len(in) > maxAudiobookFolders {
		return nil, badRequest(fmt.Sprintf("At most %d audiobook folders can be set.", maxAudiobookFolders))
	}
	out := make([]string, 0, len(in))
	for _, raw := range in {
		f := strings.TrimSpace(raw)
		switch {
		case f == "":
			return nil, badRequest("An audiobook folder must not be empty.")
		case !utf8.ValidString(f) || strings.ContainsRune(f, 0):
			return nil, badRequest("An audiobook folder must be valid UTF-8 text without NUL characters.")
		case strings.Contains(f, `\`):
			return nil, badRequest("An audiobook folder is written with forward slashes, such as Books/Piranesi.")
		case strings.HasPrefix(f, "/") || filepath.IsAbs(f):
			return nil, badRequest("An audiobook folder is relative to the music folder, such as Books/Piranesi, not an absolute path.")
		}
		clean := path.Clean(f)
		if clean == "." || clean == ".." || strings.HasPrefix(clean, "../") {
			return nil, badRequest("An audiobook folder must be a folder inside the music folder, not the music folder itself or a path out of it.")
		}
		if len(clean) > maxAudiobookFolderBy {
			return nil, badRequest(fmt.Sprintf("An audiobook folder must be at most %d bytes long.", maxAudiobookFolderBy))
		}
		if !slices.Contains(out, clean) {
			out = append(out, clean)
		}
	}
	return out, nil
}
