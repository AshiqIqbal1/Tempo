package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const bobName, bobPassword = "bob", "bob-password-12"

// The playlist routes exist twice: the released app calls them without a
// prefix and gets bare arrays, and /api/v1 wraps lists in a page. Each rule
// below is checked on both.
var playlistTrees = []playlistTree{
	{"legacy", ""},
	{"v1", apiV1},
}

type playlistTree struct{ name, prefix string }

// url is the path of a route in this tree, from a Sprintf format.
func (p playlistTree) url(format string, args ...any) string {
	return p.prefix + fmt.Sprintf(format, args...)
}

// twoUsers returns an environment with a signed-in alice and bob, both regular
// users, next to the admin the environment always has.
func twoUsers(t *testing.T) (e *testEnv, alice, bob models.User, aliceAuth, bobAuth []string) {
	t.Helper()
	e = newEnv(t)
	var aliceToken, bobToken string
	alice, aliceToken = e.newAccount(aliceName, alicePassword, models.RoleUser)
	bob, bobToken = e.newAccount(bobName, bobPassword, models.RoleUser)
	return e, alice, bob, bearer(aliceToken), bearer(bobToken)
}

// playlistIDs lists the playlists a user sees through one tree, as ids.
func playlistIDs(t *testing.T, e *testEnv, prefix string, auth []string) []int64 {
	t.Helper()
	rec := e.get(prefix+"/playlists", auth...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s/playlists: %d %s", prefix, rec.Code, rec.Body.String())
	}
	var lists []models.Playlist
	if prefix == apiV1 {
		var page models.Page[models.Playlist]
		if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
			t.Fatalf("decode %q: %v", rec.Body.String(), err)
		}
		lists = page.Items
	} else if err := json.Unmarshal(rec.Body.Bytes(), &lists); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	ids := make([]int64, 0, len(lists))
	for _, p := range lists {
		if p.BuiltIn {
			continue // every user has the built-in smart playlists; these tests are about stored ones
		}
		ids = append(ids, p.ID)
	}
	slices.Sort(ids)
	return ids
}

// trackIDs reads the tracks of a playlist through one tree, as ids in order.
func trackIDs(t *testing.T, e *testEnv, tree playlistTree, playlist int64, auth []string) []int64 {
	t.Helper()
	rec := e.get(tree.url("/playlists/%d/tracks", playlist), auth...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s: %d %s", tree.url("/playlists/%d/tracks", playlist), rec.Code, rec.Body.String())
	}
	var tracks []models.Track
	if tree.prefix == apiV1 {
		var page models.Page[models.Track]
		if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
			t.Fatalf("decode %q: %v", rec.Body.String(), err)
		}
		tracks = page.Items
	} else if err := json.Unmarshal(rec.Body.Bytes(), &tracks); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	ids := make([]int64, 0, len(tracks))
	for _, tr := range tracks {
		ids = append(ids, tr.ID)
	}
	return ids
}

func sorted(ids ...int64) []int64 {
	slices.Sort(ids)
	return ids
}

func notFoundBody(t *testing.T, rec *httptest.ResponseRecorder) envelope {
	t.Helper()
	return assertError(t, rec, http.StatusNotFound, "not_found")
}

// Criterion: given users U1 and U2, when U2 lists playlists, then U1's
// playlists are not visible. The shared auto playlists are, and so are the
// user's own. An admin is a user too: other people's playlists stay private.
func TestEachUserListsOnlyTheirOwnPlaylistsAndTheSharedOnes(t *testing.T) {
	for _, tree := range playlistTrees {
		t.Run(tree.name, func(t *testing.T) {
			e, alice, bob, aliceAuth, bobAuth := twoUsers(t)
			gym, err := e.store.CreatePlaylist(alice.ID, "Gym")
			if err != nil {
				t.Fatal(err)
			}
			commute, err := e.store.CreatePlaylist(bob.ID, "Commute")
			if err != nil {
				t.Fatal(err)
			}
			adminMix := e.addPlaylist("Admin mix")
			shared := systemPlaylist(t, e, "2021-2026")

			if got, want := playlistIDs(t, e, tree.prefix, aliceAuth), sorted(gym, shared); !slices.Equal(got, want) {
				t.Errorf("alice sees playlists %v, want %v", got, want)
			}
			if got, want := playlistIDs(t, e, tree.prefix, bobAuth), sorted(commute, shared); !slices.Equal(got, want) {
				t.Errorf("bob sees playlists %v, want %v", got, want)
			}
			if got, want := playlistIDs(t, e, tree.prefix, bearer(e.adminToken)), sorted(adminMix, shared); !slices.Equal(got, want) {
				t.Errorf("the admin sees playlists %v, want %v", got, want)
			}
		})
	}
}

