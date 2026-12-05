package artistphoto

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var (
	// ErrDisabled is returned for a refresh while the setting is off.
	ErrDisabled = errors.New("artist photos are off")
	// ErrNoPhoto is returned for a hash that names no photo in the cache.
	ErrNoPhoto = errors.New("no such artist photo")
)

const (
	// minTracks is how many tracks an artist needs to be looked up: the same
	// bar as the artist list in the app, so only names people see leave the
	// server.
	minTracks = 5
	// foundTTL and missTTL say how long a result is believed. A photo is
	// fetched again after half a year, in case it changed. An artist with no
	// photo is looked up again after two weeks, so a miss is not repeated at
	// every scan but a photo that appears later is picked up.
	foundTTL = 180 * 24 * time.Hour
	missTTL  = 14 * 24 * time.Hour
	// maxConsecutiveFailures ends a run when the service keeps failing, so a
	// network that is down costs a few requests and not one for every artist.
	maxConsecutiveFailures = 5
)

// Store is what the service needs from the database. *db.DB implements it.
type Store interface {
	ArtistPhotosEnabled() (bool, error)
	SetArtistPhotosEnabled(on bool) error
	ArtistPhotoTargets(minTracks int) ([]models.ArtistGroup, error)
	ArtistPhotoRecords() (map[string]models.ArtistPhoto, error)
	SaveArtistPhoto(p models.ArtistPhoto) error
}

// Source is the outside photo service. *Client implements it.
type Source interface {
	SearchArtists(ctx context.Context, name string) ([]Candidate, error)
	FetchImage(ctx context.Context, url string) ([]byte, error)
}

// Options configures a Service.
type Options struct {
	Store  Store
	Source Source
	// Dir is the folder the photos are kept in, one file for each, named by the
	// SHA-256 of its bytes. It is created when the first photo arrives.
	Dir    string
	Logger *slog.Logger
	// Now is the clock; the default is time.Now.
	Now func() time.Time
}

// Status says what the service is doing and what it has.
type Status struct {
	// Enabled is the admin's setting. While it is false the server makes no
	// request to the photo service at all.
	Enabled bool
	// Running is true while artists are being looked up.
	Running bool
	// Artists is how many artists the app lists, counting each name once.
	Artists int
	// Found, Missing and Pending split Artists: those with a photo, those that
	// were looked up and have none, and those still to look up.
	Found, Missing, Pending int
	// LastRunAt is when the last run ended, and LastError why it stopped early.
	LastRunAt *time.Time
	LastError string
}

// Service looks up the photos of the library's artists at an outside service,
// keeps them on disk, and serves them. It does nothing until it is turned on:
// the setting is off on a new server, and while it is off no request goes out.
// Lookups run on one goroutine of their own, so they never hold up a library
// scan or a request.
type Service struct {
	store  Store
	source Source
	cache  diskCache
	log    *slog.Logger
	now    func() time.Time

	enabled atomic.Bool
	kick    chan struct{}

	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup
	once   sync.Once

	mu        sync.Mutex
	running   bool
	again     bool // a kick came in during the run: look again when it ends
	lastRunAt *time.Time
	lastError string
}

// New returns a Service and starts its goroutine. Close stops it.
func New(opts Options) *Service {
	if opts.Logger == nil {
		opts.Logger = slog.Default()
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}
	ctx, cancel := context.WithCancel(context.Background())
	s := &Service{
		store:  opts.Store,
		source: opts.Source,
		cache:  diskCache{dir: opts.Dir},
		log:    opts.Logger,
		now:    opts.Now,
		kick:   make(chan struct{}, 1),
		ctx:    ctx,
		cancel: cancel,
	}
	if on, err := opts.Store.ArtistPhotosEnabled(); err != nil {
		s.log.Warn("reading the artist photos setting; leaving it off", "error", err)
	} else {
		s.enabled.Store(on)
	}
	s.wg.Add(1)
	go s.loop()
	return s
}

// Close stops a lookup in flight and waits for the goroutine to end. It is
// safe to call more than once.
func (s *Service) Close() {
	s.once.Do(s.cancel)
	s.wg.Wait()
}

// Enabled reports the admin's setting.
func (s *Service) Enabled() bool { return s.enabled.Load() }

// SetEnabled saves the setting. Turning it on starts a run in the background;
// turning it off stops the run after the lookup in flight.
func (s *Service) SetEnabled(on bool) error {
	if err := s.store.SetArtistPhotosEnabled(on); err != nil {
		return err
	}
	s.enabled.Store(on)
	if on {
		s.trigger()
	}
	return nil
}

