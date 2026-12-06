package scanner

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type logSink struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *logSink) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

func (l *logSink) records(t *testing.T) []map[string]any {
	t.Helper()
	l.mu.Lock()
	defer l.mu.Unlock()
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(l.buf.String()), "\n") {
		if line == "" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			t.Fatalf("log line %q: %v", line, err)
		}
		out = append(out, m)
	}
	return out
}

func (l *logSink) find(t *testing.T, msg string) map[string]any {
	t.Helper()
	for _, r := range l.records(t) {
		if r["msg"] == msg {
			return r
		}
	}
	return nil
}

func newManager(t *testing.T, ctx context.Context, run RunFunc) (*Manager, *logSink) {
	t.Helper()
	sink := &logSink{}
	return NewManager(ctx, run, slog.New(slog.NewJSONHandler(sink, nil))), sink
}

func waitIdle(t *testing.T, m *Manager) Status {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := m.Wait(ctx); err != nil {
		t.Fatalf("the scan did not finish: %v (status %+v)", err, m.Status())
	}
	return m.Status()
}

func TestManagerIsIdleBeforeTheFirstScan(t *testing.T) {
	m, _ := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) { return Summary{}, nil })
	if st := m.Status(); st.State != StateIdle || st.Trigger != "" || !st.StartedAt.IsZero() {
		t.Errorf("status = %+v, want idle with nothing started", st)
	}
}

// A2: one scan at a time. Startup, API, watcher and scheduler all request
// scans through the manager, and every request while one runs is told about
// that scan instead of starting another.
func TestManagerRunsOneScanAtATime(t *testing.T) {
	var runs atomic.Int32
	release := make(chan struct{})
	started := make(chan struct{}, 64)
	m, _ := newManager(t, context.Background(), func(ctx context.Context, p *Progress) (Summary, error) {
		runs.Add(1)
		started <- struct{}{}
		p.added.Add(5)
		<-release
		return Summary{Added: 5}, nil
	})

	triggers := []string{"startup", "api", "watcher", "schedule"}
	var wg sync.WaitGroup
	var started1 atomic.Int32
	var winner atomic.Value
	statuses := make(chan Status, 40)
	for i := 0; i < 40; i++ {
		wg.Add(1)
		go func(trigger string) {
			defer wg.Done()
			st, began, err := m.Start(trigger)
			if err != nil {
				t.Errorf("Start(%s): %v", trigger, err)
				return
			}
			if began {
				started1.Add(1)
				winner.Store(trigger)
			}
			statuses <- st
		}(triggers[i%len(triggers)])
	}
	wg.Wait()
	close(statuses)
	<-started

	if started1.Load() != 1 || runs.Load() != 1 {
		t.Fatalf("%d requests started a scan and the scan function ran %d times, want exactly 1 of each", started1.Load(), runs.Load())
	}
	for st := range statuses {
		if st.State != StateRunning || st.Trigger != winner.Load() {
			t.Errorf("a request got status %+v, want the running scan started by %v", st, winner.Load())
		}
	}
	if st := m.Status(); st.State != StateRunning || st.Summary.Added != 5 {
		t.Errorf("status while running = %+v, want running with the live progress", st)
	}

	close(release)
	st := waitIdle(t, m)
	if st.State != StateCompleted || st.FinishedAt == nil || st.Summary.Added != 5 || st.Error != "" {
		t.Errorf("status after the scan = %+v, want completed with its summary", st)
	}
	// The next request starts a new scan.
	if _, began, err := m.Start("api"); err != nil || !began {
		t.Errorf("Start after the scan finished = began %v, err %v, want a new scan", began, err)
	}
	waitIdle(t, m)
	if runs.Load() != 2 {
		t.Errorf("scan function ran %d times, want 2", runs.Load())
	}
}