// A user who owns nothing still sees the shared playlists, and a list with
// nothing in it is [], never null.
func TestAUserWithoutPlaylistsSeesAnEmptyListOrTheSharedOnes(t *testing.T) {
	e, alice, _, _, bobAuth := twoUsers(t)
	if _, err := e.store.CreatePlaylist(alice.ID, "Gym"); err != nil {
		t.Fatal(err)
	}
	if got := strings.TrimSpace(e.get("/playlists", bobAuth...).Body.String()); got != "[]" {
		t.Errorf("GET /playlists for a user with none = %q, want []", got)
	}
	shared := systemPlaylist(t, e, "Audiobooks")
	if got, want := playlistIDs(t, e, "", bobAuth), []int64{shared}; !slices.Equal(got, want) {
		t.Errorf("bob sees playlists %v, want only the shared %v", got, want)
	}
}

// Another user's playlist cannot be read either, whether it has tracks or not:
// the answer is the same 404 as for an id that does not exist.
func TestAnotherUsersPlaylistTracksAreNotFound(t *testing.T) {
	for _, tree := range playlistTrees {
		t.Run(tree.name, func(t *testing.T) {
			e, alice, _, aliceAuth, bobAuth := twoUsers(t)
			track := e.addTrack(models.Track{Title: "one"})
			full, _ := e.store.CreatePlaylist(alice.ID, "Full")
			empty, _ := e.store.CreatePlaylist(alice.ID, "Empty")
			if err := e.store.AddTrackToPlaylist(full, track); err != nil {
				t.Fatal(err)
			}

			missing := notFoundBody(t, e.get(tree.url("/playlists/999999/tracks"), bobAuth...))
			for _, id := range []int64{full, empty} {
				target := tree.url("/playlists/%d/tracks", id)
				got := notFoundBody(t, e.get(target, bobAuth...))
				if got != missing {
					t.Errorf("GET %s as bob: %+v, want the same answer as a playlist that does not exist: %+v", target, got, missing)
				}
				notFoundBody(t, e.get(target, bearer(e.adminToken)...))
			}
			// The owner is not affected.
			if rec := e.get(tree.url("/playlists/%d/tracks", full), aliceAuth...); rec.Code != http.StatusOK {
				t.Errorf("alice reading her own playlist: %d %s", rec.Code, rec.Body.String())
			}
		})
	}
}

// Criterion: when U2 tries to modify one of U1's playlist ids, the response is
// 404, and nothing changes.
func TestAnotherUsersPlaylistCannotBeModified(t *testing.T) {
	for _, tree := range playlistTrees {
		t.Run(tree.name, func(t *testing.T) {
			e, alice, _, aliceAuth, bobAuth := twoUsers(t)
			kept := e.addTrack(models.Track{Title: "kept"})
			extra := e.addTrack(models.Track{Title: "extra"})
			hers, err := e.store.CreatePlaylist(alice.ID, "Hers")
			if err != nil {
				t.Fatal(err)
			}
			if err := e.store.AddTrackToPlaylist(hers, kept); err != nil {
				t.Fatal(err)
			}

			add := func(auth []string, playlist, track int64) *httptest.ResponseRecorder {
				return e.postJSON(tree.url("/playlists/%d/tracks", playlist), fmt.Sprintf(`{"track_id":%d}`, track), auth...)
			}
			remove := func(auth []string, playlist, track int64) *httptest.ResponseRecorder {
				return e.do(http.MethodDelete, tree.url("/playlists/%d/tracks/%d", playlist, track), nil, auth...)
			}
			drop := func(auth []string, playlist int64) *httptest.ResponseRecorder {
				return e.do(http.MethodDelete, tree.url("/playlists/%d", playlist), nil, auth...)
			}

			for who, auth := range map[string][]string{"bob": bobAuth, "the admin": bearer(e.adminToken)} {
				notFoundBody(t, add(auth, hers, extra))
				notFoundBody(t, remove(auth, hers, kept))
				notFoundBody(t, drop(auth, hers))
				// A track that does not exist must not turn the answer into
				// something that tells the playlist is there.
				got := notFoundBody(t, add(auth, hers, 424242))
				if want := notFoundBody(t, add(auth, 999999, 424242)); got != want {
					t.Errorf("%s adding a missing track to alice's playlist: %+v, want the answer for a missing playlist %+v", who, got, want)
				}
			}

			if n := countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM playlists WHERE id = %d", hers)); n != 1 {
				t.Errorf("alice's playlist was deleted by someone else")
			}
			if got, want := trackIDs(t, e, tree, hers, aliceAuth), []int64{kept}; !slices.Equal(got, want) {
				t.Errorf("alice's playlist holds tracks %v, want %v", got, want)
			}
		})
	}
}

