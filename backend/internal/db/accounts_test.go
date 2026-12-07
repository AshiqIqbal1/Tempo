package db

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"errors"
	"slices"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var t0 = time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)

func mustUser(t *testing.T, database *DB, name, role string) models.User {
	t.Helper()
	u, err := database.CreateUser(name, "hash-of-"+name, role, t0)
	if err != nil {
		t.Fatalf("CreateUser(%q, %q): %v", name, role, err)
	}
	return u
}

// testOwner returns the id of a plain user that owns playlists in tests that
// only need some owner.
func testOwner(t *testing.T, database *DB) int64 {
	t.Helper()
	if u, _, err := database.GetUserCredentials("tester"); err == nil {
		return u.ID
	}
	return mustUser(t, database, "tester", models.RoleUser).ID
}

func mustAdmin(t *testing.T, database *DB, name string) models.User {
	t.Helper()
	return mustUser(t, database, name, models.RoleAdmin)
}

func tokenHash(s string) []byte {
	h := sha256.Sum256([]byte(s))
	return h[:]
}

func mustSession(t *testing.T, database *DB, token string, userID int64, expires time.Time) []byte {
	t.Helper()
	h := tokenHash(token)
	if err := database.CreateSession(NewSession{TokenHash: h, UserID: userID, DeviceName: "test", CreatedAt: t0, ExpiresAt: expires}); err != nil {
		t.Fatalf("CreateSession: %v", err)
	}
	return h
}

func TestUsernamesAreUniqueIgnoringCase(t *testing.T) {
	database, _ := openTestDB(t)
	first := mustUser(t, database, "Alice", models.RoleUser)
	if first.Username != "Alice" || first.Role != models.RoleUser || first.ID == 0 || !first.CreatedAt.Equal(t0) || first.Disabled {
		t.Errorf("created user = %+v", first)
	}
	if _, err := database.CreateUser("alice", "h", models.RoleUser, t0); !errors.Is(err, ErrUserExists) {
		t.Errorf("creating alice next to Alice: err=%v, want ErrUserExists", err)
	}
	got, hash, err := database.GetUserCredentials("ALICE")
	if err != nil || got.ID != first.ID || got.Username != "Alice" || hash != "hash-of-Alice" {
		t.Errorf("GetUserCredentials(ALICE) = %+v, %q, %v", got, hash, err)
	}
	if _, _, err := database.GetUserCredentials("bob"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetUserCredentials(bob): err=%v, want sql.ErrNoRows", err)
	}
	byID, err := database.GetUser(first.ID)
	if err != nil || byID != first {
		t.Errorf("GetUser = %+v, %v, want %+v", byID, err, first)
	}
}

func TestCreateFirstAdminWorksOnce(t *testing.T) {
	database, _ := openTestDB(t)
	if has, err := database.HasAdmin(); err != nil || has {
		t.Fatalf("HasAdmin on an empty database = %v, %v", has, err)
	}
	admin, err := database.CreateFirstAdmin("owner", "h", t0)
	if err != nil || admin.Role != models.RoleAdmin {
		t.Fatalf("CreateFirstAdmin = %+v, %v", admin, err)
	}
	if has, err := database.HasAdmin(); err != nil || !has {
		t.Errorf("HasAdmin after setup = %v, %v", has, err)
	}
	if _, err := database.CreateFirstAdmin("second", "h", t0); !errors.Is(err, ErrSetupDone) {
		t.Errorf("second CreateFirstAdmin: err=%v, want ErrSetupDone", err)
	}
	// A regular user does not count as an admin.
	other, _ := openTestDB(t)
	mustUser(t, other, "plain", models.RoleUser)
	if has, _ := other.HasAdmin(); has {
		t.Errorf("a regular user made HasAdmin true")
	}
}

func TestCreateFirstAdminRaceHasOneWinner(t *testing.T) {
	database, _ := openTestDB(t)
	var wins atomic.Int32
	var wg sync.WaitGroup
	for i := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			name := string(rune('a'+i)) + "dmin"
			if _, err := database.CreateFirstAdmin(name, "h", t0); err == nil {
				wins.Add(1)
			} else if !errors.Is(err, ErrSetupDone) {
				t.Errorf("unexpected error: %v", err)
			}
		}()
	}
	wg.Wait()
	if wins.Load() != 1 {
		t.Errorf("%d concurrent setups succeeded, want exactly 1", wins.Load())
	}
	if n := countUsers(t, database); n != 1 {
		t.Errorf("%d users exist, want 1", n)
	}
}

