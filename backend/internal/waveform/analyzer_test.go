package waveform

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// memStore is an in-memory Store that counts writes.
type memStore struct {
	mu    sync.Mutex
	rows  map[int64]models.Waveform
	saves int
}

func newMemStore() *memStore { return &memStore{rows: map[int64]models.Waveform{}} }

func (s *memStore) GetWaveform(id int64) (models.Waveform, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	w, ok := s.rows[id]
	return w, ok, nil
}

func (s *memStore) SaveWaveform(id int64, w models.Waveform) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.saves++
	s.rows[id] = w
	return nil
}

func (s *memStore) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.rows)
}

// flatPeaks is a decoder result: Points values, all v.
func flatPeaks(v byte) []byte { return bytes.Repeat([]byte{v}, Points) }

// countingDecoder returns flatPeaks(7) and counts calls.
type countingDecoder struct{ calls atomic.Int32 }

func (d *countingDecoder) decode(context.Context, string) ([]byte, error) {
	d.calls.Add(1)
	return flatPeaks(7), nil
}

func src(id int64) Source {
	return Source{TrackID: id, Path: "/music/a.mp3", Size: 1000, ModTime: 42}
}

// analyzer returns an analyser whose decoder is d, with a decoder that
// reports available.
func analyzer(t *testing.T, store Store, decode DecodeFunc, opts ...Option) *Analyzer {
	t.Helper()
	all := append([]Option{WithDecoder(decode)}, opts...)
	return New(context.Background(), store, "ffmpeg", all...)
}

func TestGetComputesOnceAndStores(t *testing.T) {
	store := newMemStore()
	d := &countingDecoder{}
	a := analyzer(t, store, d.decode)

	first := a.Get(context.Background(), src(1))
	if first.Status != Ready || len(first.Peaks) != Points {
		t.Fatalf("first = %+v, want ready with %d peaks", first, Points)
	}
	second := a.Get(context.Background(), src(1))
	if second.Status != Ready || !bytes.Equal(second.Peaks, first.Peaks) {
		t.Fatalf("second = %+v, want the same ready peaks", second)
	}
	if n := d.calls.Load(); n != 1 {
		t.Fatalf("decoder ran %d times, want 1", n)
	}
	if store.count() != 1 {
		t.Fatalf("store has %d rows, want 1", store.count())
	}
}

func TestStoredPeaksSurviveARestart(t *testing.T) {
	store := newMemStore()
	d1 := &countingDecoder{}
	analyzer(t, store, d1.decode).Get(context.Background(), src(1))

	// A new analyser over the same store is a server restart.
	d2 := &countingDecoder{}
	got := analyzer(t, store, d2.decode).Get(context.Background(), src(1))
	if got.Status != Ready || len(got.Peaks) != Points {
		t.Fatalf("after restart = %+v, want ready", got)
	}
	if n := d2.calls.Load(); n != 0 {
		t.Fatalf("decoder ran %d times after a restart, want 0", n)
	}
}

func TestConcurrentRequestsComputeOnce(t *testing.T) {
	store := newMemStore()
	release := make(chan struct{})
	var calls atomic.Int32
	decode := func(ctx context.Context, _ string) ([]byte, error) {
		calls.Add(1)
		select {
		case <-release:
			return flatPeaks(9), nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	a := analyzer(t, store, decode, WithWait(10*time.Second))

	const n = 20
	results := make([]Result, n)
	var wg sync.WaitGroup
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = a.Get(context.Background(), src(1))
		}()
	}
	// Give every request time to join the one analysis, then finish it.
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()

	for i, r := range results {
		if r.Status != Ready || len(r.Peaks) != Points {
			t.Fatalf("request %d = %+v, want ready", i, r)
		}
	}
	if c := calls.Load(); c != 1 {
		t.Fatalf("decoder ran %d times for %d concurrent requests, want 1", c, n)
	}
	if store.saves != 1 {
		t.Fatalf("stored %d times, want 1", store.saves)
	}
}

