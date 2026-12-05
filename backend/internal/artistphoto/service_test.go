package artistphoto

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// memStore is the database the service needs, in memory.
type memStore struct {
	mu      sync.Mutex
	enabled bool
	targets []models.ArtistGroup
	records map[string]models.ArtistPhoto
	saves   int
}

func newMemStore(names ...string) *memStore {
	s := &memStore{records: map[string]models.ArtistPhoto{}}
	for _, n := range names {
		s.targets = append(s.targets, models.ArtistGroup{Artist: n, TrackCount: 9})
	}
	return s
}

func (s *memStore) ArtistPhotosEnabled() (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.enabled, nil
}

func (s *memStore) SetArtistPhotosEnabled(on bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.enabled = on
	return nil
}

func (s *memStore) ArtistPhotoTargets(minTracks int) ([]models.ArtistGroup, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []models.ArtistGroup
	for _, a := range s.targets {
		if a.TrackCount >= minTracks {
			out = append(out, a)
		}
	}
	return out, nil
}

func (s *memStore) ArtistPhotoRecords() (map[string]models.ArtistPhoto, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make(map[string]models.ArtistPhoto, len(s.records))
	for k, v := range s.records {
		out[k] = v
	}
	return out, nil
}

func (s *memStore) SaveArtistPhoto(p models.ArtistPhoto) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.records[p.Key] = p
	s.saves++
	return nil
}

func (s *memStore) record(name string) (models.ArtistPhoto, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p, ok := s.records[db.ArtistKey(name)]
	return p, ok
}

func (s *memStore) addTarget(name string, tracks int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.targets = append(s.targets, models.ArtistGroup{Artist: name, TrackCount: tracks})
}

// fakeSource is the photo service: it knows some artists, counts every
// question, and can be held up or made to fail.
type fakeSource struct {
	mu       sync.Mutex
	artists  map[string][]Candidate // search term -> candidates
	images   map[string][]byte      // picture address -> bytes
	failFor  map[string]error       // search term -> error
	imgFail  map[string]error       // picture address -> error
	searches []string
	fetches  []string
	gate     chan struct{} // when set, a search waits for it to be closed
	entered  chan struct{} // receives once for each search that has begun
}

func newFakeSource() *fakeSource {
	return &fakeSource{
		artists: map[string][]Candidate{},
		images:  map[string][]byte{},
		failFor: map[string]error{},
		imgFail: map[string]error{},
		entered: make(chan struct{}, 100),
	}
}

func (f *fakeSource) know(t testing.TB, name string, fans int, seed int) Candidate {
	t.Helper()
	url := "https://cdn-images.dzcdn.net/images/artist/" + name + "/500x500-000000-80-0-0.jpg"
	c := Candidate{ID: "id-" + name, Name: name, Fans: fans, PictureURL: url}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.artists[name] = []Candidate{c}
	f.images[url] = jpegBytes(t, 120+seed, 120)
	return c
}

func (f *fakeSource) SearchArtists(ctx context.Context, name string) ([]Candidate, error) {
	f.mu.Lock()
	f.searches = append(f.searches, name)
	gate := f.gate
	err := f.failFor[name]
	cands := f.artists[name]
	f.mu.Unlock()
	f.entered <- struct{}{}
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return cands, err
}

func (f *fakeSource) FetchImage(ctx context.Context, url string) ([]byte, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.fetches = append(f.fetches, url)
	if err := f.imgFail[url]; err != nil {
		return nil, err
	}
	b, ok := f.images[url]
	if !ok {
		return nil, errors.New("not a picture")
	}
	return b, nil
}

func (f *fakeSource) searchCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.searches)
}

func (f *fakeSource) searched(name string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for _, s := range f.searches {
		if s == name {
			n++
		}
	}
	return n
}

func (f *fakeSource) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.searches) + len(f.fetches)
}

type rig struct {
	svc   *Service
	store *memStore
	src   *fakeSource
	dir   string
	clock *fakeClock
}