func countUsers(t *testing.T, database *DB) int {
	t.Helper()
	var n int
	if err := database.read.QueryRow("SELECT COUNT(*) FROM users").Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func TestFirstAdminAdoptsLegacyPlaylistsInOrder(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	// What the v2 migration leaves for a single-user database: every playlist
	// without an owner, the auto playlists marked as system.
	for _, q := range []string{
		`INSERT INTO tracks (id, title, artist, album, path) VALUES
			(1,'a','x','y','/m/1'),(2,'b','x','y','/m/2'),(3,'c','x','y','/m/3')`,
		`INSERT INTO playlists (id, name, owner_id, kind) VALUES
			(1,'2021-2026',NULL,'system'),(2,'Audiobooks',NULL,'system'),
			(3,'Favourites',NULL,'user'),(4,'Road trip',NULL,'user')`,
		`INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES
			(1,1,0),(2,2,0),(3,3,0),(3,1,1),(3,2,2),(4,2,5),(4,1,6)`,
	} {
		if _, err := conn.Exec(q); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}

	admin, err := database.CreateFirstAdmin("owner", "h", t0)
	if err != nil {
		t.Fatal(err)
	}

	owners := map[int64]sql.NullInt64{}
	rows, err := conn.Query("SELECT id, owner_id FROM playlists")
	if err != nil {
		t.Fatal(err)
	}
	for rows.Next() {
		var id int64
		var owner sql.NullInt64
		if err := rows.Scan(&id, &owner); err != nil {
			t.Fatal(err)
		}
		owners[id] = owner
	}
	rows.Close()
	for _, id := range []int64{3, 4} {
		if !owners[id].Valid || owners[id].Int64 != admin.ID {
			t.Errorf("playlist %d owner = %+v, want admin %d", id, owners[id], admin.ID)
		}
	}
	for _, id := range []int64{1, 2} {
		if owners[id].Valid {
			t.Errorf("system playlist %d was given to the admin", id)
		}
	}
	fav, err := database.GetPlaylistTracks(3, 10, 0)
	if err != nil || len(fav) != 3 || fav[0].ID != 3 || fav[1].ID != 1 || fav[2].ID != 2 {
		t.Errorf("Favourites tracks = %+v, %v, want ids [3 1 2] in the original order", fav, err)
	}
	road, err := database.GetPlaylistTracks(4, 10, 0)
	if err != nil || len(road) != 2 || road[0].ID != 2 || road[1].ID != 1 {
		t.Errorf("Road trip tracks = %+v, %v, want ids [2 1]", road, err)
	}
	assertNoForeignKeyViolations(t, conn)
}

func TestDeletingAUserRemovesTheirSessionsAndPlaylistsOnly(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	admin := mustAdmin(t, database, "owner")
	victim := mustUser(t, database, "victim", models.RoleUser)
	keeper := mustUser(t, database, "keeper", models.RoleUser)
	trackID := mustInsert(t, database, "/music/a.mp3")

	victimPlaylist, err := database.CreatePlaylist(victim.ID, "Mine")
	if err != nil {
		t.Fatal(err)
	}
	keeperPlaylist, err := database.CreatePlaylist(keeper.ID, "Mine")
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range []int64{victimPlaylist, keeperPlaylist} {
		if err := database.AddTrackToPlaylist(p, trackID); err != nil {
			t.Fatal(err)
		}
	}
	victimSession := mustSession(t, database, "victim-token", victim.ID, t0.Add(time.Hour))
	keeperSession := mustSession(t, database, "keeper-token", keeper.ID, t0.Add(time.Hour))

	if err := database.DeleteUser(victim.ID); err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	if _, _, err := database.GetSession(victimSession, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("deleted user's session still resolves (err=%v)", err)
	}
	if _, _, err := database.GetSession(keeperSession, t0); err != nil {
		t.Errorf("another user's session was removed: %v", err)
	}
	if ok, _ := database.PlaylistExists(victimPlaylist); ok {
		t.Errorf("deleted user's playlist remains")
	}
	if ok, _ := database.PlaylistExists(keeperPlaylist); !ok {
		t.Errorf("another user's playlist was deleted")
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM playlist_tracks"); n != 1 {
		t.Errorf("%d playlist entries remain, want only the keeper's 1", n)
	}
	if ok, _ := database.TrackExists(trackID); !ok {
		t.Errorf("deleting a user deleted a library track")
	}
	if _, err := database.GetUser(admin.ID); err != nil {
		t.Errorf("admin missing: %v", err)
	}
	assertNoForeignKeyViolations(t, conn)

	if err := database.DeleteUser(victim.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("deleting an unknown user: err=%v, want sql.ErrNoRows", err)
	}
}

func TestLastEnabledAdminCannotBeDeletedOrDisabled(t *testing.T) {
	database, _ := openTestDB(t)
	a := mustAdmin(t, database, "a")
	if err := database.DeleteUser(a.ID); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("deleting the only admin: err=%v, want ErrLastAdmin", err)
	}
	if err := database.SetUserDisabled(a.ID, true, t0); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("disabling the only admin: err=%v, want ErrLastAdmin", err)
	}

	b := mustAdmin(t, database, "b")
	if err := database.SetUserDisabled(b.ID, true, t0); err != nil {
		t.Fatalf("disabling one of two admins: %v", err)
	}
	// b is disabled, so a is the last enabled admin again.
	if err := database.DeleteUser(a.ID); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("deleting the last enabled admin: err=%v, want ErrLastAdmin", err)
	}
	if err := database.DeleteUser(b.ID); err != nil {
		t.Errorf("deleting a disabled admin while an enabled one remains: %v", err)
	}

	plain := mustUser(t, database, "plain", models.RoleUser)
	if err := database.DeleteUser(plain.ID); err != nil {
		t.Errorf("deleting a regular user: %v", err)
	}
}

