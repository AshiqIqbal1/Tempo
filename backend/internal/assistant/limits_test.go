package assistant

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func newFakeClock(t time.Time) *fakeClock { return &fakeClock{t: t} }

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

// Sleep moves the clock instead of waiting, and records what was asked.
func (c *fakeClock) Sleep(sleeps *[]time.Duration) func(context.Context, time.Duration) error {
	return func(ctx context.Context, d time.Duration) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		*sleeps = append(*sleeps, d)
		c.Advance(d)
		return nil
	}
}

var noon = time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)

func asError(t *testing.T, err error) *Error {
	t.Helper()
	var ae *Error
	if !errors.As(err, &ae) {
		t.Fatalf("error %v is not an *assistant.Error", err)
	}
	return ae
}

// Criterion: per-user limits (12 a minute, 150 a day, 2 in flight).
func TestLimiterAllowsTwelveRequestsAMinute(t *testing.T) {
	clock := newFakeClock(noon)
	l := newLimiter(DefaultLimits(), clock.Now)
	for i := 0; i < 12; i++ {
		release, _, err := l.Admit(1)
		if err != nil {
			t.Fatalf("request %d refused: %v", i+1, err)
		}
		release()
	}
	_, _, err := l.Admit(1)
	ae := asError(t, err)
	if ae.Status != http.StatusTooManyRequests || ae.Code != "rate_limited" {
		t.Errorf("13th request: %d %s, want 429 rate_limited", ae.Status, ae.Code)
	}
	if ae.RetryAfter <= 0 || ae.RetryAfter > time.Minute {
		t.Errorf("RetryAfter = %v, want up to a minute", ae.RetryAfter)
	}

	// Another user is not affected, and the window slides.
	if release, _, err := l.Admit(2); err != nil {
		t.Errorf("user 2 refused: %v", err)
	} else {
		release()
	}
	clock.Advance(61 * time.Second)
	if release, _, err := l.Admit(1); err != nil {
		t.Errorf("after a minute: %v", err)
	} else {
		release()
	}
}

func TestLimiterAllowsOneHundredFiftyRequestsADay(t *testing.T) {
	clock := newFakeClock(noon)
	limits := DefaultLimits()
	limits.PerMinute = 1000 // isolate the daily limit
	l := newLimiter(limits, clock.Now)
	for i := 0; i < 150; i++ {
		release, _, err := l.Admit(7)
		if err != nil {
			t.Fatalf("request %d refused: %v", i+1, err)
		}
		release()
		clock.Advance(time.Minute)
	}
	_, _, err := l.Admit(7)
	ae := asError(t, err)
	if ae.Status != http.StatusTooManyRequests || ae.Code != "rate_limited" {
		t.Fatalf("151st request: %d %s, want 429 rate_limited", ae.Status, ae.Code)
	}
	if ae.RetryAfter < time.Hour {
		t.Errorf("RetryAfter = %v, want hours until the oldest request leaves the day", ae.RetryAfter)
	}
	clock.Advance(24 * time.Hour)
	if release, _, err := l.Admit(7); err != nil {
		t.Errorf("a day later: %v", err)
	} else {
		release()
	}
}

func TestLimiterAllowsTwoInFlight(t *testing.T) {
	clock := newFakeClock(noon)
	l := newLimiter(DefaultLimits(), clock.Now)
	r1, _, err := l.Admit(1)
	if err != nil {
		t.Fatal(err)
	}
	r2, _, err := l.Admit(1)
	if err != nil {
		t.Fatal(err)
	}
	_, _, err = l.Admit(1)
	if ae := asError(t, err); ae.Status != http.StatusTooManyRequests {
		t.Errorf("third in flight: status %d, want 429", ae.Status)
	}
	if release, _, err := l.Admit(2); err != nil {
		t.Errorf("another user's request refused: %v", err)
	} else {
		release()
	}
	r1()
	r1() // releasing twice must not free a second slot
	r3, _, err := l.Admit(1)
	if err != nil {
		t.Fatalf("after one finished: %v", err)
	}
	if _, _, err := l.Admit(1); err == nil {
		t.Error("a double release freed two slots")
	}
	r2()
	r3()
}

