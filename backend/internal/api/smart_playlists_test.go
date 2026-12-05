package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const (
	playlistsV1   = apiV1 + "/playlists"
	smartV1       = apiV1 + "/smart-playlists"
	folderSetting = apiV1 + "/settings/audiobook-folders"
)

// smartEnv is a library of seven tracks, with alice and bob signed in next to
// the admin. All times are relative to the test clock.
type smartEnv struct {
	*testEnv
	alice, bob         models.User
	aliceAuth, bobAuth []string
	ids                map[string]int64
}

func (s *smartEnv) daysAgo(n int) time.Time { return s.clock.Now().AddDate(0, 0, -n) }

func (s *smartEnv) track(key, title, artist, genre string, year int, rel string, added int) {
	s.t.Helper()
	id, _, err := s.store.InsertTrack(db.NewTrack{
		Track: models.Track{
			Title: title, Artist: artist, Album: "Album " + key, Genre: genre, Year: year, Duration: 100,
			Path: filepath.Join(s.musicDir, filepath.FromSlash(rel)),
		},
		AddedAt: s.daysAgo(added),
	})
	if err != nil {
		s.t.Fatalf("insert %s: %v", key, err)
	}
	s.ids[key] = id
}

func (s *smartEnv) play(user models.User, key string, daysBack int) {
	s.t.Helper()
	_, err := s.store.RecordPlay(db.NewPlay{
		UserID: user.ID, TrackID: s.ids[key], StartedAt: s.clock.Now().Add(-time.Duration(daysBack)*24*time.Hour - time.Minute), PlayedMs: 60000,
	})
	if err != nil {
		s.t.Fatalf("play %s: %v", key, err)
	}
}

func newSmartEnv(t *testing.T) *smartEnv {
	t.Helper()
	e, alice, bob, aliceAuth, bobAuth := twoUsers(t)
	s := &smartEnv{testEnv: e, alice: alice, bob: bob, aliceAuth: aliceAuth, bobAuth: bobAuth, ids: map[string]int64{}}
	s.track("creep", "Creep", "Radiohead", "Rock", 1993, "Music/Radiohead/creep.mp3", 40)
	s.track("karma", "Karma Police", "Radiohead", "Rock", 1997, "Music/Radiohead/karma.mp3", 10)
	s.track("lights", "Blinding Lights", "The Weeknd", "Pop", 2020, "Music/Weeknd/lights.mp3", 2)
	s.track("halo", "Halo", "Beyoncé", "Pop", 2008, "Music/Beyonce/halo.mp3", 3)
	s.track("ch1", "Piranesi 1", "Susanna Clarke", "Audiobook", 2020, "Books/Piranesi/01.mp3", 20)
	s.track("ch2", "Piranesi 2", "Susanna Clarke", "Audiobook", 2020, "Books/Piranesi/02.mp3", 20)
	s.track("other", "Other Book", "Someone", "Audiobook", 2020, "Books/Other/01.mp3", 20)
	return s
}

func (s *smartEnv) want(keys ...string) []int64 {
	out := make([]int64, len(keys))
	for i, k := range keys {
		out[i] = s.ids[k]
	}
	return out
}

// listPlaylists reads GET /api/v1/playlists.
func (s *smartEnv) listPlaylists(auth []string) []models.Playlist {
	s.t.Helper()
	rec := s.get(playlistsV1, auth...)
	if rec.Code != http.StatusOK {
		s.t.Fatalf("GET %s: %d %s", playlistsV1, rec.Code, rec.Body.String())
	}
	var page models.Page[models.Playlist]
	if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
		s.t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	if page.Next != nil {
		s.t.Errorf("the playlist list has a next page %q", *page.Next)
	}
	return page.Items
}

func (s *smartEnv) playlistByName(auth []string, name string) (models.Playlist, bool) {
	s.t.Helper()
	for _, p := range s.listPlaylists(auth) {
		if p.Name == name {
			return p, true
		}
	}
	return models.Playlist{}, false
}

// page reads one page of a playlist's tracks.
func (s *smartEnv) page(id int64, query string, auth []string) (models.Page[models.Track], *httptest.ResponseRecorder) {
	s.t.Helper()
	target := fmt.Sprintf("%s/%d/tracks", playlistsV1, id)
	if query != "" {
		target += "?" + query
	}
	rec := s.get(target, auth...)
	var page models.Page[models.Track]
	if rec.Code == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
			s.t.Fatalf("decode %q: %v", rec.Body.String(), err)
		}
	}
	return page, rec
}

// tracks reads every page of a playlist, as ids in order.
func (s *smartEnv) tracks(id int64, auth []string) []int64 {
	s.t.Helper()
	var out []int64
	query := "limit=3"
	for range 100 {
		page, rec := s.page(id, query, auth)
		if rec.Code != http.StatusOK {
			s.t.Fatalf("GET tracks of %d: %d %s", id, rec.Code, rec.Body.String())
		}
		for _, tr := range page.Items {
			out = append(out, tr.ID)
		}
		if page.Next == nil {
			return out
		}
		query = "limit=3&after=" + *page.Next
	}
	s.t.Fatal("paging does not end")
	return nil
}

func (s *smartEnv) create(body string, auth []string) *httptest.ResponseRecorder {
	s.t.Helper()
	return s.sendJSON(http.MethodPost, smartV1, body, auth...)
}

// createOK creates a smart playlist and returns its id.
func (s *smartEnv) createOK(name, rules string, auth []string) int64 {
	s.t.Helper()
	rec := s.create(fmt.Sprintf(`{"name":%q,"rules":%s}`, name, rules), auth)
	if rec.Code != http.StatusCreated {
		s.t.Fatalf("create %q: %d %s", name, rec.Code, rec.Body.String())
	}
	var p models.Playlist
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil || p.ID <= 0 {
		s.t.Fatalf("create %q: body %s, %v", name, rec.Body.String(), err)
	}
	return p.ID
}

// decodePlaylist reads a playlist from a response body into a fresh value.
func decodePlaylist(t *testing.T, rec *httptest.ResponseRecorder) models.Playlist {
	t.Helper()
	var p models.Playlist
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return p
}

func names(ps []models.Playlist) []string {
	out := make([]string, len(ps))
	for i, p := range ps {
		out[i] = p.Name
	}
	return out
}