func TestDisablingAUserEndsTheirSessionsAndBlocksNewOnes(t *testing.T) {
	database, _ := openTestDB(t)
	mustAdmin(t, database, "owner")
	u := mustUser(t, database, "carol", models.RoleUser)
	h := mustSession(t, database, "carol-token", u.ID, t0.Add(time.Hour))

	if err := database.SetUserDisabled(u.ID, true, t0); err != nil {
		t.Fatal(err)
	}
	if _, _, err := database.GetSession(h, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("disabled user's session still resolves (err=%v)", err)
	}
	got, err := database.GetUser(u.ID)
	if err != nil || !got.Disabled {
		t.Errorf("GetUser after disabling = %+v, %v, want Disabled", got, err)
	}
	if err := database.SetUserDisabled(u.ID, false, t0); err != nil {
		t.Fatal(err)
	}
	got, _ = database.GetUser(u.ID)
	if got.Disabled {
		t.Errorf("user is still disabled after enabling")
	}
	if err := database.SetUserDisabled(9999, true, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("disabling an unknown user: err=%v, want sql.ErrNoRows", err)
	}
}

func TestSessionLifecycle(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	u := mustUser(t, database, "dave", models.RoleUser)
	expires := t0.Add(24 * time.Hour)
	h := mustSession(t, database, "dave-token", u.ID, expires)

	// Only the hash is stored.
	var stored []byte
	if err := conn.QueryRow("SELECT token_hash FROM sessions").Scan(&stored); err != nil || !bytes.Equal(stored, h) || len(stored) != 32 {
		t.Errorf("stored token_hash = %x (err %v), want the 32-byte SHA-256 %x", stored, err, h)
	}

	user, info, err := database.GetSession(h, t0.Add(time.Hour))
	if err != nil || user.ID != u.ID || !info.ExpiresAt.Equal(expires) || !info.LastUsedAt.Equal(t0) {
		t.Fatalf("GetSession = %+v %+v, %v", user, info, err)
	}
	if _, _, err := database.GetSession(tokenHash("other"), t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("unknown token resolved (err=%v)", err)
	}
	if _, _, err := database.GetSession(h, expires); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("session resolves at its expiry instant (err=%v)", err)
	}
	if _, _, err := database.GetSession(h, expires.Add(time.Second)); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("expired session resolves (err=%v)", err)
	}

	newExpiry := t0.Add(48 * time.Hour)
	if err := database.TouchSession(h, t0.Add(time.Hour), newExpiry); err != nil {
		t.Fatal(err)
	}
	_, info, err = database.GetSession(h, t0.Add(25*time.Hour))
	if err != nil || !info.ExpiresAt.Equal(newExpiry) || !info.LastUsedAt.Equal(t0.Add(time.Hour)) {
		t.Errorf("after TouchSession: %+v, %v", info, err)
	}

	if err := database.DeleteSession(h); err != nil {
		t.Fatal(err)
	}
	if _, _, err := database.GetSession(h, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("revoked session resolves (err=%v)", err)
	}
	if err := database.DeleteSession(h); err != nil {
		t.Errorf("revoking a missing session is not an error: %v", err)
	}
}