func TestPendingWhileAnalysingThenReady(t *testing.T) {
	store := newMemStore()
	release := make(chan struct{})
	decode := func(ctx context.Context, _ string) ([]byte, error) {
		select {
		case <-release:
			return flatPeaks(3), nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	a := analyzer(t, store, decode, WithWait(10*time.Millisecond))

	if got := a.Get(context.Background(), src(1)); got.Status != Pending || got.Peaks != nil {
		t.Fatalf("while analysing = %+v, want pending with no peaks", got)
	}
	close(release)
	deadline := time.Now().Add(5 * time.Second)
	for {
		got := a.Get(context.Background(), src(1))
		if got.Status == Ready {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("never became ready; last %+v", got)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestFailureIsStoredAndNotRetried(t *testing.T) {
	store := newMemStore()
	var calls atomic.Int32
	decode := func(context.Context, string) ([]byte, error) {
		calls.Add(1)
		return nil, fmt.Errorf("%w: invalid data found when processing input", ErrUndecodable)
	}
	a := analyzer(t, store, decode)

	if got := a.Get(context.Background(), src(1)); got.Status != Failed || got.Peaks != nil {
		t.Fatalf("first = %+v, want failed with no peaks", got)
	}
	if got := a.Get(context.Background(), src(1)); got.Status != Failed {
		t.Fatalf("second = %+v, want failed", got)
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("decoder ran %d times for a corrupt file, want 1", n)
	}
	w, ok, _ := store.GetWaveform(1)
	if !ok || w.Peaks != nil || w.Failure == "" {
		t.Fatalf("stored row = %+v, ok %v; want a failure record", w, ok)
	}
}

func TestATimeoutOrReadErrorIsPendingAndTriedAgain(t *testing.T) {
	for _, fail := range []error{
		fmt.Errorf("ffmpeg: %w", context.DeadlineExceeded),
		errors.New("open /music/a.mp3: input/output error"),
	} {
		t.Run(fail.Error(), func(t *testing.T) {
			store := newMemStore()
			var calls atomic.Int32
			decode := func(context.Context, string) ([]byte, error) {
				if calls.Add(1) == 1 {
					return nil, fail
				}
				return flatPeaks(7), nil
			}
			a := analyzer(t, store, decode)
			if got := a.Get(context.Background(), src(1)); got.Status != Pending {
				t.Fatalf("first = %+v, want pending", got)
			}
			if store.count() != 0 {
				t.Fatal("a passing failure was stored as the file's result")
			}
			if got := a.Get(context.Background(), src(1)); got.Status != Ready {
				t.Fatalf("second = %+v, want ready once the decode works", got)
			}
		})
	}
}

func TestTailWriterKeepsOnlyTheEndOfALongOutput(t *testing.T) {
	var w tailWriter
	for i := 0; i < 1000; i++ {
		fmt.Fprintf(&w, "line %04d\n", i)
	}
	if len(w.buf) != stderrLimit {
		t.Fatalf("kept %d bytes, want %d", len(w.buf), stderrLimit)
	}
	if !strings.HasSuffix(string(w.buf), "line 0999\n") {
		t.Fatalf("kept %q, want the last lines", w.buf)
	}
}

func TestNoAudioIsAFailure(t *testing.T) {
	store := newMemStore()
	decode := func(context.Context, string) ([]byte, error) { return nil, ErrNoAudio }
	if got := analyzer(t, store, decode).Get(context.Background(), src(1)); got.Status != Failed {
		t.Fatalf("got %+v, want failed", got)
	}
}

func TestChangedFileIsAnalysedAgain(t *testing.T) {
	store := newMemStore()
	d := &countingDecoder{}
	a := analyzer(t, store, d.decode)
	a.Get(context.Background(), src(1))

	changed := src(1)
	changed.Size++
	if got := a.Get(context.Background(), changed); got.Status != Ready {
		t.Fatalf("changed file = %+v, want ready", got)
	}
	if n := d.calls.Load(); n != 2 {
		t.Fatalf("decoder ran %d times, want 2 after the file changed", n)
	}
}

func TestMissingFFmpegIsUnavailableAndStoresNothing(t *testing.T) {
	store := newMemStore()
	a := New(context.Background(), store, "tempo-no-such-ffmpeg-binary")
	got := a.Get(context.Background(), src(1))
	if got.Status != Unavailable || got.Peaks != nil {
		t.Fatalf("got %+v, want unavailable", got)
	}
	if store.count() != 0 || store.saves != 0 {
		t.Fatal("an unavailable result was stored; it must be retried once ffmpeg exists")
	}
}

func TestNilAnalyzerIsUnavailable(t *testing.T) {
	var a *Analyzer
	if got := a.Get(context.Background(), src(1)); got.Status != Unavailable {
		t.Fatalf("nil analyser = %+v, want unavailable", got)
	}
}

func TestCancelledAnalysisIsNotStored(t *testing.T) {
	store := newMemStore()
	started := make(chan struct{})
	ctx, cancel := context.WithCancel(context.Background())
	decode := func(c context.Context, _ string) ([]byte, error) {
		close(started)
		<-c.Done()
		return nil, c.Err()
	}
	a := New(ctx, store, "ffmpeg", WithDecoder(decode), WithWait(10*time.Second))
	done := make(chan Result, 1)
	go func() { done <- a.Get(context.Background(), src(1)) }()
	<-started
	cancel() // server shutdown

	select {
	case got := <-done:
		if got.Status == Ready {
			t.Fatalf("got %+v after shutdown, want no result", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Get did not return after shutdown")
	}
	if store.count() != 0 {
		t.Fatal("an interrupted analysis was stored as a result")
	}
}

func TestSecondDistinctTrackRunsItsOwnAnalysis(t *testing.T) {
	store := newMemStore()
	d := &countingDecoder{}
	a := analyzer(t, store, d.decode)
	a.Get(context.Background(), src(1))
	a.Get(context.Background(), src(2))
	if n := d.calls.Load(); n != 2 {
		t.Fatalf("decoder ran %d times for two tracks, want 2", n)
	}
}
