package scanner

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/fsnotify/fsnotify"
)

// failingFS is a file watcher whose Add fails with err.
type failingFS struct {
	err    error
	events chan fsnotify.Event
	errs   chan error
}

func newFailingFS(err error) *failingFS {
	return &failingFS{err: err, events: make(chan fsnotify.Event), errs: make(chan error)}
}

func (f *failingFS) Add(string) error              { return f.err }
func (f *failingFS) Remove(string) error           { return nil }
func (f *failingFS) Close() error                  { return nil }
func (f *failingFS) Events() <-chan fsnotify.Event { return f.events }
func (f *failingFS) Errors() <-chan error          { return f.errs }

// startUnwatched starts the automatic updates with a watcher that cannot start
// for the given reason, and a schedule that fires every 40 ms. It returns the
// warning the server logged.
func startUnwatched(t *testing.T, tweak func(*AutoOptions)) (*fakeStarter, *Auto, map[string]any) {
	t.Helper()
	st := &fakeStarter{}
	logger, sink := watchLogger()
	opts := AutoOptions{Root: t.TempDir(), Interval: 40 * time.Millisecond, RetryDelay: 10 * time.Millisecond, Logger: logger}
	tweak(&opts)
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, opts)
	t.Cleanup(func() { cancel(); a.Close() })
	if a.Watching() {
		t.Fatal("the watcher started, want it to fail")
	}
	var warning map[string]any
	for _, r := range sink.records(t) {
		if r["level"] == "WARN" && strings.Contains(fmt.Sprint(r["msg"]), "watch") {
			warning = r
		}
	}
	if warning == nil {
		t.Fatalf("no warning about the watcher in the log:\n%s", sink.String())
	}
	return st, a, warning
}

// C6: when the watcher cannot start, the server says why, in a warning, and the
// scheduled scan still runs at the configured interval.
func TestWatcherThatCannotStartLogsTheReasonAndTheScheduleKeepsRunning(t *testing.T) {
	for _, tc := range []struct {
		name  string
		tweak func(*AutoOptions)
		want  []string
	}{
		{"watch limit", func(o *AutoOptions) {
			o.newFS = func() (fsWatcher, error) { return newFailingFS(syscall.ENOSPC), nil }
		}, []string{"fs.inotify.max_user_watches"}},
		{"too many instances", func(o *AutoOptions) {
			o.newFS = func() (fsWatcher, error) { return nil, syscall.EMFILE }
		}, []string{"fs.inotify.max_user_instances"}},
		{"unsupported filesystem", func(o *AutoOptions) {
			o.newFS = func() (fsWatcher, error) { return newFailingFS(syscall.ENOTSUP), nil }
		}, []string{"does not support", "file change notifications"}},
		{"network mount", func(o *AutoOptions) {
			o.fsType = func(string) (string, bool, error) { return "nfs", true, nil }
		}, []string{"network", "nfs"}},
		{"folder cannot be watched", func(o *AutoOptions) {
			o.Root = filepath.Join(o.Root, "missing")
		}, []string{"missing"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st, _, warning := startUnwatched(t, tc.tweak)

			reason := fmt.Sprint(warning["reason"])
			for _, w := range tc.want {
				if !strings.Contains(reason, w) {
					t.Errorf("reason %q does not mention %q", reason, w)
				}
			}
			if msg := fmt.Sprint(warning["msg"]); !strings.Contains(msg, "scheduled") {
				t.Errorf("warning %q does not say the scheduled scan takes over", msg)
			}

			calls := st.waitFor(t, 3, 5*time.Second)
			for _, c := range calls {
				if c.trigger != "schedule" || c.dirs != nil {
					t.Errorf("scan %+v, want a scheduled full scan", c)
				}
			}
		})
	}
}

// The schedule runs at the interval it was given, and not at all when the
// interval is zero.
func TestScheduledScansFollowTheInterval(t *testing.T) {
	st := &fakeStarter{}
	logger, _ := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: t.TempDir(), Interval: 100 * time.Millisecond, Logger: logger,
		fsType: func(string) (string, bool, error) { return "nfs", true, nil }})
	defer func() { cancel(); a.Close() }()

	time.Sleep(50 * time.Millisecond)
	if n := len(st.started()); n != 0 {
		t.Fatalf("%d scans before the first interval passed, want none (the startup scan covers that time)", n)
	}
	st.waitFor(t, 3, 2*time.Second)
}

func TestNoScheduleWhenTheIntervalIsZero(t *testing.T) {
	st := &fakeStarter{}
	logger, _ := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: t.TempDir(), Logger: logger,
		fsType: func(string) (string, bool, error) { return "nfs", true, nil }})
	defer func() { cancel(); a.Close() }()
	st.quiet(t, 300*time.Millisecond)
}

// A scheduled scan that finds a scan running is made again, not skipped for
// another six hours.
func TestScheduledScanWaitsForARunningScan(t *testing.T) {
	st := &fakeStarter{busy: 5}
	logger, _ := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: t.TempDir(), Interval: time.Hour, Logger: logger,
		fsType: func(string) (string, bool, error) { return "nfs", true, nil }, tickOnStart: true, RetryDelay: 10 * time.Millisecond})
	defer func() { cancel(); a.Close() }()
	calls := st.waitFor(t, 1, 3*time.Second)
	if calls[0].trigger != "schedule" {
		t.Errorf("trigger = %q, want schedule", calls[0].trigger)
	}
}

// Nothing is requested after shutdown begins, and the schedule stops.
func TestScheduleStopsWithTheServer(t *testing.T) {
	st := &fakeStarter{}
	logger, _ := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: t.TempDir(), Interval: 20 * time.Millisecond, Logger: logger,
		fsType: func(string) (string, bool, error) { return "nfs", true, nil }})
	st.waitFor(t, 1, 2*time.Second)
	cancel()
	a.Close()
	n := len(st.started())
	time.Sleep(150 * time.Millisecond)
	if len(st.started()) != n {
		t.Errorf("scans kept starting after shutdown")
	}
}