func TestSetPasswordEndsEverySessionButTheKeptOne(t *testing.T) {
	database, _ := openTestDB(t)
	u := mustUser(t, database, "erin", models.RoleUser)
	other := mustUser(t, database, "frank", models.RoleUser)
	keep := mustSession(t, database, "keep", u.ID, t0.Add(time.Hour))
	drop := mustSession(t, database, "drop", u.ID, t0.Add(time.Hour))
	frank := mustSession(t, database, "frank", other.ID, t0.Add(time.Hour))

	if err := database.SetPassword(u.ID, "second-hash", keep); err != nil {
		t.Fatal(err)
	}
	if _, _, err := database.GetSession(keep, t0); err != nil {
		t.Errorf("kept session removed: %v", err)
	}
	if _, _, err := database.GetSession(drop, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("other session of the user survived (err=%v)", err)
	}
	if _, _, err := database.GetSession(frank, t0); err != nil {
		t.Errorf("another user's session was removed: %v", err)
	}
	if err := database.SetPassword(u.ID, "third-hash", nil); err != nil {
		t.Fatal(err)
	}
	if _, _, err := database.GetSession(keep, t0); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("SetPassword(nil) kept a session (err=%v)", err)
	}
}

func TestPurgeSessionsRemovesOnlyExpiredOnes(t *testing.T) {
	database, path := openTestDB(t)
	u := mustUser(t, database, "gina", models.RoleUser)
	mustSession(t, database, "old", u.ID, t0.Add(time.Hour))
	live := mustSession(t, database, "live", u.ID, t0.Add(3*time.Hour))
	if err := database.PurgeSessions(t0.Add(2 * time.Hour)); err != nil {
		t.Fatal(err)
	}
	if n := countRows(t, rawDB(t, path), "SELECT COUNT(*) FROM sessions"); n != 1 {
		t.Errorf("%d sessions remain, want 1", n)
	}
	if _, _, err := database.GetSession(live, t0.Add(2*time.Hour)); err != nil {
		t.Errorf("live session purged: %v", err)
	}
}

func TestSetPassword(t *testing.T) {
	database, _ := openTestDB(t)
	u := mustUser(t, database, "hank", models.RoleUser)
	if err := database.SetPassword(u.ID, "new-hash", nil); err != nil {
		t.Fatal(err)
	}
	if _, hash, _ := database.GetUserCredentials("hank"); hash != "new-hash" {
		t.Errorf("hash = %q, want new-hash", hash)
	}
	if err := database.SetPassword(9999, "x", nil); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("SetPassword for an unknown user: err=%v, want sql.ErrNoRows", err)
	}
}

// An upgrade of the hash of a password that was changed meanwhile must not
// bring the old password back.
func TestUpgradePasswordHashLeavesANewerPasswordAlone(t *testing.T) {
	database, _ := openTestDB(t)
	u := mustUser(t, database, "ivan", models.RoleUser)
	if err := database.UpgradePasswordHash(u.ID, "hash-of-ivan", "stronger-hash-of-ivan"); err != nil {
		t.Fatal(err)
	}
	if _, hash, _ := database.GetUserCredentials("ivan"); hash != "stronger-hash-of-ivan" {
		t.Errorf("hash = %q, want the upgraded one", hash)
	}
	if err := database.SetPassword(u.ID, "hash-of-new-password", nil); err != nil {
		t.Fatal(err)
	}
	if err := database.UpgradePasswordHash(u.ID, "stronger-hash-of-ivan", "rehash-of-old-password"); !errors.Is(err, ErrPasswordChanged) {
		t.Errorf("UpgradePasswordHash after a change: err=%v, want ErrPasswordChanged", err)
	}
	if _, hash, _ := database.GetUserCredentials("ivan"); hash != "hash-of-new-password" {
		t.Errorf("hash = %q, want the new password's", hash)
	}
}