// Criterion: the free daily quota resets at 00:00 Pacific.
func TestPacificResetIsTheNextMidnightInLosAngeles(t *testing.T) {
	tests := []struct {
		name      string
		now       time.Time
		wantDay   string
		wantReset time.Time
	}{
		{"winter afternoon", time.Date(2026, 12, 4, 21, 0, 0, 0, time.UTC), "2026-12-04", time.Date(2026, 12, 5, 8, 0, 0, 0, time.UTC)},
		{"just before reset", time.Date(2026, 12, 5, 7, 59, 59, 0, time.UTC), "2026-12-04", time.Date(2026, 12, 5, 8, 0, 0, 0, time.UTC)},
		{"at the reset", time.Date(2026, 12, 5, 8, 0, 0, 0, time.UTC), "2026-12-05", time.Date(2026, 12, 6, 8, 0, 0, 0, time.UTC)},
		{"summer time", time.Date(2026, 7, 1, 12, 0, 0, 0, time.UTC), "2026-07-01", time.Date(2026, 7, 2, 7, 0, 0, 0, time.UTC)},
		{"the day clocks go forward", time.Date(2026, 3, 8, 10, 0, 0, 0, time.UTC), "2026-03-08", time.Date(2026, 3, 9, 7, 0, 0, 0, time.UTC)},
		{"the day clocks go back", time.Date(2026, 11, 1, 10, 0, 0, 0, time.UTC), "2026-11-01", time.Date(2026, 11, 2, 8, 0, 0, 0, time.UTC)},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			day, reset := pacificDay(tc.now)
			if day != tc.wantDay || !reset.Equal(tc.wantReset) {
				t.Errorf("pacificDay(%v) = %s, %v; want %s, %v", tc.now, day, reset, tc.wantDay, tc.wantReset)
			}
		})
	}
}

func openStore(t *testing.T) *db.DB {
	t.Helper()
	store, err := db.New(t.TempDir() + "/tempo.db")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	return store
}

// Criterion: a per-model daily counter that counts every attempt, with a cap
// below the free limit.
func TestQuotaCountsEveryAttemptAndStopsAtTheCap(t *testing.T) {
	store := openStore(t)
	clock := newFakeClock(time.Date(2026, 12, 4, 21, 0, 0, 0, time.UTC))
	q := newQuota(store, "model-a", 3, clock.Now, quiet)
	for i := 1; i <= 3; i++ {
		if err := q.Reserve(context.Background()); err != nil {
			t.Fatalf("attempt %d refused: %v", i, err)
		}
	}
	err := q.Reserve(context.Background())
	ae := asError(t, err)
	if ae.Status != http.StatusTooManyRequests || ae.Code != "quota_exhausted" {
		t.Fatalf("4th attempt: %d %s, want 429 quota_exhausted", ae.Status, ae.Code)
	}
	wantReset := time.Date(2026, 12, 5, 8, 0, 0, 0, time.UTC)
	if !ae.ResetAt.Equal(wantReset) {
		t.Errorf("ResetAt = %v, want %v (00:00 Pacific)", ae.ResetAt, wantReset)
	}
	if ae.RetryAfter != wantReset.Sub(clock.Now()) {
		t.Errorf("RetryAfter = %v, want %v", ae.RetryAfter, wantReset.Sub(clock.Now()))
	}
	if n, _ := store.AssistantAttempts(context.Background(), "2026-12-04", "model-a"); n != 3 {
		t.Errorf("stored attempts = %d, want 3 (a refused attempt is not a call)", n)
	}

	// Another model has its own counter, and a new Pacific day starts again.
	if err := newQuota(store, "model-b", 3, clock.Now, quiet).Reserve(context.Background()); err != nil {
		t.Errorf("another model refused: %v", err)
	}
	clock.Advance(11 * time.Hour) // 08:00 UTC on the 5th
	if err := q.Reserve(context.Background()); err != nil {
		t.Errorf("after the reset: %v", err)
	}
}

