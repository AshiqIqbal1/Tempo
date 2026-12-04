package scanner

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"runtime/debug"
	"sync"
	"time"
)

// ErrShuttingDown is returned by Start once the manager's context is canceled.
var ErrShuttingDown = errors.New("the server is shutting down")

// State is where a scan is in its life.
type State string

const (
	// StateIdle means no scan has run since the server started.
	StateIdle State = "idle"
	// StateRunning means a scan is in progress.
	StateRunning State = "running"
	// StateCompleted means the last scan finished.
	StateCompleted State = "completed"
	// StateFailed means the last scan stopped with an error.
	StateFailed State = "failed"
	// StateCanceled means the last scan was stopped by a shutdown.
	StateCanceled State = "canceled"
)

// Status is the state of the current scan, or of the last one when none runs.
// While a scan runs, Summary holds its live counts. The JSON field names are
// part of the API.
type Status struct {
	State      State      `json:"state"`
	Trigger    string     `json:"trigger,omitempty"`
	StartedAt  time.Time  `json:"started_at,omitzero"`
	FinishedAt *time.Time `json:"finished_at,omitempty"`
	Error      string     `json:"error,omitempty"`
	Summary    Summary    `json:"summary"`
}

// RunFunc performs one scan. It should stop soon after ctx is canceled and
// report its counts through p while it runs.
type RunFunc func(ctx context.Context, p *Progress) (Summary, error)

// A Manager owns the only scan goroutine. Whatever wants a scan (the server at
// startup, POST /scan, a file watcher, a schedule) asks the Manager, which
// starts one unless one is already running and tells the caller about it.
type Manager struct {
	ctx context.Context
	run RunFunc
	log *slog.Logger

	mu       sync.Mutex
	running  bool
	status   Status
	progress *Progress
	done     chan struct{} // closed when the running scan ends
}

// NewManager returns a Manager that runs scans with run. ctx is the server's
// root context: canceling it stops the running scan and refuses new ones.
func NewManager(ctx context.Context, run RunFunc, logger *slog.Logger) *Manager {
	if logger == nil {
		logger = slog.Default()
	}
	return &Manager{ctx: ctx, run: run, log: logger, status: Status{State: StateIdle}}
}

// Start starts a scan in the background unless one is already running; trigger
// names the cause in the logs and the status. It returns the status of the scan
// now running and whether this call started it. After shutdown has begun it
// starts nothing and returns ErrShuttingDown.
func (m *Manager) Start(trigger string) (status Status, started bool, err error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.ctx.Err() != nil {
		return m.statusLocked(), false, ErrShuttingDown
	}
	if m.running {
		return m.statusLocked(), false, nil
	}
	m.running = true
	m.progress = &Progress{}
	m.done = make(chan struct{})
	m.status = Status{State: StateRunning, Trigger: trigger, StartedAt: time.Now()}
	go m.runScan(trigger, m.status.StartedAt, m.progress, m.done)
	return m.statusLocked(), true, nil
}

// Status returns the current status.
func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.statusLocked()
}

func (m *Manager) statusLocked() Status {
	st := m.status
	if m.running {
		st.Summary = m.progress.Snapshot()
	}
	return st
}

// Wait blocks until no scan is running, or until ctx ends, in which case it
// returns ctx's error. The server calls it after canceling the root context, to
// let the scan stop between transactions before the database closes.
func (m *Manager) Wait(ctx context.Context) error {
	m.mu.Lock()
	running, done := m.running, m.done
	m.mu.Unlock()
	if !running {
		return nil
	}
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (m *Manager) runScan(trigger string, start time.Time, p *Progress, done chan struct{}) {
	m.log.Info("scan started", "trigger", trigger)

	var sum Summary
	var err error
	func() {
		defer func() {
			if r := recover(); r != nil {
				m.log.Error("scan panicked", "panic", r, "stack", string(debug.Stack()))
				sum, err = p.Snapshot(), fmt.Errorf("scan panicked: %v", r)
			}
		}()
		sum, err = m.run(m.ctx, p)
	}()

	finished := time.Now()
	st := Status{State: StateCompleted, Trigger: trigger, StartedAt: start, FinishedAt: &finished, Summary: sum}
	switch {
	case err == nil:
	case errors.Is(err, context.Canceled) && m.ctx.Err() != nil:
		st.State = StateCanceled
	default:
		st.State = StateFailed
		st.Error = "the scan failed; see the server log"
	}

	attrs := []any{
		"trigger", trigger,
		"duration_ms", finished.Sub(start).Milliseconds(),
		"seen", sum.Seen, "unchanged", sum.Unchanged, "added", sum.Added, "updated", sum.Updated,
		"restored", sum.Restored, "missing", sum.Missing, "unreadable", sum.Unreadable,
	}
	switch st.State {
	case StateCompleted:
		m.log.Info("scan finished", attrs...)
	case StateCanceled:
		m.log.Info("scan canceled by shutdown", attrs...)
	default:
		m.log.Error("scan failed", append(attrs, "error", err)...)
	}

	// Publish the outcome only after it is logged, so whoever sees the scan end
	// (Wait, GET /scan) also finds its log lines.
	m.mu.Lock()
	m.status = st
	m.running = false
	close(done)
	m.mu.Unlock()
}