// A sign-in that checked the old password stores nothing once the password has
// changed: no session, no challenge.
func TestASignInThatCheckedTheOldPasswordStoresNothing(t *testing.T) {
	e := newMFAEnv(t)
	plain := mustUser(t, e.db, "june", models.RoleUser)
	if err := e.db.SetPassword(plain.ID, "hash-of-june-2", nil); err != nil {
		t.Fatal(err)
	}
	s := NewSession{TokenHash: tokenHash("late"), UserID: plain.ID, CreatedAt: e.now, ExpiresAt: e.now.Add(time.Hour)}
	if ok, err := e.db.CreatePasswordSession(s, "hash-of-june"); ok || !errors.Is(err, ErrPasswordChanged) {
		t.Errorf("CreatePasswordSession with the old hash = %v, %v, want false and ErrPasswordChanged", ok, err)
	}
	if _, _, err := e.db.GetSession(tokenHash("late"), e.now); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("a session was stored for the old password (err=%v)", err)
	}

	e.enroll()
	if err := e.db.SetPassword(e.user.ID, "hash-of-alice-2", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.CreateMFAChallenge(tokenHash("late-chal"), e.user.ID, "hash-of-alice", e.now); !errors.Is(err, ErrPasswordChanged) {
		t.Errorf("CreateMFAChallenge with the old hash: err=%v, want ErrPasswordChanged", err)
	}
	if _, _, err := e.db.VerifyMFAChallenge(tokenHash("late-chal"), e.code(), e.now, e.open, e.anySession()); !errors.Is(err, ErrMFAChallengeInvalid) {
		t.Errorf("the refused challenge can be answered: err=%v", err)
	}
}

// A sign-in that read the account before it was disabled stores nothing once
// it is: no session to come back when the account is enabled again, and no
// challenge.
func TestASignInThatReadTheAccountBeforeItWasDisabledStoresNothing(t *testing.T) {
	e := newMFAEnv(t)
	plain := mustUser(t, e.db, "june", models.RoleUser)
	if err := e.db.SetUserDisabled(plain.ID, true, e.now); err != nil {
		t.Fatal(err)
	}
	s := NewSession{TokenHash: tokenHash("late"), UserID: plain.ID, CreatedAt: e.now, ExpiresAt: e.now.Add(time.Hour)}
	if ok, err := e.db.CreatePasswordSession(s, "hash-of-june"); ok || !errors.Is(err, ErrPasswordChanged) {
		t.Errorf("CreatePasswordSession for a disabled account = %v, %v, want false and ErrPasswordChanged", ok, err)
	}
	if err := e.db.SetUserDisabled(plain.ID, false, e.now); err != nil {
		t.Fatal(err)
	}
	if _, _, err := e.db.GetSession(tokenHash("late"), e.now); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("enabling the account again brought back a session (err=%v)", err)
	}

	e.enroll()
	if err := e.db.SetUserDisabled(e.user.ID, true, e.now); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.CreateMFAChallenge(tokenHash("late-chal"), e.user.ID, "hash-of-alice", e.now); !errors.Is(err, ErrPasswordChanged) {
		t.Errorf("CreateMFAChallenge for a disabled account: err=%v, want ErrPasswordChanged", err)
	}
}

// A sign-in waiting for its code when the password changes is over: the code
// no longer gets it a session.
func TestSetPasswordEndsTheSignInsWaitingForACode(t *testing.T) {
	e := newMFAEnv(t)
	e.enroll()
	chal := e.challengeFor("waiting")
	if err := e.db.SetPassword(e.user.ID, "hash-of-alice-2", nil); err != nil {
		t.Fatal(err)
	}
	session := e.anySession()
	if _, _, err := e.db.VerifyMFAChallenge(chal, e.code(), e.now, e.open, session); !errors.Is(err, ErrMFAChallengeInvalid) {
		t.Errorf("VerifyMFAChallenge after a new password: err=%v, want ErrMFAChallengeInvalid", err)
	}
	if _, _, err := e.db.GetSession(session.TokenHash, e.now); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("the waiting sign-in got a session after the password changed (err=%v)", err)
	}
}