func newRig(t *testing.T, store *memStore, src *fakeSource) *rig {
	t.Helper()
	clock := newFakeClock()
	dir := filepath.Join(t.TempDir(), "artist-photos")
	svc := New(Options{
		Store:  store,
		Source: src,
		Dir:    dir,
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
		Now:    clock.Now,
	})
	t.Cleanup(svc.Close)
	return &rig{svc: svc, store: store, src: src, dir: dir, clock: clock}
}

// idle waits for a run to finish.
func (r *rig) idle(t *testing.T) Status {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		st, err := r.svc.Status()
		if err != nil {
			t.Fatal(err)
		}
		if !st.Running {
			return st
		}
		if time.Now().After(deadline) {
			t.Fatal("the run did not finish")
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func (r *rig) files(t *testing.T) []string {
	t.Helper()
	entries, err := os.ReadDir(r.dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

func sha(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func TestNothingGoesOutWhileTheSettingIsOff(t *testing.T) {
	store := newMemStore("Adele", "Coldplay")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)

	st, err := r.svc.Status()
	if err != nil || st.Enabled {
		t.Fatalf("Status = %+v, %v, want the setting off on a new server", st, err)
	}
	r.svc.Kick() // a library scan has finished
	if _, err := r.svc.Refresh(); !errors.Is(err, ErrDisabled) {
		t.Errorf("Refresh = %v, want ErrDisabled", err)
	}
	time.Sleep(50 * time.Millisecond) // let a run start if one was going to
	if n := src.callCount(); n != 0 {
		t.Errorf("%d requests went to the photo service while the setting was off", n)
	}
	if got := r.files(t); len(got) != 0 {
		t.Errorf("files written while off: %v", got)
	}
	if store.saves != 0 {
		t.Errorf("%d records written while off", store.saves)
	}
}

func TestTurningTheSettingOnLooksUpEveryArtistAndKeepsThePhotos(t *testing.T) {
	store := newMemStore("Adele", "Coldplay")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	src.know(t, "Coldplay", 2_000_000, 1)
	r := newRig(t, store, src)

	if err := r.svc.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	st := r.idle(t)
	if !st.Enabled || st.Artists != 2 || st.Found != 2 || st.Pending != 0 || st.Missing != 0 {
		t.Errorf("Status = %+v, want 2 artists, 2 found", st)
	}
	for _, name := range []string{"Adele", "Coldplay"} {
		rec, ok := store.record(name)
		if !ok || rec.Hash == "" || rec.SourceID != "id-"+name || rec.Name != name {
			t.Fatalf("record(%s) = %+v, %v", name, rec, ok)
		}
		data, err := r.svc.Photo(rec.Hash)
		if err != nil || sha(data) != rec.Hash {
			t.Errorf("Photo(%s) = %d bytes, %v, want the bytes the hash names", name, len(data), err)
		}
	}
	if len(r.files(t)) != 2 {
		t.Errorf("files = %v, want one for each photo", r.files(t))
	}
	if st.LastRunAt == nil || st.LastError != "" {
		t.Errorf("Status = %+v, want a finished run without an error", st)
	}
	if on, _ := store.ArtistPhotosEnabled(); !on {
		t.Error("the setting was not saved")
	}
}

func TestAMissIsNotLookedUpAgainUntilItIsOld(t *testing.T) {
	store := newMemStore("Mohan", "Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	// Two artists of the same name, neither clearly the one.
	src.artists["Mohan"] = []Candidate{cand("Mohan", 1000), cand("Mohan", 900)}
	r := newRig(t, store, src)
	if err := r.svc.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	st := r.idle(t)
	if st.Found != 1 || st.Missing != 1 || st.Pending != 0 {
		t.Fatalf("Status = %+v, want 1 found and 1 missing", st)
	}
	rec, ok := store.record("Mohan")
	if !ok || rec.Hash != "" {
		t.Fatalf("record(Mohan) = %+v, %v, want a record of the miss", rec, ok)
	}

	// A second refresh asks about nobody: the hit is kept and the miss is cached.
	if started, err := r.svc.Refresh(); err != nil || !started {
		t.Fatalf("Refresh = %v, %v", started, err)
	}
	r.idle(t)
	if src.searched("Mohan") != 1 || src.searched("Adele") != 1 {
		t.Errorf("searches = %v, want each artist asked once", src.searches)
	}

	// Two weeks on, the miss is tried again; the hit is still fresh.
	r.clock.mu.Lock()
	r.clock.now = r.clock.now.Add(missTTL + time.Hour)
	r.clock.mu.Unlock()
	r.svc.Refresh()
	r.idle(t)
	if src.searched("Mohan") != 2 || src.searched("Adele") != 1 {
		t.Errorf("searches = %v, want the miss asked again and the hit not", src.searches)
	}
}

func TestAFoundPhotoIsRefetchedWhenOldOrWhenItsFileIsGone(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	r.idle(t)
	rec, _ := store.record("Adele")

	r.svc.Refresh()
	r.idle(t)
	if src.searched("Adele") != 1 {
		t.Fatalf("a fresh photo was looked up again: %v", src.searches)
	}

	// Someone removed the file: the record is of no use, so look again.
	if err := os.Remove(filepath.Join(r.dir, rec.Hash)); err != nil {
		t.Fatal(err)
	}
	r.svc.Refresh()
	r.idle(t)
	if src.searched("Adele") != 2 {
		t.Fatalf("a photo whose file is gone was not looked up again: %v", src.searches)
	}
	if _, err := r.svc.Photo(rec.Hash); err != nil {
		t.Errorf("the photo was not put back: %v", err)
	}

	// Half a year on, the photo is looked up again, and a changed picture
	// replaces the old one on disk.
	newURL := src.artists["Adele"][0].PictureURL
	src.images[newURL] = jpegBytes(t, 300, 300)
	r.clock.mu.Lock()
	r.clock.now = r.clock.now.Add(foundTTL + time.Hour)
	r.clock.mu.Unlock()
	r.svc.Refresh()
	r.idle(t)
	if src.searched("Adele") != 3 {
		t.Fatalf("an old photo was not looked up again: %v", src.searches)
	}
	now, _ := store.record("Adele")
	if now.Hash == rec.Hash || now.Hash != sha(src.images[newURL]) {
		t.Errorf("hash = %s, want the changed picture's", now.Hash)
	}
	if got := r.files(t); len(got) != 1 || got[0] != now.Hash {
		t.Errorf("files = %v, want only the new photo", got)
	}
}

func TestAFailureIsNotRememberedAsAMiss(t *testing.T) {
	store := newMemStore("Adele", "Coldplay")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	src.know(t, "Coldplay", 2_000_000, 1)
	src.failFor["Coldplay"] = ErrTransient
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	st := r.idle(t)

	if _, ok := store.record("Coldplay"); ok {
		t.Error("an artist the service could not answer for was recorded as a miss")
	}
	if st.Found != 1 || st.Pending != 1 || st.Missing != 0 {
		t.Errorf("Status = %+v, want 1 found and 1 still to do", st)
	}
	// The next refresh tries it again, and now the service answers.
	delete(src.failFor, "Coldplay")
	r.svc.Refresh()
	st = r.idle(t)
	if st.Found != 2 || st.Pending != 0 {
		t.Errorf("Status = %+v, want both found", st)
	}
	if src.searched("Adele") != 1 {
		t.Errorf("Adele was asked %d times, want once", src.searched("Adele"))
	}
}

func TestAPictureThatCannotBeDownloadedIsAMissButANetworkFailureIsNot(t *testing.T) {
	store := newMemStore("Adele", "Coldplay")
	src := newFakeSource()
	a := src.know(t, "Adele", 1_000_000, 0)
	c := src.know(t, "Coldplay", 2_000_000, 1)
	src.imgFail[a.PictureURL] = errors.New("the download is not a picture")
	src.imgFail[c.PictureURL] = ErrTransient
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	r.idle(t)

	if rec, ok := store.record("Adele"); !ok || rec.Hash != "" {
		t.Errorf("record(Adele) = %+v, %v, want a miss: the picture will not be any better next time", rec, ok)
	}
	if _, ok := store.record("Coldplay"); ok {
		t.Error("a network failure while downloading was recorded as a miss")
	}
}

func TestTheRunStopsWhenTheServiceKeepsFailing(t *testing.T) {
	names := []string{"A1x", "A2x", "A3x", "A4x", "A5x", "A6x", "A7x", "A8x"}
	store := newMemStore(names...)
	src := newFakeSource()
	for _, n := range names {
		src.failFor[n] = ErrTransient
	}
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	st := r.idle(t)

	if got := src.searchCount(); got != maxConsecutiveFailures {
		t.Errorf("%d searches, want the run to stop after %d failures in a row", got, maxConsecutiveFailures)
	}
	if st.LastError == "" || st.Pending != len(names) {
		t.Errorf("Status = %+v, want an error and every artist still to do", st)
	}
	if store.saves != 0 {
		t.Errorf("%d records written, want none", store.saves)
	}
}

func TestASuccessBetweenFailuresStartsTheCountAgain(t *testing.T) {
	names := []string{"A1x", "A2x", "A3x", "A4x", "A5x", "A6x", "A7x", "A8x", "A9x"}
	store := newMemStore(names...)
	src := newFakeSource()
	for i, n := range names {
		if i%3 == 2 {
			src.know(t, n, 1_000_000, i)
		} else {
			src.failFor[n] = ErrTransient
		}
	}
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	st := r.idle(t)
	if got := src.searchCount(); got != len(names) || st.Found != 3 {
		t.Errorf("%d searches, %d found, want all %d tried and 3 found", got, st.Found, len(names))
	}
}

func TestKickAndTurningOnReturnAtOnceWhateverTheServiceDoes(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	src.gate = make(chan struct{}) // the service never answers until released
	r := newRig(t, store, src)

	done := make(chan struct{})
	go func() {
		defer close(done)
		r.svc.SetEnabled(true)
		r.svc.Kick()
		r.svc.Kick()
	}()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("turning on or kicking waited for the photo service")
	}
	<-src.entered
	st, _ := r.svc.Status()
	if !st.Running {
		t.Error("Status.Running is false while a lookup is in flight")
	}
	close(src.gate)
	r.idle(t)
}

func TestAKickDuringARunLooksAgainForArtistsAddedMeanwhile(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	src.know(t, "Coldplay", 2_000_000, 1)
	src.gate = make(chan struct{})
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	<-src.entered

	// A scan finishes while the first lookup is held up, and adds an artist.
	store.addTarget("Coldplay", 9)
	r.svc.Kick()
	if started, err := r.svc.Refresh(); err != nil || started {
		t.Errorf("Refresh during a run = %v, %v, want not started: one run at a time", started, err)
	}
	close(src.gate)
	st := r.idle(t)
	if st.Found != 2 {
		t.Errorf("Status = %+v, want the artist added during the run found too", st)
	}
}

func TestTurningTheSettingOffStopsTheRun(t *testing.T) {
	store := newMemStore("Adele", "Coldplay", "Muse")
	src := newFakeSource()
	for i, n := range []string{"Adele", "Coldplay", "Muse"} {
		src.know(t, n, 1_000_000, i)
	}
	src.gate = make(chan struct{})
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	<-src.entered
	if err := r.svc.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	close(src.gate)
	st := r.idle(t)
	if got := src.searchCount(); got != 1 {
		t.Errorf("%d searches after the setting was turned off, want only the one in flight", got)
	}
	if st.Enabled {
		t.Error("Status says the setting is on")
	}
	if _, err := r.svc.Refresh(); !errors.Is(err, ErrDisabled) {
		t.Errorf("Refresh after turning off = %v, want ErrDisabled", err)
	}
}

func TestSpellingsOfOneNameAreLookedUpOnceAndShortNamesNotAtAll(t *testing.T) {
	store := newMemStore("Adele", "adele", "ADELE ", "AC", "?!")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	st := r.idle(t)
	if src.searchCount() != 1 {
		t.Errorf("searches = %v, want one: other spellings share the photo and short names are not sent", src.searches)
	}
	if _, ok := store.record("AC"); ok {
		t.Error("a name too short to trust was recorded")
	}
	if st.Found != 1 {
		t.Errorf("Status = %+v", st)
	}
}

func TestOnlyTheArtistsTheAppListsAreLookedUp(t *testing.T) {
	store := newMemStore("Adele")
	store.addTarget("Barely Known", minTracks-1)
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	r.idle(t)
	if src.searched("Barely Known") != 0 {
		t.Error("an artist below the track minimum was sent to the photo service")
	}
}

func TestTwoArtistsWithTheSamePictureShareOneFile(t *testing.T) {
	store := newMemStore("Adele", "Coldplay")
	src := newFakeSource()
	a := src.know(t, "Adele", 1_000_000, 0)
	c := src.know(t, "Coldplay", 2_000_000, 0)
	src.images[c.PictureURL] = src.images[a.PictureURL]
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	r.idle(t)
	if got := r.files(t); len(got) != 1 {
		t.Errorf("files = %v, want one for two artists with the same picture", got)
	}
}

func TestPhotoOnlyOpensWhatTheCacheHolds(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)
	r.svc.SetEnabled(true)
	r.idle(t)

	if err := os.WriteFile(filepath.Join(filepath.Dir(r.dir), "secret"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, hash := range []string{
		"", "../secret", "..", "../../etc/passwd", strings.Repeat("a", 64), strings.Repeat("A", 64),
		strings.Repeat("a", 63), strings.Repeat("g", 64), "adele",
	} {
		if data, err := r.svc.Photo(hash); !errors.Is(err, ErrNoPhoto) || data != nil {
			t.Errorf("Photo(%q) = %d bytes, %v, want ErrNoPhoto", hash, len(data), err)
		}
	}
}

func TestClosingStopsALookupInFlight(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	src.gate = make(chan struct{}) // never released
	clock := newFakeClock()
	svc := New(Options{
		Store: store, Source: src, Dir: filepath.Join(t.TempDir(), "p"),
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)), Now: clock.Now,
	})
	svc.SetEnabled(true)
	<-src.entered

	closed := make(chan struct{})
	go func() { svc.Close(); close(closed) }()
	select {
	case <-closed:
	case <-time.After(3 * time.Second):
		t.Fatal("Close waited for a lookup that was held up")
	}
	svc.Close() // closing twice is fine
}

func TestTheSettingStartsOnWhenItWasSavedOn(t *testing.T) {
	store := newMemStore("Adele")
	store.enabled = true
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)

	// A restart does not start a run by itself, but the next scan does.
	if st, _ := r.svc.Status(); !st.Enabled {
		t.Fatal("the saved setting was not read")
	}
	r.svc.Kick()
	if st := r.idle(t); st.Found != 1 {
		t.Errorf("Status = %+v, want the kick after a scan to look the artist up", st)
	}
}

func TestPruningLeavesFilesThatAreNotPhotosAlone(t *testing.T) {
	store := newMemStore("Adele")
	src := newFakeSource()
	src.know(t, "Adele", 1_000_000, 0)
	r := newRig(t, store, src)
	if err := os.MkdirAll(r.dir, 0o755); err != nil {
		t.Fatal(err)
	}
	stray := strings.Repeat("c", 64) // a photo no record points at
	for name, content := range map[string]string{"notes.txt": "mine", stray: "old", ".incoming-123": "half"} {
		if err := os.WriteFile(filepath.Join(r.dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	r.svc.SetEnabled(true)
	r.idle(t)

	got := map[string]bool{}
	for _, f := range r.files(t) {
		got[f] = true
	}
	if !got["notes.txt"] {
		t.Error("a file that is not a photo was deleted")
	}
	if got[stray] || got[".incoming-123"] {
		t.Errorf("files = %v, want the unused photo and the partial file removed", got)
	}
	if len(got) != 2 {
		t.Errorf("files = %v, want the note and Adele's photo", got)
	}
}