// Criterion: given system playlists, then every user sees them, and modifying
// them returns 403. Being unable to see a playlist (404) and being unable to
// change one you see (403) are different answers.
func TestEveryUserSeesTheSharedPlaylistsAndCannotModifyThem(t *testing.T) {
	for _, tree := range playlistTrees {
		t.Run(tree.name, func(t *testing.T) {
			e, _, _, aliceAuth, bobAuth := twoUsers(t)
			track := e.addTrack(models.Track{Title: "one"})
			other := e.addTrack(models.Track{Title: "two"})
			shared := systemPlaylist(t, e, "2021-2026", track)

			for who, auth := range map[string][]string{"alice": aliceAuth, "bob": bobAuth} {
				if ids := playlistIDs(t, e, tree.prefix, auth); !slices.Contains(ids, shared) {
					t.Errorf("%s does not see the shared playlist: %v", who, ids)
				}
				if rec := e.get(tree.url("/playlists/%d/tracks", shared), auth...); rec.Code != http.StatusOK {
					t.Errorf("%s reading the shared playlist: %d %s", who, rec.Code, rec.Body.String())
				}
				assertError(t, e.postJSON(tree.url("/playlists/%d/tracks", shared), fmt.Sprintf(`{"track_id":%d}`, other), auth...), http.StatusForbidden, "system_playlist_read_only")
				assertError(t, e.do(http.MethodDelete, tree.url("/playlists/%d/tracks/%d", shared, track), nil, auth...), http.StatusForbidden, "system_playlist_read_only")
				assertError(t, e.do(http.MethodDelete, tree.url("/playlists/%d", shared), nil, auth...), http.StatusForbidden, "system_playlist_read_only")
			}
			if n := countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = %d", shared)); n != 1 {
				t.Errorf("the shared playlist holds %d tracks after the refused changes, want 1", n)
			}
		})
	}
}

// Criterion: given two users each create a playlist named Favourites, then
// both succeed, and each sees only their own. The same user twice is still a
// conflict, and the conflict does not depend on what other users have.
func TestTwoUsersCanEachCreateFavourites(t *testing.T) {
	for _, tree := range playlistTrees {
		t.Run(tree.name, func(t *testing.T) {
			e, _, _, aliceAuth, bobAuth := twoUsers(t)
			create := func(auth []string) int64 {
				rec := e.postJSON(tree.url("/playlists"), `{"name":"Favourites"}`, auth...)
				if rec.Code != http.StatusOK {
					t.Fatalf("create Favourites: %d %s", rec.Code, rec.Body.String())
				}
				var created struct{ ID int64 }
				if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil || created.ID == 0 {
					t.Fatalf("create reply %q: %v", rec.Body.String(), err)
				}
				return created.ID
			}
			aliceID, bobID := create(aliceAuth), create(bobAuth)
			if aliceID == bobID {
				t.Fatalf("both users got playlist id %d", aliceID)
			}
			if got, want := playlistIDs(t, e, tree.prefix, aliceAuth), []int64{aliceID}; !slices.Equal(got, want) {
				t.Errorf("alice sees %v, want only %v", got, want)
			}
			if got, want := playlistIDs(t, e, tree.prefix, bobAuth), []int64{bobID}; !slices.Equal(got, want) {
				t.Errorf("bob sees %v, want only %v", got, want)
			}
			assertError(t, e.postJSON(tree.url("/playlists"), `{"name":"Favourites"}`, aliceAuth...), http.StatusConflict, "conflict")
		})
	}
}