func TestQuotaSurvivesARestart(t *testing.T) {
	store := openStore(t)
	clock := newFakeClock(noon)
	q := newQuota(store, "model-a", 2, clock.Now, quiet)
	q.Reserve(context.Background())
	q.Reserve(context.Background())

	restarted := newQuota(store, "model-a", 2, clock.Now, quiet)
	if err := restarted.Reserve(context.Background()); err == nil {
		t.Error("a restart gave the day's calls back")
	}
	if err := restarted.Check(context.Background()); err == nil {
		t.Error("Check did not report the used-up quota")
	}
}

func TestQuotaCheckDoesNotCount(t *testing.T) {
	store := openStore(t)
	q := newQuota(store, "m", 5, newFakeClock(noon).Now, quiet)
	for i := 0; i < 10; i++ {
		if err := q.Check(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if n, _ := store.AssistantAttempts(context.Background(), "2026-12-04", "m"); n != 0 {
		t.Errorf("Check counted %d attempts", n)
	}
}

// Criterion: a per-minute pacer.
func TestPacerWaitsForTheOldestCallToLeaveTheWindow(t *testing.T) {
	clock := newFakeClock(noon)
	var sleeps []time.Duration
	p := newPacer(3, clock.Now, clock.Sleep(&sleeps))
	ctx := context.Background()
	for i := 0; i < 3; i++ {
		if err := p.Wait(ctx, time.Minute); err != nil {
			t.Fatal(err)
		}
		clock.Advance(10 * time.Second)
	}
	if len(sleeps) != 0 {
		t.Fatalf("the first three calls waited: %v", sleeps)
	}
	if err := p.Wait(ctx, time.Minute); err != nil {
		t.Fatal(err)
	}
	if len(sleeps) != 1 || sleeps[0] != 30*time.Second {
		t.Errorf("the 4th call waited %v, want one wait of 30s (the first call was 30s ago)", sleeps)
	}
}

func TestPacerRefusesAWaitLongerThanItMayTake(t *testing.T) {
	clock := newFakeClock(noon)
	var sleeps []time.Duration
	p := newPacer(1, clock.Now, clock.Sleep(&sleeps))
	if err := p.Wait(context.Background(), time.Second); err != nil {
		t.Fatal(err)
	}
	err := p.Wait(context.Background(), 5*time.Second)
	ae := asError(t, err)
	if ae.Code != "assistant_busy" || ae.Status != http.StatusServiceUnavailable || !ae.Retryable || ae.RetryAfter <= 0 {
		t.Errorf("error = %+v, want a retryable 503 assistant_busy with Retry-After", ae)
	}
	if len(sleeps) != 0 {
		t.Errorf("it slept %v before giving up", sleeps)
	}
}

func TestPacerWithoutALimitNeverWaits(t *testing.T) {
	clock := newFakeClock(noon)
	var sleeps []time.Duration
	p := newPacer(0, clock.Now, clock.Sleep(&sleeps))
	for i := 0; i < 100; i++ {
		if err := p.Wait(context.Background(), time.Second); err != nil {
			t.Fatal(err)
		}
	}
	if len(sleeps) != 0 {
		t.Errorf("waited %v", sleeps)
	}
}

func TestPacerWaitStopsWhenTheRequestIsCanceled(t *testing.T) {
	clock := newFakeClock(noon)
	p := newPacer(1, clock.Now, func(ctx context.Context, d time.Duration) error {
		<-ctx.Done()
		return ctx.Err()
	})
	if err := p.Wait(context.Background(), time.Minute); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- p.Wait(ctx, time.Minute) }()
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Errorf("err = %v, want context.Canceled", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Wait ignored the canceled context")
	}
}