func TestManagerStatusReflectsHowTheScanEnded(t *testing.T) {
	boom := errors.New("reading music folder /music: open /music: no such file or directory")
	for _, tc := range []struct {
		name  string
		run   RunFunc
		state State
		errIn string
	}{
		{"ok", func(context.Context, *Progress) (Summary, error) { return Summary{Added: 1}, nil }, StateCompleted, ""},
		{"error", func(context.Context, *Progress) (Summary, error) { return Summary{Seen: 2}, boom }, StateFailed, "no such file or directory"},
		{"panic", func(context.Context, *Progress) (Summary, error) { panic("kaboom") }, StateFailed, "kaboom"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m, sink := newManager(t, context.Background(), tc.run)
			if _, began, err := m.Start("api"); err != nil || !began {
				t.Fatalf("Start = began %v, err %v", began, err)
			}
			st := waitIdle(t, m)
			if st.State != tc.state || st.FinishedAt == nil || st.Trigger != "api" {
				t.Errorf("status = %+v, want state %s", st, tc.state)
			}
			if tc.state == StateFailed {
				if st.Error == "" || strings.Contains(st.Error, tc.errIn) || strings.Contains(st.Error, "/music") {
					t.Errorf("status error = %q, want a generic message without the cause", st.Error)
				}
				rec := sink.find(t, "scan failed")
				if rec == nil || !strings.Contains(fmt.Sprint(rec["error"]), tc.errIn) {
					t.Errorf("scan failure not logged with its error: %v", sink.records(t))
				}
			}
			// A failed scan does not wedge the manager.
			if _, began, err := m.Start("api"); err != nil || !began {
				t.Errorf("Start after a %s scan = began %v, err %v", tc.name, began, err)
			}
			waitIdle(t, m)
		})
	}
}

func TestManagerReportsACanceledScanAndRefusesNewOnes(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var runs atomic.Int32
	m, _ := newManager(t, ctx, func(ctx context.Context, _ *Progress) (Summary, error) {
		runs.Add(1)
		<-ctx.Done()
		return Summary{Seen: 3}, ctx.Err()
	})
	if _, began, err := m.Start("startup"); err != nil || !began {
		t.Fatalf("Start = began %v, err %v", began, err)
	}
	cancel()
	st := waitIdle(t, m)
	if st.State != StateCanceled || st.Summary.Seen != 3 {
		t.Errorf("status = %+v, want canceled with the partial summary", st)
	}
	if _, began, err := m.Start("api"); !errors.Is(err, ErrShuttingDown) || began {
		t.Errorf("Start after shutdown began = %v, err = %v, want ErrShuttingDown", began, err)
	}
	time.Sleep(50 * time.Millisecond)
	if runs.Load() != 1 {
		t.Errorf("scan function ran %d times, want 1", runs.Load())
	}
}

func TestManagerWaitGivesUpWhenItsContextEnds(t *testing.T) {
	release := make(chan struct{})
	defer close(release)
	m, _ := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) {
		<-release
		return Summary{}, nil
	})
	m.Start("api")
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	if err := m.Wait(ctx); !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("Wait = %v, want the context's error while the scan still runs", err)
	}
	// With nothing running, Wait returns at once.
	idle, _ := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) { return Summary{}, nil })
	if err := idle.Wait(context.Background()); err != nil {
		t.Errorf("Wait on an idle manager = %v", err)
	}
}

func TestManagerLogsEachScan(t *testing.T) {
	m, sink := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) {
		return Summary{Seen: 9, Added: 4, Unchanged: 5}, nil
	})
	m.Start("schedule")
	waitIdle(t, m)

	started := sink.find(t, "scan started")
	if started == nil || started["trigger"] != "schedule" {
		t.Errorf("scan started record = %v, want trigger schedule", started)
	}
	finished := sink.find(t, "scan finished")
	if finished == nil || finished["trigger"] != "schedule" || finished["added"] != float64(4) || finished["unchanged"] != float64(5) || finished["seen"] != float64(9) {
		t.Errorf("scan finished record = %v, want the trigger and the summary counts", finished)
	}
	if _, ok := finished["duration_ms"]; !ok {
		t.Errorf("scan finished record %v has no duration_ms", finished)
	}
}

