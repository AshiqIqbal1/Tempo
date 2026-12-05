package assistant

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// quota is the per-model daily call counter. It counts every attempt at a call,
// including a retry and a call that failed, because the provider counts them
// all. The count is stored per Pacific day, so a restart does not hand the
// day's calls back.
type quota struct {
	store  *db.DB
	model  string
	cap    int
	now    func() time.Time
	logger *slog.Logger

	mu   sync.Mutex
	day  string
	used int
}

func newQuota(store *db.DB, model string, cap int, now func() time.Time, logger *slog.Logger) *quota {
	return &quota{store: store, model: model, cap: cap, now: now, logger: logger}
}

// Reserve counts one attempt and returns nil, or returns a *Error with the
// reset time when the day's cap is used up. A refused attempt is not counted.
func (q *quota) Reserve(ctx context.Context) error {
	q.mu.Lock()
	defer q.mu.Unlock()
	now := q.now()
	day, reset := pacificDay(now)
	if err := q.load(ctx, day); err != nil {
		return err
	}
	if q.cap > 0 && q.used >= q.cap {
		return exhausted(now, reset)
	}
	n, err := q.store.AddAssistantAttempt(ctx, day, q.model)
	if err != nil {
		return internalError(q.logger, "count a model call", err)
	}
	q.used = n
	return nil
}

// Check reports whether a call could be made now, without counting one.
func (q *quota) Check(ctx context.Context) error {
	q.mu.Lock()
	defer q.mu.Unlock()
	now := q.now()
	day, reset := pacificDay(now)
	if err := q.load(ctx, day); err != nil {
		return err
	}
	if q.cap > 0 && q.used >= q.cap {
		return exhausted(now, reset)
	}
	return nil
}

// load makes q.used the stored count of day. The caller holds q.mu.
func (q *quota) load(ctx context.Context, day string) error {
	if q.day == day {
		return nil
	}
	n, err := q.store.AssistantAttempts(ctx, day, q.model)
	if err != nil {
		return internalError(q.logger, "read the model call count", err)
	}
	q.day, q.used = day, n
	return nil
}

// exhausted is the error for a day whose calls are used up. It names the reset
// in Pacific time, which is when the provider starts the day, and in UTC.
func exhausted(now, reset time.Time) *Error {
	return &Error{
		Status:     http.StatusTooManyRequests,
		Code:       "quota_exhausted",
		Message:    quotaMessage(reset),
		Retryable:  false,
		RetryAfter: reset.Sub(now),
		ResetAt:    reset,
	}
}

func quotaMessage(reset time.Time) string {
	return fmt.Sprintf("The assistant has used up its free model limit for today. It resets at 00:00 Pacific time (%s UTC).",
		reset.UTC().Format("15:04"))
}

// internalError logs a storage failure without the request and returns the
// error the app is told.
func internalError(logger *slog.Logger, what string, err error) *Error {
	logger.Error("assistant storage failed", "step", what, "err", err)
	return &Error{Status: http.StatusInternalServerError, Code: "internal", Message: "The assistant could not do that. Try again."}
}

// pacer keeps calls to the model under the provider's per-minute limit by
// holding a call until the oldest call in the last minute has aged out.
type pacer struct {
	perMinute int
	now       func() time.Time
	sleep     func(context.Context, time.Duration) error

	mu    sync.Mutex
	calls []time.Time
}

func newPacer(perMinute int, now func() time.Time, sleep func(context.Context, time.Duration) error) *pacer {
	return &pacer{perMinute: perMinute, now: now, sleep: sleep}
}

// Wait returns when a call may start. A wait longer than maxWait is refused up
// front with a retryable assistant_busy, because holding the user that long is
// worse than telling them.
func (p *pacer) Wait(ctx context.Context, maxWait time.Duration) error {
	if p.perMinute <= 0 {
		return nil
	}
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		p.mu.Lock()
		now := p.now()
		cut := now.Add(-time.Minute)
		i := 0
		for i < len(p.calls) && !p.calls[i].After(cut) {
			i++
		}
		p.calls = p.calls[i:]
		if len(p.calls) < p.perMinute {
			p.calls = append(p.calls, now)
			p.mu.Unlock()
			return nil
		}
		wait := p.calls[len(p.calls)-p.perMinute].Add(time.Minute).Sub(now)
		p.mu.Unlock()
		if wait > maxWait {
			return busy(wait)
		}
		if err := p.sleep(ctx, wait); err != nil {
			return err
		}
	}
}

// busy is the error for a model that cannot take the call soon enough.
func busy(retryAfter time.Duration) *Error {
	if retryAfter < time.Second {
		retryAfter = time.Second
	}
	return &Error{
		Status: http.StatusServiceUnavailable, Code: "assistant_busy", Retryable: true,
		RetryAfter: retryAfter,
		Message:    "The assistant is busy right now. Try again in a moment.",
	}
}

// realSleep waits for d or until ctx ends.
func realSleep(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