// Kick asks for a run after something may have added artists, such as a
// library scan. It returns at once, and does nothing while the setting is off.
func (s *Service) Kick() {
	if s.enabled.Load() {
		s.trigger()
	}
}

// Refresh starts a run for the artists that have no photo or an old result. It
// reports whether it started one: false means one is running already. It
// returns ErrDisabled while the setting is off.
func (s *Service) Refresh() (started bool, err error) {
	if !s.enabled.Load() {
		return false, ErrDisabled
	}
	return s.trigger(), nil
}

// trigger starts a run unless one is going, in which case it asks that one to
// look again when it ends.
func (s *Service) trigger() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.running {
		s.again = true
		return false
	}
	s.running = true
	s.kick <- struct{}{} // empty while no run is going, so this never blocks
	return true
}

func (s *Service) loop() {
	defer s.wg.Done()
	for {
		select {
		case <-s.ctx.Done():
			return
		case <-s.kick:
		}
		for {
			err := s.run(s.ctx)
			s.mu.Lock()
			now := s.now()
			s.lastRunAt = &now
			s.lastError = ""
			if err != nil {
				s.lastError = err.Error()
			}
			again := s.again && s.enabled.Load() && s.ctx.Err() == nil
			s.again = false
			s.running = again
			s.mu.Unlock()
			if !again {
				break
			}
		}
	}
}

// keyFor is the record key of an artist, and whether the name is long enough
// to look up at all.
func keyFor(name string) (string, bool) {
	return db.ArtistKey(name), len([]rune(compact(name))) >= minNameLen
}

// fresh reports whether a record is still believed and so needs no lookup.
func (s *Service) fresh(rec models.ArtistPhoto, now time.Time) bool {
	age := now.Sub(rec.CheckedAt)
	if rec.Hash == "" {
		return age < missTTL
	}
	return age < foundTTL && s.cache.has(rec.Hash)
}

// Status reports the setting, the run and how many artists have a photo.
func (s *Service) Status() (Status, error) {
	// Read the run state before the records. A run that has ended by then has
	// saved everything, so the counts below are final. Reading it after would
	// let a run finish in between and report old counts as a finished run.
	s.mu.Lock()
	running, lastRunAt, lastError := s.running, s.lastRunAt, s.lastError
	s.mu.Unlock()

	targets, err := s.store.ArtistPhotoTargets(minTracks)
	if err != nil {
		return Status{}, err
	}
	records, err := s.store.ArtistPhotoRecords()
	if err != nil {
		return Status{}, err
	}
	st := Status{Enabled: s.enabled.Load()}
	now := s.now()
	seen := map[string]bool{}
	for _, t := range targets {
		key, ok := keyFor(t.Artist)
		if !ok || seen[key] {
			continue
		}
		seen[key] = true
		st.Artists++
		switch rec, has := records[key]; {
		case has && s.fresh(rec, now) && rec.Hash != "":
			st.Found++
		case has && s.fresh(rec, now):
			st.Missing++
		default:
			st.Pending++
		}
	}
	st.Running, st.LastRunAt, st.LastError = running, lastRunAt, lastError
	return st, nil
}

// outcome is what one lookup came to.
type outcome int

const (
	outcomeSaved   outcome = iota // a photo was found and kept
	outcomeMiss                   // the artist was looked up and has no photo; the miss is kept
	outcomeFailed                 // the service could not say; nothing is kept
	outcomeStopped                // the setting was turned off or the server is stopping
)

// run looks up every artist that has no fresh result, one at a time.
func (s *Service) run(ctx context.Context) error {
	targets, err := s.store.ArtistPhotoTargets(minTracks)
	if err != nil {
		return err
	}
	records, err := s.store.ArtistPhotoRecords()
	if err != nil {
		return err
	}
	now := s.now()
	seen := map[string]bool{}
	failures := 0
	for _, t := range targets {
		if ctx.Err() != nil || !s.enabled.Load() {
			return nil
		}
		key, ok := keyFor(t.Artist)
		if !ok || seen[key] {
			continue
		}
		seen[key] = true
		if rec, has := records[key]; has && s.fresh(rec, now) {
			continue
		}
		switch out, err := s.lookup(ctx, t.Artist, key); out {
		case outcomeStopped:
			return nil
		case outcomeFailed:
			failures++
			s.log.Warn("artist photo lookup failed", "artist", t.Artist, "error", err)
			if failures >= maxConsecutiveFailures {
				return fmt.Errorf("the photo service is not answering: %w", err)
			}
		default:
			failures = 0
		}
	}
	s.prune()
	return nil
}