// The status is part of the API; its field names are a contract.
func TestStatusJSON(t *testing.T) {
	at := time.Date(2026, 12, 4, 10, 0, 0, 0, time.UTC)
	done := at.Add(3 * time.Second)
	b, err := json.Marshal(Status{State: StateCompleted, Trigger: "api", StartedAt: at, FinishedAt: &done,
		Summary: Summary{Seen: 7, Unchanged: 1, Added: 2, Updated: 3, Restored: 4, Missing: 5, Unreadable: 6}})
	if err != nil {
		t.Fatal(err)
	}
	want := `{"state":"completed","trigger":"api","started_at":"2026-12-04T10:00:00Z","finished_at":"2026-12-04T10:00:03Z","summary":{"seen":7,"unchanged":1,"added":2,"updated":3,"restored":4,"missing":5,"unreadable":6}}`
	if string(b) != want {
		t.Errorf("status JSON =\n%s\nwant\n%s", b, want)
	}
	b, _ = json.Marshal(Status{State: StateIdle})
	if string(b) != `{"state":"idle","summary":{"seen":0,"unchanged":0,"added":0,"updated":0,"restored":0,"missing":0,"unreadable":0}}` {
		t.Errorf("idle status JSON = %s", b)
	}
	b, _ = json.Marshal(Status{State: StateFailed, Error: "boom"})
	if !strings.Contains(string(b), `"error":"boom"`) {
		t.Errorf("failed status JSON = %s, want the error", b)
	}
}

// A2: a scan that cannot read the music folder fails, and the log names the
// folder and the operating system error.
func TestFailedScanIsLoggedWithThePathAndTheOSError(t *testing.T) {
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "One", "A", "One", "2020")
	e.scan(Options{})
	if err := os.RemoveAll(e.music); err != nil {
		t.Fatal(err)
	}

	var logger *slog.Logger
	sink := &logSink{}
	logger = slog.New(slog.NewJSONHandler(sink, nil))
	m := NewManager(context.Background(), func(ctx context.Context, p *Progress) (Summary, error) {
		return Scan(ctx, e.music, e.db, Options{Progress: p, Logger: logger})
	}, logger)
	m.Start("startup")
	st := waitIdle(t, m)

	if st.State != StateFailed || st.Error == "" || strings.Contains(st.Error, e.music) || strings.Contains(st.Error, "no such file or directory") {
		t.Errorf("status = %+v, want failed with a generic error that leaves the path and the OS error to the log", st)
	}
	rec := sink.find(t, "scan failed")
	if rec == nil {
		t.Fatalf("no scan failed record in %v", sink.records(t))
	}
	msg := fmt.Sprint(rec["error"])
	if !strings.Contains(msg, e.music) || !strings.Contains(msg, "no such file or directory") {
		t.Errorf("scan failed record error = %q, want the path %s and the OS error", msg, e.music)
	}
	assertNothingMissing(t, e, 1)
}