// Each user's Favourites is a separate playlist: adding to one does not touch
// the other, and each user changes only their own.
func TestSameNamedPlaylistsAreIndependent(t *testing.T) {
	e, alice, bob, aliceAuth, bobAuth := twoUsers(t)
	track := e.addTrack(models.Track{Title: "one"})
	aliceFav, _ := e.store.CreatePlaylist(alice.ID, "Favourites")
	bobFav, _ := e.store.CreatePlaylist(bob.ID, "Favourites")

	if rec := e.postJSON(fmt.Sprintf("/playlists/%d/tracks", aliceFav), fmt.Sprintf(`{"track_id":%d}`, track), aliceAuth...); rec.Code != http.StatusNoContent {
		t.Fatalf("alice adds to her Favourites: %d %s", rec.Code, rec.Body.String())
	}
	if n := len(decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", bobFav), bobAuth...))); n != 0 {
		t.Errorf("bob's Favourites holds %d tracks after alice added one to hers", n)
	}
	if rec := e.do(http.MethodDelete, fmt.Sprintf("/playlists/%d", bobFav), nil, bobAuth...); rec.Code != http.StatusNoContent {
		t.Fatalf("bob deletes his Favourites: %d %s", rec.Code, rec.Body.String())
	}
	if n := len(decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", aliceFav), aliceAuth...))); n != 1 {
		t.Errorf("alice's Favourites holds %d tracks after bob deleted his, want 1", n)
	}
}

// Playlists that existed before accounts belong to the first admin: the admin
// sees them in their original order, and nobody else does.
func TestPlaylistsFromBeforeAccountsBelongToTheFirstAdminOnly(t *testing.T) {
	e := newBareEnv(t)
	first := e.addTrack(models.Track{Title: "first"})
	second := e.addTrack(models.Track{Title: "second"})
	// The single-user releases made playlists without an owner.
	execRaw(t, e, "INSERT INTO playlists (name) VALUES ('Old favourites')")
	var old int64
	rawQuery(t, e, "SELECT id FROM playlists WHERE name = 'Old favourites'", &old)
	execRaw(t, e, fmt.Sprintf("INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES (%d, %d, 0), (%d, %d, 1)", old, second, old, first))

	var adminToken, aliceToken string
	e.admin, adminToken = e.newAccount(adminName, adminPassword, models.RoleAdmin)
	e.adminToken = adminToken
	_, aliceToken = e.newAccount(aliceName, alicePassword, models.RoleUser)

	for _, tree := range playlistTrees {
		if got, want := playlistIDs(t, e, tree.prefix, bearer(adminToken)), []int64{old}; !slices.Equal(got, want) {
			t.Errorf("%s: the first admin sees %v, want %v", tree.name, got, want)
		}
		if got := playlistIDs(t, e, tree.prefix, bearer(aliceToken)); len(got) != 0 {
			t.Errorf("%s: a later user sees %v, want none", tree.name, got)
		}
		notFoundBody(t, e.get(tree.url("/playlists/%d/tracks", old), bearer(aliceToken)...))
	}
	tracks := decodeTracks(t, e.get(fmt.Sprintf("/playlists/%d/tracks", old), bearer(adminToken)...))
	if len(tracks) != 2 || tracks[0]["id"] != float64(second) || tracks[1]["id"] != float64(first) {
		t.Errorf("the adopted playlist holds %v, want the tracks %d then %d", tracks, second, first)
	}
}

// Deleting an account deletes its playlists: they are gone for everyone, and
// nobody else's playlists or the shared ones are touched.
func TestDeletingAUserRemovesTheirPlaylistsFromEveryonesView(t *testing.T) {
	e, alice, bob, _, bobAuth := twoUsers(t)
	gone, _ := e.store.CreatePlaylist(alice.ID, "Gone")
	kept, _ := e.store.CreatePlaylist(bob.ID, "Kept")
	shared := systemPlaylist(t, e, "2021-2026")

	if rec := e.do(http.MethodDelete, fmt.Sprintf("/users/%d", alice.ID), nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete alice: %d %s", rec.Code, rec.Body.String())
	}
	if got, want := playlistIDs(t, e, "", bobAuth), sorted(kept, shared); !slices.Equal(got, want) {
		t.Errorf("bob sees %v after alice was deleted, want %v", got, want)
	}
	notFoundBody(t, e.get(fmt.Sprintf("/playlists/%d/tracks", gone), bearer(e.adminToken)...))
}