// lookup finds the photo of one artist and records the result.
func (s *Service) lookup(ctx context.Context, name, key string) (outcome, error) {
	candidates, err := s.source.SearchArtists(ctx, name)
	if err != nil {
		return stopOrFail(ctx, err)
	}
	if !s.enabled.Load() {
		return outcomeStopped, nil
	}
	rec := models.ArtistPhoto{Key: key, Name: name, CheckedAt: s.now()}
	chosen, ok := Choose(name, candidates)
	if !ok || !hasPicture(chosen.PictureURL) {
		return s.save(rec, outcomeMiss)
	}
	rec.SourceID = chosen.ID
	data, err := s.source.FetchImage(ctx, chosen.PictureURL)
	if err != nil {
		if errors.Is(err, ErrTransient) || ctx.Err() != nil {
			return stopOrFail(ctx, err)
		}
		// The service named a picture that is not usable. Another try will
		// find the same, so it counts as a miss for now.
		s.log.Debug("artist photo is not usable", "artist", name, "error", err)
		return s.save(rec, outcomeMiss)
	}
	if rec.Hash, err = s.cache.put(data); err != nil {
		return outcomeFailed, fmt.Errorf("keeping the photo: %w", err)
	}
	return s.save(rec, outcomeSaved)
}

func (s *Service) save(rec models.ArtistPhoto, out outcome) (outcome, error) {
	if err := s.store.SaveArtistPhoto(rec); err != nil {
		return outcomeFailed, err
	}
	return out, nil
}

func stopOrFail(ctx context.Context, err error) (outcome, error) {
	if ctx.Err() != nil {
		return outcomeStopped, ctx.Err()
	}
	return outcomeFailed, err
}

// prune deletes the photos no record points at, such as the one a refresh
// replaced.
func (s *Service) prune() {
	records, err := s.store.ArtistPhotoRecords()
	if err != nil {
		return
	}
	keep := make(map[string]bool, len(records))
	for _, r := range records {
		if r.Hash != "" {
			keep[r.Hash] = true
		}
	}
	if err := s.cache.prune(keep); err != nil {
		s.log.Warn("removing old artist photos", "error", err)
	}
}

// Photo returns the bytes of the photo with this hash, as the cache holds them.
func (s *Service) Photo(hash string) ([]byte, error) {
	data, err := s.cache.read(hash)
	if err != nil {
		return nil, ErrNoPhoto
	}
	return data, nil
}

// incomingPrefix starts the name of a photo that is still being written.
const incomingPrefix = ".incoming-"

// diskCache keeps photos as files named by the SHA-256 of their bytes.
type diskCache struct{ dir string }

func (c diskCache) path(hash string) string { return filepath.Join(c.dir, hash) }

func (c diskCache) has(hash string) bool {
	if !artwork.ValidHash(hash) {
		return false
	}
	info, err := os.Stat(c.path(hash))
	return err == nil && info.Mode().IsRegular()
}

// put stores the bytes and returns their hash. A photo already there is left
// alone. The file appears whole or not at all.
func (c diskCache) put(data []byte) (string, error) {
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:])
	if c.has(hash) {
		return hash, nil
	}
	if err := os.MkdirAll(c.dir, 0o755); err != nil {
		return "", err
	}
	tmp, err := os.CreateTemp(c.dir, incomingPrefix+"*")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return "", err
	}
	if err := tmp.Close(); err != nil {
		return "", err
	}
	if err := os.Chmod(tmp.Name(), 0o644); err != nil {
		return "", err
	}
	return hash, os.Rename(tmp.Name(), c.path(hash))
}

func (c diskCache) read(hash string) ([]byte, error) {
	if !artwork.ValidHash(hash) {
		return nil, os.ErrNotExist
	}
	f, err := os.Open(c.path(hash))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(io.LimitReader(f, maxImageBytes))
}

// prune removes every photo whose hash is not in keep, and any partial file a
// crash left behind. It touches nothing else, so a folder that holds other
// files loses none of them.
func (c diskCache) prune(keep map[string]bool) error {
	entries, err := os.ReadDir(c.dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var errs []error
	for _, e := range entries {
		name := e.Name()
		ours := artwork.ValidHash(name) || strings.HasPrefix(name, incomingPrefix)
		if e.IsDir() || !ours || keep[name] {
			continue
		}
		if err := os.Remove(filepath.Join(c.dir, e.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}