func TestListUsersCountsOwnedPlaylists(t *testing.T) {
	database, _ := openTestDB(t)
	a := mustAdmin(t, database, "owner")
	b := mustUser(t, database, "bea", models.RoleUser)
	for _, name := range []string{"One", "Two"} {
		if _, err := database.CreatePlaylist(b.ID, name); err != nil {
			t.Fatal(err)
		}
	}
	users, err := database.ListUsers()
	if err != nil || len(users) != 2 {
		t.Fatalf("ListUsers = %+v, %v", users, err)
	}
	if users[0].ID != a.ID || users[0].PlaylistCount != 0 || users[1].ID != b.ID || users[1].PlaylistCount != 2 {
		t.Errorf("ListUsers = %+v, want owner(0 playlists) then bea(2)", users)
	}
}

func TestPlaylistNamesAreUniquePerOwner(t *testing.T) {
	database, _ := openTestDB(t)
	a := mustUser(t, database, "ann", models.RoleUser)
	b := mustUser(t, database, "ben", models.RoleUser)
	idA, err := database.CreatePlaylist(a.ID, "Favourites")
	if err != nil {
		t.Fatal(err)
	}
	idB, err := database.CreatePlaylist(b.ID, "Favourites")
	if err != nil || idB == idA {
		t.Fatalf("two users each creating Favourites: id=%d err=%v", idB, err)
	}
	if _, err := database.CreatePlaylist(a.ID, "Favourites"); !errors.Is(err, ErrPlaylistExists) {
		t.Errorf("same owner, same name: err=%v, want ErrPlaylistExists", err)
	}
	if id, err := database.CreatePlaylist(9999, "Orphan"); err == nil || errors.Is(err, ErrPlaylistExists) || id != 0 {
		t.Errorf("creating a playlist for a missing owner: id=%d err=%v, want a foreign key error", id, err)
	}
}

func TestScannedPlaylistsAreSystemPlaylists(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	u := mustUser(t, database, "ivy", models.RoleUser)
	userList, err := database.CreatePlaylist(u.ID, "Audiobooks")
	if err != nil {
		t.Fatal(err)
	}

	nt := track("/music/a.mp3")
	nt.Playlists = []string{"Audiobooks", "2021-2026"}
	if _, _, err := database.InsertTrack(nt); err != nil {
		t.Fatal(err)
	}
	var kind string
	var owner sql.NullInt64
	if err := conn.QueryRow("SELECT kind, owner_id FROM playlists WHERE name = '2021-2026'").Scan(&kind, &owner); err != nil || kind != "system" || owner.Valid {
		t.Errorf("auto playlist kind=%q owner=%v err=%v, want system with no owner", kind, owner, err)
	}
	// The user's own Audiobooks playlist is not the auto one.
	if n := countRows(t, conn, "SELECT COUNT(*) FROM playlists WHERE name = 'Audiobooks'"); n != 2 {
		t.Errorf("%d playlists named Audiobooks, want the user's and the system one", n)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = "+strconv.FormatInt(userList, 10)); n != 0 {
		t.Errorf("a scanned track landed in the user's own playlist")
	}
}

func TestInviteLifecycle(t *testing.T) {
	database, path := openTestDB(t)
	admin := mustAdmin(t, database, "owner")
	h := tokenHash("invite-code")
	inv, err := database.CreateInvite(NewInvite{CodeHash: h, Role: models.RoleUser, CreatedBy: admin.ID, CreatedAt: t0, ExpiresAt: t0.Add(24 * time.Hour)})
	if err != nil || inv.ID == 0 || inv.Role != models.RoleUser || inv.CreatedBy != admin.ID {
		t.Fatalf("CreateInvite = %+v, %v", inv, err)
	}
	var stored []byte
	if err := rawDB(t, path).QueryRow("SELECT code_hash FROM invites").Scan(&stored); err != nil || !bytes.Equal(stored, h) {
		t.Errorf("invite stored as %x (err %v), want only the hash %x", stored, err, h)
	}

	list, err := database.ListInvites(t0.Add(time.Hour))
	if err != nil || len(list) != 1 || list[0].ID != inv.ID {
		t.Errorf("ListInvites = %+v, %v", list, err)
	}
	if list, _ := database.ListInvites(t0.Add(25 * time.Hour)); len(list) != 0 {
		t.Errorf("ListInvites lists an expired invite: %+v", list)
	}

	user, err := database.RedeemInvite(h, "newbie", "pw-hash", t0.Add(time.Hour))
	if err != nil || user.Username != "newbie" || user.Role != models.RoleUser {
		t.Fatalf("RedeemInvite = %+v, %v", user, err)
	}
	if _, err := database.RedeemInvite(h, "another", "pw-hash", t0.Add(time.Hour)); !errors.Is(err, ErrInviteInvalid) {
		t.Errorf("second redeem: err=%v, want ErrInviteInvalid", err)
	}
	if _, _, err := database.GetUserCredentials("another"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("a user was created from a used invite")
	}
}