// A2: a shutdown during a real scan stops it promptly and leaves the database
// intact; Wait returns once the scan goroutine has exited.
func TestShutdownStopsARealScanPromptly(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 60; i++ {
		writeMP3(t, e.file(fmt.Sprintf("A/B/%02d.mp3", i)), fmt.Sprintf("S%d", i), "A", "B", "2020")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	reader := newCountingReader()
	reader.before = func(string) {
		if reader.reads() == 20 {
			cancel() // SIGTERM arrives
		}
		time.Sleep(2 * time.Millisecond)
	}
	m, _ := newManager(t, ctx, func(ctx context.Context, p *Progress) (Summary, error) {
		return Scan(ctx, e.music, e.db, Options{Reader: reader, Progress: p, Workers: 2, BatchSize: 5})
	})
	m.Start("startup")

	begin := time.Now()
	st := waitIdle(t, m)
	if took := time.Since(begin); took > 3*time.Second {
		t.Errorf("shutdown took %v to stop the scan", took)
	}
	if st.State != StateCanceled {
		t.Errorf("status = %+v, want canceled", st)
	}
	if got := e.integrity(); got != "ok" {
		t.Errorf("integrity_check = %q", got)
	}
	if n := e.count("SELECT COUNT(*) FROM tracks"); n >= 60 {
		t.Errorf("%d tracks stored, want the scan to have stopped early", n)
	}
}

// C6: a watcher asks for a scan of a few directories. The run function learns
// which, and the log lists them.
func TestManagerPassesDirectoriesToTheScanAndLogsThem(t *testing.T) {
	got := make(chan []Dir, 1)
	m, sink := newManager(t, context.Background(), func(ctx context.Context, _ *Progress) (Summary, error) {
		got <- DirsFrom(ctx)
		return Summary{}, nil
	})
	dirs := []Dir{{Path: "/music/A/One", Recursive: true}, {Path: "/music/B"}}
	if _, began, err := m.StartDirs("watcher", dirs); err != nil || !began {
		t.Fatalf("StartDirs = began %v, err %v", began, err)
	}
	waitIdle(t, m)
	if run := <-got; len(run) != 2 || run[0] != dirs[0] || run[1] != dirs[1] {
		t.Errorf("the scan got dirs %v, want %v", run, dirs)
	}
	rec := sink.find(t, "scan started")
	logged, _ := rec["dirs"].([]any)
	if rec["trigger"] != "watcher" || len(logged) != 2 || logged[0] != "/music/A/One" || logged[1] != "/music/B" {
		t.Errorf("scan started record = %v, want the trigger and the two directories", rec)
	}

	// A scan with no directories is a full scan and logs none.
	m.Start("api")
	waitIdle(t, m)
	var full map[string]any
	for _, r := range sink.records(t) {
		if r["msg"] == "scan started" && r["trigger"] == "api" {
			full = r
		}
	}
	if full == nil || full["dirs"] != nil {
		t.Errorf("full scan started record = %v, want no dirs", full)
	}
}

// The directory list in the log stays short however many the watcher found.
func TestManagerLogsAtMostSomeDirectories(t *testing.T) {
	m, sink := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) { return Summary{}, nil })
	var dirs []Dir
	for i := 0; i < 500; i++ {
		dirs = append(dirs, Dir{Path: fmt.Sprintf("/music/%03d", i), Recursive: true})
	}
	m.StartDirs("watcher", dirs)
	waitIdle(t, m)
	rec := sink.find(t, "scan started")
	logged, _ := rec["dirs"].([]any)
	if len(logged) == 0 || len(logged) > 50 || rec["dirs_total"] != float64(500) {
		t.Errorf("scan started record lists %d dirs with total %v, want a short list and the total of 500", len(logged), rec["dirs_total"])
	}
}

// C6: the last run is kept while the next one runs, so the status can show both.
func TestManagerKeepsTheLastRunWhileTheNextOneRuns(t *testing.T) {
	release := make(chan struct{}, 4)
	var fail bool
	m, _ := newManager(t, context.Background(), func(context.Context, *Progress) (Summary, error) {
		<-release
		if fail {
			return Summary{Seen: 1}, errors.New("boom")
		}
		return Summary{Seen: 3, Added: 3}, nil
	})
	if _, ok := m.LastRun(); ok {
		t.Fatal("LastRun reports a run before any scan")
	}

	release <- struct{}{}
	m.Start("startup")
	st := waitIdle(t, m)
	last, ok := m.LastRun()
	if !ok || last.State != StateCompleted || last.FinishedAt == nil || last.Summary.Added != 3 || last.Trigger != "startup" {
		t.Fatalf("LastRun = %+v, %v, want the startup scan's outcome", last, ok)
	}
	if st.FinishedAt == nil || !st.FinishedAt.Equal(*last.FinishedAt) {
		t.Errorf("Status %+v and LastRun %+v disagree about the finished scan", st, last)
	}

	fail = true
	m.Start("schedule")
	if during, _ := m.LastRun(); during.Trigger != "startup" || during.State != StateCompleted {
		t.Errorf("LastRun while a scan runs = %+v, want the previous run", during)
	}
	if cur := m.Status(); cur.State != StateRunning || cur.Trigger != "schedule" {
		t.Errorf("Status while running = %+v", cur)
	}
	release <- struct{}{}
	waitIdle(t, m)
	last, _ = m.LastRun()
	if last.State != StateFailed || last.Trigger != "schedule" || last.Error == "" {
		t.Errorf("LastRun after a failed scan = %+v, want it failed with an error", last)
	}
}