// Criterion: the list marks smart playlists so the app can badge them. Every
// user has the built-in ones; ordinary playlists stay as they were.
func TestPlaylistListMarksTheBuiltInSmartPlaylists(t *testing.T) {
	s := newSmartEnv(t)
	own := s.addPlaylist("Gym", s.ids["creep"])
	if _, err := s.store.CreatePlaylist(s.alice.ID, "Walk"); err != nil {
		t.Fatal(err)
	}
	got := s.listPlaylists(s.aliceAuth)
	wantNames := []string{"Recently added", "Most played", "Never played", "1990s", "2000s", "2020s", "Walk"}
	if !slices.Equal(names(got), wantNames) {
		t.Fatalf("playlists = %v, want %v", names(got), wantNames)
	}
	wantIDs := []int64{idRecentlyAdded, idMostPlayed, idNeverPlayed, -1990, -2000, -2020}
	wantCounts := []int{7, 0, 7, 2, 1, 4}
	for i := range wantIDs {
		p := got[i]
		if p.ID != wantIDs[i] || p.TrackCount != wantCounts[i] || !p.Smart || !p.BuiltIn || p.Rules != nil {
			t.Errorf("playlist %d = %+v, want id %d, %d tracks, smart and built in", i, p, wantIDs[i], wantCounts[i])
		}
	}
	if walk := got[6]; walk.Smart || walk.BuiltIn || walk.Rules != nil {
		t.Errorf("an ordinary playlist = %+v", walk)
	}
	for _, p := range got {
		if p.ID == own {
			t.Errorf("another user's playlist %d is listed", own)
		}
	}

	// On the wire an ordinary playlist has no smart key at all, and a smart one says so.
	rec := s.get(playlistsV1, s.aliceAuth...)
	var raw struct {
		Items []map[string]any `json:"items"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if _, has := raw.Items[6]["smart"]; has {
		t.Errorf("an ordinary playlist carries a smart key: %v", raw.Items[6])
	}
	if raw.Items[0]["smart"] != true || raw.Items[0]["builtin"] != true {
		t.Errorf("a built-in playlist is not marked: %v", raw.Items[0])
	}
}

// Criterion: the built-ins exist for every user, even with no library: the
// decades are the ones found in it, and Audiobooks waits for its folders.
func TestBuiltInSmartPlaylistsOfAnEmptyLibrary(t *testing.T) {
	e, _, _, aliceAuth, _ := twoUsers(t)
	s := &smartEnv{testEnv: e, aliceAuth: aliceAuth}
	got := s.listPlaylists(aliceAuth)
	if want := []string{"Recently added", "Most played", "Never played"}; !slices.Equal(names(got), want) {
		t.Fatalf("playlists = %v, want %v", names(got), want)
	}
	for _, p := range got {
		if p.TrackCount != 0 || !p.Smart || !p.BuiltIn {
			t.Errorf("%+v", p)
		}
		page, rec := s.page(p.ID, "", aliceAuth)
		if rec.Code != http.StatusOK || page.Items == nil || len(page.Items) != 0 || page.Next != nil {
			t.Errorf("tracks of %q: %d %s", p.Name, rec.Code, rec.Body.String())
		}
	}
}

// Criterion: a decade appears when the library has a track from it, and goes
// when the last one does; a track with no year starts none.
func TestDecadesFollowTheLibrary(t *testing.T) {
	s := newSmartEnv(t)
	s.track("odd", "No Year", "X", "", 0, "Music/x.mp3", 1)
	for _, name := range []string{"1990s", "2000s", "2020s"} {
		if _, ok := s.playlistByName(s.aliceAuth, name); !ok {
			t.Errorf("no %s playlist", name)
		}
	}
	if _, ok := s.playlistByName(s.aliceAuth, "0s"); ok {
		t.Error("a track with no year made a decade")
	}
	// The only 2000s track goes missing: the decade goes with it.
	if err := s.store.MarkMissing(t.Context(), []int64{s.ids["halo"]}, s.clock.Now()); err != nil {
		t.Fatal(err)
	}
	if _, ok := s.playlistByName(s.aliceAuth, "2000s"); ok {
		t.Error("a decade with only a missing track is still listed")
	}
	if _, rec := s.page(-2000, "", s.aliceAuth); rec.Code != http.StatusNotFound {
		t.Errorf("tracks of that decade: %d, want 404", rec.Code)
	}
}

// Criterion: each built-in lists what it says, and the decade playlists are
// the tracks of that decade.
func TestBuiltInSmartPlaylistTracks(t *testing.T) {
	s := newSmartEnv(t)
	s.play(s.alice, "creep", 2)
	s.play(s.alice, "creep", 30)
	s.play(s.alice, "karma", 5)
	s.play(s.alice, "halo", 1)
	s.play(s.alice, "halo", 3)
	s.play(s.alice, "halo", 4)

	for _, tt := range []struct {
		name string
		id   int64
		want []string
	}{
		{"recently added", idRecentlyAdded, []string{"lights", "halo", "karma", "other", "ch2", "ch1", "creep"}},
		{"most played, only what was played", idMostPlayed, []string{"halo", "creep", "karma"}},
		{"never played, newest first", idNeverPlayed, []string{"lights", "other", "ch2", "ch1"}},
		{"the nineties", -1990, []string{"creep", "karma"}},
		{"the 2000s", -2000, []string{"halo"}},
		{"the 2020s", -2020, []string{"lights", "ch1", "ch2", "other"}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if got := s.tracks(tt.id, s.aliceAuth); !slices.Equal(got, s.want(tt.want...)) {
				t.Errorf("tracks = %v, want %v", got, s.want(tt.want...))
			}
			if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), tt.id); p.TrackCount != len(tt.want) {
				t.Errorf("track_count = %d, want %d", p.TrackCount, len(tt.want))
			}
		})
	}
}

func playlistWithID(t *testing.T, ps []models.Playlist, id int64) models.Playlist {
	t.Helper()
	for _, p := range ps {
		if p.ID == id {
			return p
		}
	}
	t.Fatalf("no playlist %d in %v", id, names(ps))
	return models.Playlist{}
}

// The newest 100 and the 100 most played are all those lists keep.
func TestRecentlyAddedAndMostPlayedKeepOneHundred(t *testing.T) {
	s := newSmartEnv(t)
	for i := range 110 {
		s.track(fmt.Sprintf("bulk%d", i), fmt.Sprintf("Bulk %d", i), "Bulk", "", 1980, fmt.Sprintf("Music/bulk/%d.mp3", i), 60)
		s.play(s.alice, fmt.Sprintf("bulk%d", i), 1)
	}
	for _, id := range []int64{idRecentlyAdded, idMostPlayed} {
		if got := len(s.tracks(id, s.aliceAuth)); got != 100 {
			t.Errorf("playlist %d lists %d tracks, want 100", id, got)
		}
		if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), id); p.TrackCount != 100 {
			t.Errorf("playlist %d counts %d, want 100", id, p.TrackCount)
		}
	}
}

// Criterion: one user never sees or evaluates another user's plays: the same
// built-in is a different list for each.
func TestBuiltInSmartPlaylistsAreEvaluatedPerUser(t *testing.T) {
	s := newSmartEnv(t)
	s.play(s.alice, "creep", 1)
	s.play(s.bob, "lights", 1)
	s.play(s.bob, "lights", 2)
	if got := s.tracks(idMostPlayed, s.aliceAuth); !slices.Equal(got, s.want("creep")) {
		t.Errorf("alice's most played = %v", got)
	}
	if got := s.tracks(idMostPlayed, s.bobAuth); !slices.Equal(got, s.want("lights")) {
		t.Errorf("bob's most played = %v", got)
	}
	if got := s.tracks(idMostPlayed, bearer(s.adminToken)); len(got) != 0 {
		t.Errorf("the admin's most played = %v, want none: an admin is a user too", got)
	}
	if got := s.tracks(idNeverPlayed, s.aliceAuth); slices.Contains(got, s.ids["creep"]) || !slices.Contains(got, s.ids["lights"]) {
		t.Errorf("alice's never played = %v", got)
	}
	if got := s.tracks(idNeverPlayed, s.bobAuth); !slices.Contains(got, s.ids["creep"]) || slices.Contains(got, s.ids["lights"]) {
		t.Errorf("bob's never played = %v", got)
	}
	if p := playlistWithID(t, s.listPlaylists(s.bobAuth), idMostPlayed); p.TrackCount != 1 {
		t.Errorf("bob's count = %d", p.TrackCount)
	}
}

// Criterion: the built-ins are present and protected: nobody renames, edits or
// deletes one, and nobody edits its tracks, an admin included.
func TestBuiltInSmartPlaylistsAreProtected(t *testing.T) {
	s := newSmartEnv(t)
	for _, id := range []int64{idRecentlyAdded, idMostPlayed, idNeverPlayed, -1990} {
		for who, auth := range map[string][]string{"user": s.aliceAuth, "admin": bearer(s.adminToken)} {
			label := fmt.Sprintf("%s, playlist %d", who, id)
			assertError(t, s.sendJSON(http.MethodPatch, fmt.Sprintf("%s/%d", smartV1, id), `{"name":"Mine"}`, auth...),
				http.StatusForbidden, "smart_playlist_built_in")
			assertError(t, s.sendJSON(http.MethodPatch, fmt.Sprintf("%s/%d", smartV1, id), `{"rules":{"artist":"x"}}`, auth...),
				http.StatusForbidden, "smart_playlist_built_in")
			for _, prefix := range []string{"", apiV1} {
				rec := s.do(http.MethodDelete, fmt.Sprintf("%s/playlists/%d", prefix, id), nil, auth...)
				if rec.Code != http.StatusForbidden {
					t.Errorf("%s: DELETE %s/playlists: %d %s", label, prefix, rec.Code, rec.Body.String())
				}
				assertError(t, rec, http.StatusForbidden, "smart_playlist_built_in")
				assertError(t, s.sendJSON(http.MethodPost, fmt.Sprintf("%s/playlists/%d/tracks", prefix, id),
					fmt.Sprintf(`{"track_id":%d}`, s.ids["creep"]), auth...), http.StatusForbidden, "smart_playlist_read_only")
				assertError(t, s.do(http.MethodDelete, fmt.Sprintf("%s/playlists/%d/tracks/%d", prefix, id, s.ids["creep"]), nil, auth...),
					http.StatusForbidden, "smart_playlist_read_only")
			}
		}
	}
	// Everything is still there.
	if got := names(s.listPlaylists(s.aliceAuth)); !slices.Contains(got, "Recently added") || !slices.Contains(got, "1990s") {
		t.Errorf("playlists after the refusals = %v", got)
	}
	// Ids that are not built-ins are not found, and zero is not an id.
	for _, id := range []int64{-7, -999, -1960, -99999} {
		if _, rec := s.page(id, "", s.aliceAuth); rec.Code != http.StatusNotFound {
			t.Errorf("tracks of %d: %d, want 404", id, rec.Code)
		}
	}
	assertError(t, s.get(playlistsV1+"/0/tracks", s.aliceAuth...), http.StatusBadRequest, "bad_request")
	assertError(t, s.get(playlistsV1+"/x/tracks", s.aliceAuth...), http.StatusBadRequest, "bad_request")
}

// Criterion: the audiobook folders are an admin setting. They are empty until
// set, nothing is invented, and Audiobooks lists only what is under them.
func TestAudiobooksFollowTheConfiguredFolders(t *testing.T) {
	s := newSmartEnv(t)
	admin := bearer(s.adminToken)

	rec := s.get(folderSetting, admin...)
	if rec.Code != http.StatusOK || strings.TrimSpace(rec.Body.String()) != `{"folders":[]}` {
		t.Fatalf("the default setting = %d %s, want an empty list", rec.Code, rec.Body.String())
	}
	if _, ok := s.playlistByName(s.aliceAuth, "Audiobooks"); ok {
		t.Error("an Audiobooks playlist exists before any folder is set")
	}
	if _, rec := s.page(idAudiobooks, "", s.aliceAuth); rec.Code != http.StatusNotFound {
		t.Errorf("tracks of Audiobooks with no folders: %d, want 404", rec.Code)
	}

	rec = s.sendJSON(http.MethodPut, folderSetting, `{"folders":["Books/Piranesi", " ./Books//Piranesi/ ", "Other Books"]}`, admin...)
	if rec.Code != http.StatusOK || strings.TrimSpace(rec.Body.String()) != `{"folders":["Books/Piranesi","Other Books"]}` {
		t.Fatalf("PUT = %d %s, want the folders cleaned and deduplicated", rec.Code, rec.Body.String())
	}
	if rec := s.get(folderSetting, admin...); strings.TrimSpace(rec.Body.String()) != `{"folders":["Books/Piranesi","Other Books"]}` {
		t.Errorf("GET after PUT = %s", rec.Body.String())
	}

	books, ok := s.playlistByName(s.aliceAuth, "Audiobooks")
	if !ok || books.ID != idAudiobooks || !books.Smart || !books.BuiltIn || books.TrackCount != 2 {
		t.Fatalf("Audiobooks = %+v, %v", books, ok)
	}
	// Everyone sees it, and it holds the chapters in path order, nothing else.
	for _, auth := range [][]string{s.aliceAuth, s.bobAuth} {
		if got := s.tracks(idAudiobooks, auth); !slices.Equal(got, s.want("ch1", "ch2")) {
			t.Errorf("Audiobooks = %v, want the two chapters of Piranesi", got)
		}
	}
	// It is protected like the other built-ins.
	assertError(t, s.sendJSON(http.MethodPatch, fmt.Sprintf("%s/%d", smartV1, idAudiobooks), `{"name":"x"}`, admin...),
		http.StatusForbidden, "smart_playlist_built_in")
	assertError(t, s.do(http.MethodDelete, fmt.Sprintf("%s/%d", playlistsV1, idAudiobooks), nil, admin...),
		http.StatusForbidden, "smart_playlist_built_in")

	// A folder added later brings its books in; clearing the list takes the playlist away.
	rec = s.sendJSON(http.MethodPut, folderSetting, `{"folders":["Books"]}`, admin...)
	if rec.Code != http.StatusOK {
		t.Fatal(rec.Body.String())
	}
	if got := s.tracks(idAudiobooks, s.aliceAuth); len(got) != 3 {
		t.Errorf("Audiobooks over the whole Books folder = %v", got)
	}
	rec = s.sendJSON(http.MethodPut, folderSetting, `{"folders":[]}`, admin...)
	if rec.Code != http.StatusOK || strings.TrimSpace(rec.Body.String()) != `{"folders":[]}` {
		t.Fatalf("clearing: %d %s", rec.Code, rec.Body.String())
	}
	if _, ok := s.playlistByName(s.aliceAuth, "Audiobooks"); ok {
		t.Error("Audiobooks is still listed with no folders")
	}
}

// A folder name is matched as a folder: one that starts like another folder
// does not come in with it.
func TestAudiobookFoldersMatchWholeFolders(t *testing.T) {
	s := newSmartEnv(t)
	s.track("pir", "Pir", "X", "", 2020, "Books/PiranesiExtra/01.mp3", 1)
	rec := s.sendJSON(http.MethodPut, folderSetting, `{"folders":["Books/Piranesi"]}`, bearer(s.adminToken)...)
	if rec.Code != http.StatusOK {
		t.Fatal(rec.Body.String())
	}
	if got := s.tracks(idAudiobooks, s.aliceAuth); !slices.Equal(got, s.want("ch1", "ch2")) {
		t.Errorf("Audiobooks = %v", got)
	}
}

// Criterion: only an admin reads or sets the folders, and a bad value is
// refused with a message and changes nothing.
func TestAudiobookFolderSettingNeedsAnAdminAndAValidValue(t *testing.T) {
	s := newSmartEnv(t)
	for _, method := range []string{http.MethodGet, http.MethodPut} {
		assertError(t, s.sendJSON(method, folderSetting, `{"folders":["Books"]}`, s.aliceAuth...), http.StatusForbidden, "forbidden")
		assertError(t, s.sendJSON(method, folderSetting, `{"folders":["Books"]}`, anonymous...), http.StatusUnauthorized, "unauthorized")
	}
	admin := bearer(s.adminToken)
	if rec := s.sendJSON(http.MethodPut, folderSetting, `{"folders":["Keep"]}`, admin...); rec.Code != http.StatusOK {
		t.Fatal(rec.Body.String())
	}
	long := strings.Repeat("a", 256)
	many := make([]string, 51)
	for i := range many {
		many[i] = fmt.Sprintf("folder%d", i)
	}
	manyJSON, _ := json.Marshal(map[string]any{"folders": many})
	for name, body := range map[string]string{
		"an absolute path":      `{"folders":["/etc"]}`,
		"a path out of the dir": `{"folders":["../elsewhere"]}`,
		"a path that climbs":    `{"folders":["Books/../../x"]}`,
		"just dots":             `{"folders":[".."]}`,
		"the music folder":      `{"folders":["."]}`,
		"an empty name":         `{"folders":[""]}`,
		"a blank name":          `{"folders":["   "]}`,
		"a backslash":           `{"folders":["Books\\Piranesi"]}`,
		"a NUL":                 `{"folders":["Bo\u0000oks"]}`,
		"a long name":           `{"folders":["` + long + `"]}`,
		"too many":              string(manyJSON),
		"the key missing":       `{}`,
		"null":                  `{"folders":null}`,
		"a string":              `{"folders":"Books"}`,
		"numbers":               `{"folders":[1]}`,
		"not an object":         `[]`,
		"not json":              `folders`,
		"an unknown key":        `{"folders":["A"],"extra":true}`,
	} {
		rec := s.sendJSON(http.MethodPut, folderSetting, body, admin...)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400; body %s", name, rec.Code, rec.Body.String())
			continue
		}
		assertError(t, rec, http.StatusBadRequest, "bad_request")
	}
	if rec := s.get(folderSetting, admin...); strings.TrimSpace(rec.Body.String()) != `{"folders":["Keep"]}` {
		t.Errorf("a refused value changed the setting: %s", rec.Body.String())
	}
}

// Criterion: users create smart playlists with rules, and they appear in the
// list marked smart with their rules, evaluated live.
func TestCreateSmartPlaylist(t *testing.T) {
	s := newSmartEnv(t)
	rec := s.create(`{"name":"  Rock I have not heard  ","rules":{"genre":"rock","max_plays":0,"order":"recently_added","limit":10}}`, s.aliceAuth)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	created := decodePlaylist(t, rec)
	if created.ID <= 0 || created.Name != "Rock I have not heard" || !created.Smart || created.BuiltIn || created.TrackCount != 2 ||
		created.Rules == nil || created.Rules.Genre != "rock" || created.Rules.MaxPlays == nil || *created.Rules.MaxPlays != 0 ||
		created.Rules.Order != "recently_added" || created.Rules.Limit != 10 {
		t.Fatalf("created = %+v", created)
	}
	listed, ok := s.playlistByName(s.aliceAuth, "Rock I have not heard")
	if !ok || listed.ID != created.ID || !listed.Smart || listed.BuiltIn || listed.TrackCount != 2 || listed.Rules == nil || *listed.Rules.MaxPlays != 0 {
		t.Errorf("listed = %+v, %v", listed, ok)
	}
	if got := s.tracks(created.ID, s.aliceAuth); !slices.Equal(got, s.want("karma", "creep")) {
		t.Errorf("tracks = %v, want karma then creep, newest first", got)
	}

	// It is evaluated live: a play takes a track out, and a new track comes in.
	s.play(s.alice, "karma", 1)
	if got := s.tracks(created.ID, s.aliceAuth); !slices.Equal(got, s.want("creep")) {
		t.Errorf("after a play: %v", got)
	}
	s.track("zz", "Zz", "ZZ Top", "Hard Rock", 1983, "Music/zz.mp3", 0)
	if got := s.tracks(created.ID, s.aliceAuth); !slices.Equal(got, s.want("zz", "creep")) {
		t.Errorf("after a new track: %v", got)
	}
	if p, _ := s.playlistByName(s.aliceAuth, "Rock I have not heard"); p.TrackCount != 2 {
		t.Errorf("count after the changes = %d", p.TrackCount)
	}

	// The list keeps ordinary playlists apart by name and puts built-ins first.
	got := names(s.listPlaylists(s.aliceAuth))
	if got[0] != "Recently added" || got[len(got)-1] != "Rock I have not heard" {
		t.Errorf("order = %v", got)
	}
}

// Criterion: a new playlist's name is unique among the user's own, smart or
// not, and it needs a name and valid rules.
func TestCreateSmartPlaylistRefusals(t *testing.T) {
	s := newSmartEnv(t)
	if _, err := s.store.CreatePlaylist(s.alice.ID, "Road trip"); err != nil {
		t.Fatal(err)
	}
	s.createOK("Mine", `{}`, s.aliceAuth)

	assertError(t, s.create(`{"name":"Mine","rules":{}}`, s.aliceAuth), http.StatusConflict, "conflict")
	assertError(t, s.create(`{"name":"Road trip","rules":{}}`, s.aliceAuth), http.StatusConflict, "conflict")
	assertError(t, s.create(`{"name":" Mine ","rules":{"artist":"x"}}`, s.aliceAuth), http.StatusConflict, "conflict")
	// Bob can have the same names.
	if rec := s.create(`{"name":"Mine","rules":{}}`, s.bobAuth); rec.Code != http.StatusCreated {
		t.Errorf("bob's playlist with the same name: %d %s", rec.Code, rec.Body.String())
	}
	// And an ordinary playlist cannot take a smart playlist's name.
	if rec := s.postJSON(playlistsV1, `{"name":"Mine"}`, s.aliceAuth...); rec.Code != http.StatusConflict {
		t.Errorf("an ordinary playlist named like a smart one: %d", rec.Code)
	}

	long := strings.Repeat("n", 121)
	for name, tt := range map[string]struct{ body, wantIn string }{
		"no name":                  {`{"rules":{}}`, "name"},
		"a blank name":             {`{"name":"  ","rules":{}}`, "name"},
		"a long name":              {`{"name":"` + long + `","rules":{}}`, "name"},
		"no rules key":             {`{"name":"X"}`, "rules"},
		"rules null":               {`{"name":"X","rules":null}`, "rules"},
		"a bad year":               {`{"name":"X","rules":{"year":99999}}`, "year rule"},
		"a backwards range":        {`{"name":"X","rules":{"year_min":2000,"year_max":1990}}`, "year_min"},
		"negative days":            {`{"name":"X","rules":{"played_within_days":-3}}`, "played_within_days"},
		"min above max":            {`{"name":"X","rules":{"min_plays":5,"max_plays":1}}`, "min_plays"},
		"a limit too large":        {`{"name":"X","rules":{"limit":100000}}`, "limit"},
		"an unknown order":         {`{"name":"X","rules":{"order":"loudest"}}`, "order"},
		"the internal order":       {`{"name":"X","rules":{"order":"path"}}`, "order"},
		"a misspelled rule":        {`{"name":"X","rules":{"min_play":3}}`, "min_play"},
		"a rule of the wrong type": {`{"name":"X","rules":{"year":"1990"}}`, ""},
		"a folder rule":            {`{"name":"X","rules":{"folders":["Books"]}}`, "folders"},
		"an unknown field":         {`{"name":"X","rules":{},"owner":3}`, "owner"},
		"not json":                 {`nope`, ""},
	} {
		rec := s.create(tt.body, s.aliceAuth)
		env := assertError(t, rec, http.StatusBadRequest, "bad_request")
		if tt.wantIn != "" && !strings.Contains(env.Error.Message, tt.wantIn) {
			t.Errorf("%s: message %q does not mention %q", name, env.Error.Message, tt.wantIn)
		}
	}
	// Nothing was created by the refusals.
	for _, p := range s.listPlaylists(s.aliceAuth) {
		if p.Name == "X" {
			t.Errorf("a refused playlist was created: %+v", p)
		}
	}
}

// Criterion: users rename and edit their own smart playlists; the list and the
// tracks follow at once.
func TestUpdateSmartPlaylist(t *testing.T) {
	s := newSmartEnv(t)
	id := s.createOK("Old", `{"artist":"radiohead"}`, s.aliceAuth)
	url := fmt.Sprintf("%s/%d", smartV1, id)

	rec := s.sendJSON(http.MethodPatch, url, `{"name":"New name"}`, s.aliceAuth...)
	got := decodePlaylist(t, rec)
	if rec.Code != http.StatusOK || got.ID != id || got.Name != "New name" || got.Rules == nil || got.Rules.Artist != "radiohead" ||
		got.TrackCount != 2 || !got.Smart {
		t.Fatalf("rename: %d %s", rec.Code, rec.Body.String())
	}
	rec = s.sendJSON(http.MethodPatch, url, `{"rules":{"decade":2020,"max_plays":0}}`, s.aliceAuth...)
	got = decodePlaylist(t, rec)
	if rec.Code != http.StatusOK || got.Name != "New name" || got.Rules == nil || got.Rules.Artist != "" || got.Rules.Decade != 2020 || got.TrackCount != 4 {
		t.Fatalf("edit rules: %d %s", rec.Code, rec.Body.String())
	}
	if tr := s.tracks(id, s.aliceAuth); len(tr) != 4 {
		t.Errorf("tracks after the edit = %v", tr)
	}
	rec = s.sendJSON(http.MethodPatch, url, `{"name":"Both","rules":{"genre":"pop"}}`, s.aliceAuth...)
	got = decodePlaylist(t, rec)
	if rec.Code != http.StatusOK || got.Name != "Both" || got.Rules == nil || got.Rules.Genre != "pop" || got.Rules.Decade != 0 || got.TrackCount != 2 {
		t.Fatalf("edit both: %d %s", rec.Code, rec.Body.String())
	}
	if _, ok := s.playlistByName(s.aliceAuth, "New name"); ok {
		t.Error("the old name is still listed")
	}

	// Refusals.
	assertError(t, s.sendJSON(http.MethodPatch, url, `{}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	assertError(t, s.sendJSON(http.MethodPatch, url, `{"name":""}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	assertError(t, s.sendJSON(http.MethodPatch, url, `{"rules":{"limit":-1}}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	assertError(t, s.sendJSON(http.MethodPatch, url, `{"nam":"x"}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	other := s.createOK("Other", `{}`, s.aliceAuth)
	assertError(t, s.sendJSON(http.MethodPatch, url, `{"name":"Other"}`, s.aliceAuth...), http.StatusConflict, "conflict")
	_ = other
	if p, _ := s.playlistByName(s.aliceAuth, "Both"); p.ID != id {
		t.Errorf("a refused rename changed the playlist: %+v", p)
	}
	// A playlist that is not a smart one, or not found, or bad ids.
	plain, _ := s.store.CreatePlaylist(s.alice.ID, "Plain")
	assertError(t, s.sendJSON(http.MethodPatch, fmt.Sprintf("%s/%d", smartV1, plain), `{"name":"x"}`, s.aliceAuth...), http.StatusNotFound, "not_found")
	assertError(t, s.sendJSON(http.MethodPatch, smartV1+"/99999", `{"name":"x"}`, s.aliceAuth...), http.StatusNotFound, "not_found")
	assertError(t, s.sendJSON(http.MethodPatch, smartV1+"/abc", `{"name":"x"}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	assertError(t, s.sendJSON(http.MethodPatch, smartV1+"/0", `{"name":"x"}`, s.aliceAuth...), http.StatusBadRequest, "bad_request")
}

// Criterion: users delete their own smart playlists, in either route tree.
func TestDeleteSmartPlaylist(t *testing.T) {
	s := newSmartEnv(t)
	for i, prefix := range []string{apiV1, ""} {
		name := fmt.Sprintf("Doomed %d", i)
		id := s.createOK(name, `{"artist":"radiohead"}`, s.aliceAuth)
		rec := s.do(http.MethodDelete, fmt.Sprintf("%s/playlists/%d", prefix, id), nil, s.aliceAuth...)
		if rec.Code != http.StatusNoContent {
			t.Fatalf("DELETE %s/playlists/%d: %d %s", prefix, id, rec.Code, rec.Body.String())
		}
		if _, ok := s.playlistByName(s.aliceAuth, name); ok {
			t.Errorf("playlist still listed after DELETE %s", prefix)
		}
		if _, rec := s.page(id, "", s.aliceAuth); rec.Code != http.StatusNotFound {
			t.Errorf("tracks after delete: %d", rec.Code)
		}
	}
	// Its rules went with it: the same name can be used again.
	s.createOK("Doomed", `{}`, s.aliceAuth)
}

// Criterion: a smart playlist's tracks are not edited by hand: the API
// refuses with a clear error, in both route trees, for everyone.
func TestSmartPlaylistTracksAreReadOnly(t *testing.T) {
	s := newSmartEnv(t)
	id := s.createOK("Rules", `{"artist":"radiohead"}`, s.aliceAuth)
	for _, prefix := range []string{"", apiV1} {
		env := assertError(t, s.sendJSON(http.MethodPost, fmt.Sprintf("%s/playlists/%d/tracks", prefix, id),
			fmt.Sprintf(`{"track_id":%d}`, s.ids["lights"]), s.aliceAuth...), http.StatusForbidden, "smart_playlist_read_only")
		if !strings.Contains(env.Error.Message, "rules") {
			t.Errorf("the message %q does not point at the rules", env.Error.Message)
		}
		assertError(t, s.do(http.MethodDelete, fmt.Sprintf("%s/playlists/%d/tracks/%d", prefix, id, s.ids["creep"]), nil, s.aliceAuth...),
			http.StatusForbidden, "smart_playlist_read_only")
	}
	if got := s.tracks(id, s.aliceAuth); !slices.Equal(got, s.want("creep", "karma")) {
		t.Errorf("tracks changed: %v", got)
	}
	// Someone else's smart playlist is not found, as for an ordinary playlist.
	assertError(t, s.sendJSON(http.MethodPost, fmt.Sprintf("%s/%d/tracks", playlistsV1, id),
		fmt.Sprintf(`{"track_id":%d}`, s.ids["lights"]), s.bobAuth...), http.StatusNotFound, "not_found")
	// Ordinary playlists are still edited by hand.
	plain := s.addPlaylist("Plain")
	if rec := s.sendJSON(http.MethodPost, fmt.Sprintf("%s/%d/tracks", playlistsV1, plain), fmt.Sprintf(`{"track_id":%d}`, s.ids["creep"])); rec.Code != http.StatusNoContent {
		t.Errorf("adding to an ordinary playlist: %d %s", rec.Code, rec.Body.String())
	}
}

// Criterion: one user never sees, reads, edits or deletes another's smart
// playlist, and the answer is the same as for an id that does not exist.
func TestSmartPlaylistsArePrivate(t *testing.T) {
	s := newSmartEnv(t)
	id := s.createOK("Alice only", `{"artist":"radiohead"}`, s.aliceAuth)
	missing := id + 1000
	for who, auth := range map[string][]string{"bob": s.bobAuth, "admin": bearer(s.adminToken)} {
		if _, ok := s.playlistByName(auth, "Alice only"); ok {
			t.Errorf("%s sees alice's smart playlist in the list", who)
		}
		type call struct{ method, path, body string }
		for _, c := range []call{
			{http.MethodGet, "%s/%d/tracks", ``},
			{http.MethodPatch, "%s/%d", `{"name":"mine"}`},
			{http.MethodDelete, "%s/%d", ``},
		} {
			base := playlistsV1
			if c.method == http.MethodPatch {
				base = smartV1
			}
			theirs := s.sendJSON(c.method, fmt.Sprintf(c.path, base, id), c.body, auth...)
			none := s.sendJSON(c.method, fmt.Sprintf(c.path, base, missing), c.body, auth...)
			if theirs.Code != http.StatusNotFound || theirs.Code != none.Code {
				t.Errorf("%s %s %d: %d, an id that does not exist: %d", who, c.method, id, theirs.Code, none.Code)
			}
		}
	}
	// Still there for alice, untouched.
	if p, ok := s.playlistByName(s.aliceAuth, "Alice only"); !ok || p.ID != id {
		t.Errorf("alice's playlist after the attempts: %+v, %v", p, ok)
	}
	// Bob's own smart playlist reads bob's plays, not alice's.
	s.play(s.alice, "lights", 1)
	bobs := s.createOK("Heard", `{"min_plays":1}`, s.bobAuth)
	alices := s.createOK("Heard", `{"min_plays":1}`, s.aliceAuth)
	if got := s.tracks(bobs, s.bobAuth); len(got) != 0 {
		t.Errorf("bob's playlist lists alice's plays: %v", got)
	}
	if got := s.tracks(alices, s.aliceAuth); !slices.Equal(got, s.want("lights")) {
		t.Errorf("alice's playlist = %v", got)
	}
	// Likes are per user too.
	liked := s.createOK("Liked rule", `{"liked":true}`, s.bobAuth)
	if _, err := s.store.CreatePlaylist(s.alice.ID, "Liked Songs"); err != nil {
		t.Fatal(err)
	}
	if got := s.tracks(liked, s.bobAuth); len(got) != 0 {
		t.Errorf("bob's likes = %v", got)
	}
}

// Criterion: the liked rule reads the reader's Liked Songs playlist.
func TestLikedRuleThroughTheAPI(t *testing.T) {
	s := newSmartEnv(t)
	likes, err := s.store.CreatePlaylist(s.alice.ID, "Liked Songs")
	if err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"halo", "creep"} {
		if err := s.store.AddTrackToPlaylist(likes, s.ids[k]); err != nil {
			t.Fatal(err)
		}
	}
	id := s.createOK("Liked 90s", `{"liked":true,"decade":1990}`, s.aliceAuth)
	if got := s.tracks(id, s.aliceAuth); !slices.Equal(got, s.want("creep")) {
		t.Errorf("liked in the 90s = %v", got)
	}
	// The ordinary Liked Songs playlist is untouched and still editable.
	if rec := s.get(fmt.Sprintf("%s/%d/tracks", playlistsV1, likes), s.aliceAuth...); rec.Code != http.StatusOK {
		t.Errorf("the ordinary playlist: %d", rec.Code)
	}
}

// Criterion: the editor's live count: rules are counted for the caller without
// being saved, and bad rules are refused like a save would.
func TestPreviewSmartPlaylist(t *testing.T) {
	s := newSmartEnv(t)
	s.play(s.alice, "creep", 1)
	count := func(body string, auth []string) int {
		t.Helper()
		rec := s.sendJSON(http.MethodPost, smartV1+"/preview", body, auth...)
		if rec.Code != http.StatusOK {
			t.Fatalf("preview %s: %d %s", body, rec.Code, rec.Body.String())
		}
		var out struct {
			Count *int `json:"count"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || out.Count == nil {
			t.Fatalf("preview %s: body %s, %v", body, rec.Body.String(), err)
		}
		return *out.Count
	}
	for _, tt := range []struct {
		body string
		want int
	}{
		{`{"rules":{}}`, 7},
		{`{"rules":{"artist":"radiohead"}}`, 2},
		{`{"rules":{"artist":"radiohead","max_plays":0}}`, 1},
		{`{"rules":{"decade":2020,"limit":2}}`, 2},
		{`{"rules":{"decade":1960}}`, 0},
		{`{"rules":{"min_plays":1}}`, 1},
	} {
		if got := count(tt.body, s.aliceAuth); got != tt.want {
			t.Errorf("preview %s = %d, want %d", tt.body, got, tt.want)
		}
	}
	// It counts the caller's plays, not another user's.
	if got := count(`{"rules":{"min_plays":1}}`, s.bobAuth); got != 0 {
		t.Errorf("bob's preview of played tracks = %d, want 0", got)
	}
	// Nothing is saved, and the missing are not counted.
	for _, p := range s.listPlaylists(s.aliceAuth) {
		if p.Smart && !p.BuiltIn {
			t.Errorf("a preview saved %+v", p)
		}
	}
	if err := s.store.MarkMissing(t.Context(), []int64{s.ids["creep"]}, s.clock.Now()); err != nil {
		t.Fatal(err)
	}
	if got := count(`{"rules":{"artist":"radiohead"}}`, s.aliceAuth); got != 1 {
		t.Errorf("preview with a missing track = %d, want 1", got)
	}
	for _, body := range []string{`{}`, `{"rules":null}`, `{"rules":{"limit":-1}}`, `{"rules":{"order":"x"}}`, `{"rules":{"bogus":1}}`, `nope`} {
		assertError(t, s.sendJSON(http.MethodPost, smartV1+"/preview", body, s.aliceAuth...), http.StatusBadRequest, "bad_request")
	}
}

// Criterion: tracks never missing: a track whose file is gone is not in any
// smart playlist, built-in or saved, nor in its count.
func TestSmartPlaylistsNeverListMissingTracks(t *testing.T) {
	s := newSmartEnv(t)
	s.play(s.alice, "creep", 1)
	saved := s.createOK("Radio", `{"artist":"radiohead"}`, s.aliceAuth)
	if err := s.store.MarkMissing(t.Context(), []int64{s.ids["creep"], s.ids["lights"]}, s.clock.Now()); err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{idRecentlyAdded, idMostPlayed, idNeverPlayed, -1990, -2020, saved} {
		got := s.tracks(id, s.aliceAuth)
		for _, gone := range []string{"creep", "lights"} {
			if slices.Contains(got, s.ids[gone]) {
				t.Errorf("playlist %d lists the missing track %s", id, gone)
			}
		}
	}
	if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), saved); p.TrackCount != 1 {
		t.Errorf("count = %d, want 1", p.TrackCount)
	}
	if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), idMostPlayed); p.TrackCount != 0 {
		t.Errorf("most played count = %d, want 0", p.TrackCount)
	}
	if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), idRecentlyAdded); p.TrackCount != 5 {
		t.Errorf("recently added count = %d, want 5", p.TrackCount)
	}
}

// Criterion: smart playlists page like the other v1 lists: an envelope, an
// opaque cursor, a limit up to 500, and a 400 for a cursor that is not theirs.
func TestSmartPlaylistPagination(t *testing.T) {
	s := newSmartEnv(t)
	id := s.createOK("All", `{}`, s.aliceAuth)

	page, rec := s.page(id, "limit=3", s.aliceAuth)
	if rec.Code != http.StatusOK || len(page.Items) != 3 || page.Next == nil {
		t.Fatalf("first page: %d %s", rec.Code, rec.Body.String())
	}
	var raw map[string]json.RawMessage
	json.Unmarshal(rec.Body.Bytes(), &raw)
	if _, ok := raw["items"]; !ok {
		t.Errorf("the page has no items: %s", rec.Body.String())
	}
	if _, ok := raw["next"]; !ok {
		t.Errorf("the page has no next: %s", rec.Body.String())
	}
	second, _ := s.page(id, "limit=3&after="+*page.Next, s.aliceAuth)
	last, _ := s.page(id, "limit=3&after="+*second.Next, s.aliceAuth)
	if len(second.Items) != 3 || len(last.Items) != 1 || last.Next != nil {
		t.Errorf("pages hold %d, %d, %d items", len(page.Items), len(second.Items), len(last.Items))
	}
	var all []int64
	for _, p := range []models.Page[models.Track]{page, second, last} {
		for _, tr := range p.Items {
			all = append(all, tr.ID)
		}
	}
	if !slices.Equal(all, s.want("creep", "karma", "lights", "halo", "ch1", "ch2", "other")) {
		t.Errorf("tracks in library order = %v", all)
	}
	// Tracks come with relative paths, never an absolute one.
	for _, tr := range page.Items {
		if filepath.IsAbs(tr.Path) || strings.Contains(tr.Path, s.musicDir) {
			t.Errorf("track path %q is not relative to the music folder", tr.Path)
		}
	}
	if def, _ := s.page(id, "", s.aliceAuth); len(def.Items) != 7 || def.Next != nil {
		t.Errorf("the default page holds %d items", len(def.Items))
	}

	for _, q := range []string{"limit=0", "limit=-1", "limit=x", "after=%21%21%21", "after=e30"} {
		assertError(t, s.get(fmt.Sprintf("%s/%d/tracks?%s", playlistsV1, id, q), s.aliceAuth...), http.StatusBadRequest, "bad_request")
	}
	// A cursor from the track list is not one of a playlist's.
	var trackList models.Page[models.Track]
	if err := json.Unmarshal(s.get(apiV1+"/tracks?limit=2", s.aliceAuth...).Body.Bytes(), &trackList); err != nil || trackList.Next == nil {
		t.Fatalf("track list page: %+v, %v", trackList, err)
	}
	assertError(t, s.get(fmt.Sprintf("%s/%d/tracks?after=%s", playlistsV1, id, *trackList.Next), s.aliceAuth...), http.StatusBadRequest, "bad_request")
	if big, rec := s.page(id, "limit=500", s.aliceAuth); rec.Code != http.StatusOK || len(big.Items) != 7 {
		t.Errorf("limit=500: %d", rec.Code)
	}
}

// A random smart playlist is one shuffle across the pages of a walk, and
// respects its limit.
func TestRandomSmartPlaylistThroughTheAPI(t *testing.T) {
	s := newSmartEnv(t)
	id := s.createOK("Shuffle", `{"order":"random","limit":5}`, s.aliceAuth)
	got := s.tracks(id, s.aliceAuth)
	if len(got) != 5 {
		t.Fatalf("a random playlist with limit 5 lists %d: %v", len(got), got)
	}
	seen := map[int64]bool{}
	for _, tid := range got {
		if seen[tid] {
			t.Errorf("track %d twice", tid)
		}
		seen[tid] = true
	}
	if p := playlistWithID(t, s.listPlaylists(s.aliceAuth), id); p.TrackCount != 5 {
		t.Errorf("count = %d, want 5", p.TrackCount)
	}
}

// Criterion: the released app is not disturbed: the unprefixed routes keep
// their shape and never show a smart playlist.
func TestLegacyPlaylistRoutesLeaveSmartPlaylistsOut(t *testing.T) {
	s := newSmartEnv(t)
	smart := s.createOK("Smart", `{}`, s.aliceAuth)
	plain, err := s.store.CreatePlaylist(s.alice.ID, "Plain")
	if err != nil {
		t.Fatal(err)
	}
	rec := s.get("/playlists", s.aliceAuth...)
	var lists []map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &lists); err != nil {
		t.Fatalf("decode %s: %v", rec.Body.String(), err)
	}
	if len(lists) != 1 || lists[0]["name"] != "Plain" || int64(lists[0]["id"].(float64)) != plain {
		t.Fatalf("legacy list = %v, want only the ordinary playlist", lists)
	}
	keys := make([]string, 0, 3)
	for k := range lists[0] {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	if !slices.Equal(keys, []string{"id", "name", "track_count"}) {
		t.Errorf("legacy playlist keys = %v", keys)
	}
	assertError(t, s.get(fmt.Sprintf("/playlists/%d/tracks", smart), s.aliceAuth...), http.StatusNotFound, "not_found")
	assertError(t, s.get("/playlists/-1/tracks", s.aliceAuth...), http.StatusBadRequest, "bad_request")
	if rec := s.get(fmt.Sprintf("/playlists/%d/tracks", plain), s.aliceAuth...); rec.Code != http.StatusOK {
		t.Errorf("legacy tracks of an ordinary playlist: %d", rec.Code)
	}
}

// Voice and the assistant list the ordinary playlists only: a smart playlist
// has no entries of its own, so they must not offer it as an empty one.
func TestVoiceDoesNotSeeSmartPlaylists(t *testing.T) {
	s := newSmartEnv(t)
	s.createOK("Smart one", `{}`, s.aliceAuth)
	if _, err := s.store.CreatePlaylist(s.alice.ID, "Plain"); err != nil {
		t.Fatal(err)
	}
	got, err := s.store.PlaylistNames(s.alice.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0].Name != "Plain" {
		t.Errorf("PlaylistNames = %+v, want only the ordinary playlist", got)
	}
}

// Every new route is closed without a session.
func TestSmartPlaylistRoutesNeedASession(t *testing.T) {
	s := newSmartEnv(t)
	for _, c := range []struct{ method, path string }{
		{http.MethodPost, smartV1},
		{http.MethodPost, smartV1 + "/preview"},
		{http.MethodPatch, smartV1 + "/1"},
		{http.MethodGet, folderSetting},
		{http.MethodPut, folderSetting},
		{http.MethodGet, playlistsV1 + "/-1/tracks"},
	} {
		assertError(t, s.sendJSON(c.method, c.path, `{}`, anonymous...), http.StatusUnauthorized, "unauthorized")
	}
}