func TestInviteRoleAndExpiry(t *testing.T) {
	database, _ := openTestDB(t)
	admin := mustAdmin(t, database, "owner")
	adminInvite := tokenHash("admin-invite")
	if _, err := database.CreateInvite(NewInvite{CodeHash: adminInvite, Role: models.RoleAdmin, CreatedBy: admin.ID, CreatedAt: t0, ExpiresAt: t0.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	if _, err := database.RedeemInvite(adminInvite, "late", "h", t0.Add(time.Hour)); !errors.Is(err, ErrInviteInvalid) {
		t.Errorf("redeeming at the expiry instant: err=%v, want ErrInviteInvalid", err)
	}
	u, err := database.RedeemInvite(adminInvite, "second-admin", "h", t0.Add(time.Minute))
	if err != nil || u.Role != models.RoleAdmin {
		t.Errorf("redeeming an admin invite = %+v, %v, want an admin", u, err)
	}
	if _, err := database.RedeemInvite(tokenHash("never issued"), "x", "h", t0); !errors.Is(err, ErrInviteInvalid) {
		t.Errorf("redeeming an unknown code: err=%v, want ErrInviteInvalid", err)
	}
}

func TestInviteSurvivesATakenUsername(t *testing.T) {
	database, _ := openTestDB(t)
	admin := mustAdmin(t, database, "owner")
	h := tokenHash("code")
	if _, err := database.CreateInvite(NewInvite{CodeHash: h, Role: models.RoleUser, CreatedBy: admin.ID, CreatedAt: t0, ExpiresAt: t0.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	if _, err := database.RedeemInvite(h, "OWNER", "h", t0); !errors.Is(err, ErrUserExists) {
		t.Fatalf("redeem with a taken name: err=%v, want ErrUserExists", err)
	}
	if _, err := database.RedeemInvite(h, "fresh-name", "h", t0); err != nil {
		t.Errorf("the invite was consumed by a failed attempt: %v", err)
	}
}

func TestInviteRedeemRaceHasOneWinner(t *testing.T) {
	database, _ := openTestDB(t)
	admin := mustAdmin(t, database, "owner")
	h := tokenHash("code")
	if _, err := database.CreateInvite(NewInvite{CodeHash: h, Role: models.RoleUser, CreatedBy: admin.ID, CreatedAt: t0, ExpiresAt: t0.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	var wins atomic.Int32
	var wg sync.WaitGroup
	for i := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := database.RedeemInvite(h, "user"+string(rune('a'+i)), "h", t0); err == nil {
				wins.Add(1)
			}
		}()
	}
	wg.Wait()
	if wins.Load() != 1 {
		t.Errorf("%d concurrent redemptions succeeded, want exactly 1", wins.Load())
	}
}

func TestDeleteInvite(t *testing.T) {
	database, _ := openTestDB(t)
	admin := mustAdmin(t, database, "owner")
	inv, err := database.CreateInvite(NewInvite{CodeHash: tokenHash("c"), Role: models.RoleUser, CreatedBy: admin.ID, CreatedAt: t0, ExpiresAt: t0.Add(time.Hour)})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.DeleteInvite(inv.ID); err != nil {
		t.Fatal(err)
	}
	if err := database.DeleteInvite(inv.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("deleting a missing invite: err=%v, want sql.ErrNoRows", err)
	}
	if _, err := database.RedeemInvite(tokenHash("c"), "x", "h", t0); !errors.Is(err, ErrInviteInvalid) {
		t.Errorf("a revoked invite can still be redeemed (err=%v)", err)
	}
}

func playlistNames(lists []models.Playlist) []string {
	names := make([]string, len(lists))
	for i, p := range lists {
		names[i] = p.Name
	}
	return names
}

// A user's playlists are their own and the shared system ones, in name order.
// A playlist without an owner that is not a system playlist (the single-user
// releases made those, and the first admin adopts them) belongs to no one yet.
func TestGetPlaylistsReturnsTheUsersOwnAndTheSystemOnes(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	ann := mustUser(t, database, "ann", models.RoleUser)
	ben := mustUser(t, database, "ben", models.RoleUser)
	if _, err := database.CreatePlaylist(ann.ID, "Gym"); err != nil {
		t.Fatal(err)
	}
	if _, err := database.CreatePlaylist(ben.ID, "Commute"); err != nil {
		t.Fatal(err)
	}
	if _, err := database.CreatePlaylist(ben.ID, "Gym"); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Exec("INSERT INTO playlists (name) VALUES ('Unadopted')"); err != nil {
		t.Fatal(err)
	}
	nt := track("/music/a.mp3")
	nt.Playlists = []string{"2021-2026"}
	if _, _, err := database.InsertTrack(nt); err != nil {
		t.Fatal(err)
	}

	for _, tc := range []struct {
		who  string
		id   int64
		want []string
	}{
		{"ann", ann.ID, []string{"2021-2026", "Gym"}},
		{"ben", ben.ID, []string{"2021-2026", "Commute", "Gym"}},
		{"a user that does not exist", 9999, []string{"2021-2026"}},
	} {
		lists, err := database.GetPlaylists(tc.id)
		if err != nil {
			t.Fatalf("GetPlaylists(%s): %v", tc.who, err)
		}
		if got := playlistNames(lists); !slices.Equal(got, tc.want) {
			t.Errorf("GetPlaylists(%s) = %v, want %v", tc.who, got, tc.want)
		}
		for _, p := range lists {
			if p.Name == "2021-2026" && p.TrackCount != 1 {
				t.Errorf("GetPlaylists(%s): the system playlist counts %d tracks, want 1", tc.who, p.TrackCount)
			}
		}
	}
}

func TestPlaylistAccess(t *testing.T) {
	database, path := openTestDB(t)
	conn := rawDB(t, path)
	ann := mustUser(t, database, "ann", models.RoleUser)
	ben := mustUser(t, database, "ben", models.RoleUser)
	hers, err := database.CreatePlaylist(ann.ID, "Gym")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Exec("INSERT INTO playlists (name) VALUES ('Unadopted')"); err != nil {
		t.Fatal(err)
	}
	var unadopted int64
	if err := conn.QueryRow("SELECT id FROM playlists WHERE name = 'Unadopted'").Scan(&unadopted); err != nil {
		t.Fatal(err)
	}
	nt := track("/music/a.mp3")
	nt.Playlists = []string{"2021-2026"}
	if _, _, err := database.InsertTrack(nt); err != nil {
		t.Fatal(err)
	}
	shared, err := database.GetPlaylistByName("2021-2026")
	if err != nil {
		t.Fatal(err)
	}

	for _, tc := range []struct {
		name       string
		playlist   int64
		user       int64
		wantSystem bool
		wantHidden bool
	}{
		{"the owner's own playlist", hers, ann.ID, false, false},
		{"someone else's playlist", hers, ben.ID, false, true},
		{"a system playlist, for its first user", shared.ID, ann.ID, true, false},
		{"a system playlist, for another user", shared.ID, ben.ID, true, false},
		{"a playlist nobody owns yet", unadopted, ann.ID, false, true},
		{"a playlist that does not exist", 9999, ann.ID, false, true},
	} {
		system, err := database.PlaylistAccess(tc.playlist, tc.user)
		if tc.wantHidden {
			if !errors.Is(err, sql.ErrNoRows) {
				t.Errorf("%s: err=%v, want sql.ErrNoRows", tc.name, err)
			}
			continue
		}
		if err != nil || system != tc.wantSystem {
			t.Errorf("%s: system=%v err=%v, want system=%v and no error", tc.name, system, err, tc.wantSystem)
		}
	}
}
