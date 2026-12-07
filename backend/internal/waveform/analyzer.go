package waveform

import (
	"context"
	"errors"
	"log/slog"
	"os/exec"
	"sync"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Status is the state of a track's waveform as the API reports it.
type Status string

const (
	// Ready means Peaks holds the waveform.
	Ready Status = "ready"
	// Pending means the analysis is still running; ask again shortly.
	Pending Status = "pending"
	// Failed means the file could not be decoded. It is not retried until
	// the file changes.
	Failed Status = "failed"
	// Unavailable means ffmpeg is not installed, so no analysis can run.
	// Nothing is stored, so the analysis runs once ffmpeg is installed.
	Unavailable Status = "unavailable"
)

// Store keeps finished analyses. *db.DB implements it.
type Store interface {
	GetWaveform(trackID int64) (w models.Waveform, ok bool, err error)
	SaveWaveform(trackID int64, w models.Waveform) error
}

// Source identifies the audio to analyse. Path must be the resolved path of
// a file inside the music folder.
type Source struct {
	TrackID int64
	Path    string
	Size    int64
	ModTime int64 // Unix nanoseconds
}

// Result is what Get returns. Peaks is set only when Status is Ready.
type Result struct {
	Status Status
	Peaks  []byte
}

// DecodeFunc turns the audio file at path into Points peak values. It must
// return ErrNoAudio when the file has no audio, an error wrapping
// ErrUndecodable when the file's contents cannot be decoded, and any other
// error for a failure that may pass, such as a timeout or a read error.
type DecodeFunc func(ctx context.Context, path string) ([]byte, error)

// Option configures an Analyzer.
type Option func(*Analyzer)

// WithDecoder replaces the ffmpeg decoder. Tests use it to avoid ffmpeg.
func WithDecoder(d DecodeFunc) Option {
	return func(a *Analyzer) {
		a.decode = d
		a.available = true
	}
}

// WithWait sets how long Get waits for an analysis before it reports
// Pending. The analysis keeps running after Get returns.
func WithWait(d time.Duration) Option {
	return func(a *Analyzer) { a.wait = d }
}

// defaultWait is long enough for a typical track to decode, so most
// requests get the peaks at once.
const defaultWait = 3 * time.Second

// maxConcurrent bounds how many files are decoded at once, so a library
// scan of waveforms cannot starve playback of CPU.
const maxConcurrent = 2

// analysis is one in-flight decode, shared by every request for its track.
type analysis struct {
	done   chan struct{}
	result Result
}

// flightKey identifies one version of a file. A changed file is a new key.
type flightKey struct {
	track int64
	size  int64
	mtime int64
}

// Analyzer returns waveforms. It decodes each file at most once: concurrent
// requests for the same track share one analysis, and the finished peaks
// are stored, so later requests and restarts read them from the store.
// A nil *Analyzer reports every track as Unavailable.
type Analyzer struct {
	ctx       context.Context
	store     Store
	decode    DecodeFunc
	available bool
	wait      time.Duration
	sem       chan struct{}
	log       *slog.Logger

	mu      sync.Mutex
	flights map[flightKey]*analysis
}

// New returns an Analyzer that stores its results in store. Decoding uses
// the ffmpeg binary named by ffmpeg, found in PATH. When ffmpeg is missing,
// the Analyzer reports Unavailable and nothing is stored. Analyses stop when
// ctx is canceled, and an interrupted analysis is not stored.
func New(ctx context.Context, store Store, ffmpeg string, opts ...Option) *Analyzer {
	a := &Analyzer{
		ctx:     ctx,
		store:   store,
		wait:    defaultWait,
		sem:     make(chan struct{}, maxConcurrent),
		log:     slog.Default().With("component", "waveform"),
		flights: make(map[flightKey]*analysis),
	}
	if path, err := exec.LookPath(ffmpeg); err == nil {
		a.decode = ffmpegDecoder(path)
		a.available = true
	} else {
		a.log.Warn("waveforms disabled: ffmpeg not found", "err", err)
	}
	for _, opt := range opts {
		opt(a)
	}
	return a
}

// Get returns the waveform of src. It answers from the store when the
// analysis exists for this version of the file. Otherwise it starts the
// analysis, or joins the one already running, and waits up to the wait time
// for it. A request that gives up gets Pending; the analysis carries on.
func (a *Analyzer) Get(ctx context.Context, src Source) Result {
	if a == nil || !a.available {
		return Result{Status: Unavailable}
	}
	if w, ok, err := a.store.GetWaveform(src.TrackID); err != nil {
		a.log.Warn("reading a stored waveform", "track_id", src.TrackID, "err", err)
	} else if ok && w.Size == src.Size && w.ModTime == src.ModTime {
		return stored(w)
	}

	f := a.start(src)
	timer := time.NewTimer(a.wait)
	defer timer.Stop()
	select {
	case <-f.done:
		return f.result
	case <-timer.C:
	case <-ctx.Done():
	}
	return Result{Status: Pending}
}

func stored(w models.Waveform) Result {
	if w.Peaks == nil {
		return Result{Status: Failed}
	}
	return Result{Status: Ready, Peaks: w.Peaks}
}

// start returns the analysis of src, starting it unless one is running.
func (a *Analyzer) start(src Source) *analysis {
	key := flightKey{track: src.TrackID, size: src.Size, mtime: src.ModTime}
	a.mu.Lock()
	defer a.mu.Unlock()
	if f, ok := a.flights[key]; ok {
		return f
	}
	f := &analysis{done: make(chan struct{})}
	a.flights[key] = f
	go a.run(key, src, f)
	return f
}

// run decodes src, stores the outcome, then publishes it. The store is
// written before the flight is removed, so a request that arrives after the
// flight ends always finds the stored analysis.
func (a *Analyzer) run(key flightKey, src Source, f *analysis) {
	defer func() {
		a.mu.Lock()
		delete(a.flights, key)
		a.mu.Unlock()
		close(f.done)
	}()

	peaks, err := a.decodeLimited(src.Path)
	switch {
	case err == nil:
		f.result = Result{Status: Ready, Peaks: peaks}
		a.save(src, models.Waveform{Size: src.Size, ModTime: src.ModTime, Peaks: peaks})
	case a.ctx.Err() != nil:
		// Shutdown: nothing is known about the file, so nothing is stored.
		f.result = Result{Status: Pending}
	case errors.Is(err, ErrNoAudio) || errors.Is(err, ErrUndecodable):
		a.log.Warn("waveform analysis failed", "track_id", src.TrackID, "err", err)
		f.result = Result{Status: Failed}
		a.save(src, models.Waveform{Size: src.Size, ModTime: src.ModTime, Failure: failureReason(err)})
	default:
		// A timeout or a read error says nothing lasting about the file, so
		// nothing is stored and the next request tries again.
		a.log.Warn("waveform analysis did not finish", "track_id", src.TrackID, "err", err)
		f.result = Result{Status: Pending}
	}
}

func (a *Analyzer) decodeLimited(path string) ([]byte, error) {
	select {
	case a.sem <- struct{}{}:
	case <-a.ctx.Done():
		return nil, a.ctx.Err()
	}
	defer func() { <-a.sem }()
	return a.decode(a.ctx, path)
}

func (a *Analyzer) save(src Source, w models.Waveform) {
	if err := a.store.SaveWaveform(src.TrackID, w); err != nil {
		a.log.Error("storing a waveform", "track_id", src.TrackID, "err", err)
	}
}

// failureReason is the short message stored with a failed analysis.
func failureReason(err error) string {
	if errors.Is(err, ErrNoAudio) {
		return ErrNoAudio.Error()
	}
	return "ffmpeg could not decode the file"
}