// The manager refusing because the server is stopping ends the loops quietly.
func TestAutoStopsWhenTheManagerIsShuttingDown(t *testing.T) {
	st := &fakeStarter{err: ErrShuttingDown}
	logger, sink := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	a := StartAuto(ctx, st, AutoOptions{Root: t.TempDir(), Interval: 20 * time.Millisecond, Logger: logger,
		fsType: func(string) (string, bool, error) { return "nfs", true, nil }})
	time.Sleep(100 * time.Millisecond)
	a.Close()
	for _, r := range sink.records(t) {
		if r["level"] == "ERROR" {
			t.Errorf("shutdown logged an error: %v", r)
		}
	}
}

// C6 end to end, with the real watcher, manager, scanner and database: an
// album copied into the music folder is in the library within 30 s, and the
// scan reads only that album's directory.
func TestCopyingAnAlbumAddsItsTracksAndScansOnlyThatDirectory(t *testing.T) {
	e := newEnv(t)
	for i := 0; i < 3; i++ {
		writeMP3(t, e.file(fmt.Sprintf("Artist A/Old Album/%02d.mp3", i)), fmt.Sprintf("Old %d", i), "Artist A", "Old Album", "2019")
	}
	e.scan(Options{})

	logger, sink := watchLogger()
	reader := newCountingReader()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	m := NewManager(ctx, func(ctx context.Context, p *Progress) (Summary, error) {
		return Scan(ctx, e.music, e.db, Options{Reader: reader, Progress: p, Logger: logger, Dirs: DirsFrom(ctx)})
	}, logger)
	a := StartAuto(ctx, m, AutoOptions{Root: e.music, Debounce: 200 * time.Millisecond, Logger: logger})
	defer a.Close()
	if !a.Watching() {
		t.Fatalf("the watcher did not start; log:\n%s", sink.String())
	}

	copyStart := time.Now()
	for i := 0; i < 6; i++ {
		writeMP3(t, e.file(fmt.Sprintf("Artist B/New Album/%02d.mp3", i)), fmt.Sprintf("New %d", i), "Artist B", "New Album", "2025")
	}
	deadline := time.Now().Add(30 * time.Second)
	for e.count("SELECT COUNT(*) FROM tracks WHERE album = 'New Album'") < 6 {
		if time.Now().After(deadline) {
			t.Fatalf("the album was not in the library after 30 s; log:\n%s", sink.String())
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Logf("the album appeared %v after the copy", time.Since(copyStart).Round(time.Millisecond))

	// Only the new files were read, and the old album was never opened.
	waitIdle(t, m)
	for _, p := range reader.readPaths() {
		if !strings.Contains(p, "Artist B") {
			t.Errorf("the scan read %s, outside the changed directories", p)
		}
	}
	if reader.reads() != 6 {
		t.Errorf("%d files read, want the 6 new ones", reader.reads())
	}
	var scans []map[string]any
	for _, r := range sink.records(t) {
		if r["msg"] == "scan started" {
			scans = append(scans, r)
		}
	}
	if len(scans) != 1 {
		t.Fatalf("%d scans started for one album copy, want 1: %v", len(scans), scans)
	}
	dirs, _ := scans[0]["dirs"].([]any)
	if scans[0]["trigger"] != "watcher" || len(dirs) == 0 {
		t.Fatalf("scan started record = %v, want a watcher scan that lists its directories", scans[0])
	}
	for _, d := range dirs {
		if !strings.HasPrefix(fmt.Sprint(d), e.file("Artist B")) {
			t.Errorf("the scan log lists %v, which is not a changed directory", d)
		}
	}
	fin := sink.find(t, "scan finished")
	if fin == nil || fin["seen"] != float64(6) || fin["added"] != float64(6) {
		t.Errorf("scan finished record = %v, want 6 seen and 6 added (the old album was not walked)", fin)
	}
}

// C6 end to end: the watcher keeps working across scans. A second album and
// a deletion each get their own scan.
func TestWatcherKeepsFeedingScansAfterTheFirst(t *testing.T) {
	e := newEnv(t)
	writeMP3(t, e.file("A/One/01.mp3"), "One", "A", "One", "2019")
	writeMP3(t, e.file("A/One/02.mp3"), "Two", "A", "One", "2019")
	e.scan(Options{})
	logger, sink := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	m := NewManager(ctx, func(ctx context.Context, p *Progress) (Summary, error) {
		return Scan(ctx, e.music, e.db, Options{Progress: p, Logger: logger, Dirs: DirsFrom(ctx)})
	}, logger)
	a := StartAuto(ctx, m, AutoOptions{Root: e.music, Debounce: 100 * time.Millisecond, Logger: logger})
	defer a.Close()

	waitFor := func(what string, cond func() bool) {
		t.Helper()
		for deadline := time.Now().Add(20 * time.Second); !cond(); time.Sleep(20 * time.Millisecond) {
			if time.Now().After(deadline) {
				t.Fatalf("timed out waiting for %s; log:\n%s", what, sink.String())
			}
		}
	}
	writeMP3(t, e.file("B/Two/01.mp3"), "Three", "B", "Two", "2020")
	waitFor("the second album", func() bool { return e.count("SELECT COUNT(*) FROM tracks WHERE album = 'Two'") == 1 })

	if err := os.Remove(e.file("A/One/02.mp3")); err != nil {
		t.Fatal(err)
	}
	waitFor("the deleted track to go missing", func() bool { return e.missingCount() == 1 })
}
