package scanner

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// scanCall is one request a trigger made to the manager.
type scanCall struct {
	trigger string
	dirs    []Dir
}

// fakeStarter stands in for the Manager: it records requests, and can claim a
// scan is already running for the first few.
type fakeStarter struct {
	mu    sync.Mutex
	calls []scanCall
	busy  int // requests still to refuse as "already running"
	err   error
}

func (f *fakeStarter) StartDirs(trigger string, dirs []Dir) (Status, bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.err != nil {
		return Status{}, false, f.err
	}
	if f.busy > 0 {
		f.busy--
		return Status{State: StateRunning}, false, nil
	}
	f.calls = append(f.calls, scanCall{trigger, append([]Dir(nil), dirs...)})
	return Status{State: StateRunning, Trigger: trigger}, true, nil
}

// started returns the requests that began a scan.
func (f *fakeStarter) started() []scanCall {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]scanCall(nil), f.calls...)
}

func (f *fakeStarter) waitFor(t *testing.T, n int, within time.Duration) []scanCall {
	t.Helper()
	deadline := time.Now().Add(within)
	for {
		if got := f.started(); len(got) >= n {
			return got
		}
		if time.Now().After(deadline) {
			t.Fatalf("got %d scans, want %d within %v: %+v", len(f.started()), n, within, f.started())
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// quiet fails the test if a scan starts within d.
func (f *fakeStarter) quiet(t *testing.T, d time.Duration) {
	t.Helper()
	time.Sleep(d)
	if got := f.started(); len(got) != 0 {
		t.Fatalf("scans started, want none: %+v", got)
	}
}

func dirPaths(dirs []Dir) []string {
	var out []string
	for _, d := range dirs {
		s := d.Path
		if d.Recursive {
			s += "/..."
		}
		out = append(out, s)
	}
	sort.Strings(out)
	return out
}

func (l *logSink) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.String()
}

func watchLogger() (*slog.Logger, *logSink) {
	sink := &logSink{}
	return slog.New(slog.NewJSONHandler(sink, &slog.HandlerOptions{Level: slog.LevelDebug})), sink
}

// startWatching starts the automatic updates with the watcher on and the
// schedule off, over a fresh music folder with a couple of albums in it.
func startWatching(t *testing.T, st Starter, tweak func(*AutoOptions)) (root string, a *Auto, sink *logSink) {
	t.Helper()
	root = t.TempDir()
	for _, d := range []string{"A/One", "B/Two"} {
		if err := os.MkdirAll(filepath.Join(root, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	logger, sink := watchLogger()
	opts := AutoOptions{Root: root, Debounce: 80 * time.Millisecond, MaxWait: 5 * time.Second, RetryDelay: 20 * time.Millisecond, Logger: logger}
	if tweak != nil {
		tweak(&opts)
	}
	ctx, cancel := context.WithCancel(context.Background())
	a = StartAuto(ctx, st, opts)
	t.Cleanup(func() {
		cancel()
		a.Close()
	})
	if !a.Watching() {
		t.Fatalf("the watcher did not start; log:\n%s", sink.String())
	}
	return root, a, sink
}

func write(t *testing.T, path string) {
	t.Helper()
	if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
}

// C6: copying an album writes many files; the scan runs once, for the album's
// directory, after the writing stops.
func TestAFileBurstStartsOneScan(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, nil)
	album := filepath.Join(root, "A", "One")
	for i := 0; i < 200; i++ {
		write(t, filepath.Join(album, fmt.Sprintf("%03d.mp3", i)))
	}
	st.waitFor(t, 1, 5*time.Second)
	time.Sleep(400 * time.Millisecond) // five debounce periods: nothing else may follow
	calls := st.started()
	if len(calls) != 1 {
		t.Fatalf("%d scans started for one burst of 200 files, want 1: %+v", len(calls), calls)
	}
	if calls[0].trigger != "watcher" {
		t.Errorf("trigger = %q, want watcher", calls[0].trigger)
	}
	if got := dirPaths(calls[0].dirs); len(got) != 1 || got[0] != album {
		t.Errorf("scan covers %v, want only %s", got, album)
	}
}

// Writes that keep arriving keep postponing the scan, so a slow copy is one
// scan after it ends, not one per pause.
func TestTheScanWaitsUntilWritingStops(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, func(o *AutoOptions) { o.Debounce = 150 * time.Millisecond })
	album := filepath.Join(root, "A", "One")
	end := time.Now().Add(600 * time.Millisecond)
	for i := 0; time.Now().Before(end); i++ {
		write(t, filepath.Join(album, fmt.Sprintf("%03d.mp3", i)))
		time.Sleep(60 * time.Millisecond)
		if got := st.started(); len(got) != 0 {
			t.Fatalf("a scan started while files were still arriving: %+v", got)
		}
	}
	st.waitFor(t, 1, 3*time.Second)
	time.Sleep(300 * time.Millisecond)
	if n := len(st.started()); n != 1 {
		t.Errorf("%d scans, want 1", n)
	}
}

// A copy that never pauses cannot hold the scan back for ever.
func TestTheScanStartsAfterAMaximumWait(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, func(o *AutoOptions) {
		o.Debounce = 300 * time.Millisecond
		o.MaxWait = 500 * time.Millisecond
	})
	album := filepath.Join(root, "A", "One")
	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := 0; i < 40; i++ {
			write(t, filepath.Join(album, fmt.Sprintf("%03d.mp3", i)))
			time.Sleep(50 * time.Millisecond)
		}
	}()
	st.waitFor(t, 1, 1500*time.Millisecond)
	<-done
}

// The maximum wait holds even when the wait for quiet would run past it.
func TestTheMaximumWaitIsNotStretchedByTheWaitForQuiet(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, func(o *AutoOptions) {
		o.Debounce = 2 * time.Second
		o.MaxWait = 2200 * time.Millisecond
	})
	album := filepath.Join(root, "A", "One")
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := 0; ; i++ {
			select {
			case <-stop:
				return
			default:
			}
			write(t, filepath.Join(album, fmt.Sprintf("%03d.mp3", i)))
			time.Sleep(50 * time.Millisecond)
		}
	}()
	defer func() { close(stop); <-done }()
	st.waitFor(t, 1, 3200*time.Millisecond)
}

// Several albums copied together are one scan that names each directory.
func TestChangesInManyDirectoriesAreOneScan(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, nil)
	write(t, filepath.Join(root, "A", "One", "01.mp3"))
	write(t, filepath.Join(root, "B", "Two", "01.flac"))
	st.waitFor(t, 1, 5*time.Second)
	time.Sleep(300 * time.Millisecond)
	calls := st.started()
	if len(calls) != 1 {
		t.Fatalf("%d scans, want 1: %+v", len(calls), calls)
	}
	want := []string{filepath.Join(root, "A", "One"), filepath.Join(root, "B", "Two")}
	if got := dirPaths(calls[0].dirs); strings.Join(got, "|") != strings.Join(want, "|") {
		t.Errorf("scan covers %v, want %v", got, want)
	}
}

// Files that are not audio (covers, text, copy temp files) do not start scans.
func TestNonAudioFilesAreIgnored(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, nil)
	album := filepath.Join(root, "A", "One")
	write(t, filepath.Join(album, "cover.jpg"))
	write(t, filepath.Join(album, "notes.txt"))
	write(t, filepath.Join(album, ".01.mp3.Xk3jd9"))
	write(t, filepath.Join(album, "01.mp3.part"))
	if err := os.Remove(filepath.Join(album, "cover.jpg")); err != nil {
		t.Fatal(err)
	}
	st.quiet(t, 500*time.Millisecond)

	// The temp file renamed into place is the audio file appearing.
	if err := os.Rename(filepath.Join(album, "01.mp3.part"), filepath.Join(album, "01.mp3")); err != nil {
		t.Fatal(err)
	}
	st.waitFor(t, 1, 5*time.Second)
}

// A folder created after the watcher started is watched too, including what is
// written into it later.
func TestNewDirectoriesAreWatched(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, nil)
	deep := filepath.Join(root, "C", "Three", "Disc 1")
	if err := os.MkdirAll(deep, 0o755); err != nil {
		t.Fatal(err)
	}
	calls := st.waitFor(t, 1, 5*time.Second)
	covered := false
	for _, d := range calls[0].dirs {
		if d.Recursive && strings.HasPrefix(deep, d.Path) {
			covered = true
		}
	}
	if !covered {
		t.Errorf("scan covers %v, want a recursive entry that includes %s", dirPaths(calls[0].dirs), deep)
	}

	time.Sleep(300 * time.Millisecond)
	write(t, filepath.Join(deep, "01.mp3"))
	calls = st.waitFor(t, 2, 5*time.Second)
	if got := dirPaths(calls[1].dirs); len(got) != 1 || !strings.HasPrefix(got[0], deep) {
		t.Errorf("second scan covers %v, want %s", got, deep)
	}
}

// Removing or renaming an album makes a scan of the old path, so its tracks go
// missing; the new name is scanned too.
func TestRemovedAndRenamedDirectoriesAreScanned(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, nil)
	one := filepath.Join(root, "A", "One")
	write(t, filepath.Join(one, "01.mp3"))
	st.waitFor(t, 1, 5*time.Second)

	renamed := filepath.Join(root, "A", "Renamed")
	if err := os.Rename(one, renamed); err != nil {
		t.Fatal(err)
	}
	calls := st.waitFor(t, 2, 5*time.Second)
	got := dirPaths(calls[1].dirs)
	if strings.Join(got, "|") != one+"/..."+"|"+renamed+"/..." {
		t.Errorf("rename scan covers %v, want the old and the new name, both recursive", got)
	}

	if err := os.RemoveAll(filepath.Join(root, "B", "Two")); err != nil {
		t.Fatal(err)
	}
	calls = st.waitFor(t, 3, 5*time.Second)
	if got := dirPaths(calls[2].dirs); len(got) != 1 || got[0] != filepath.Join(root, "B", "Two")+"/..." {
		t.Errorf("removal scan covers %v, want B/Two", got)
	}
}

// A request that finds a scan running is not lost; it is made again once that
// scan is over, with everything that changed in the meantime.
func TestChangesWaitForARunningScan(t *testing.T) {
	st := &fakeStarter{busy: 10}
	root, _, _ := startWatching(t, st, nil)
	write(t, filepath.Join(root, "A", "One", "01.mp3"))
	time.Sleep(150 * time.Millisecond)
	write(t, filepath.Join(root, "B", "Two", "01.mp3"))
	st.waitFor(t, 1, 5*time.Second)
	time.Sleep(300 * time.Millisecond)
	calls := st.started()
	if len(calls) != 1 {
		t.Fatalf("%d scans, want the changes delivered in one: %+v", len(calls), calls)
	}
	if got := dirPaths(calls[0].dirs); len(got) != 2 {
		t.Errorf("scan covers %v, want both directories", got)
	}
}

// A very large change is a full scan: stat-ing the library is cheaper than
// carrying thousands of directories around.
func TestAHugeChangeBecomesAFullScan(t *testing.T) {
	st := &fakeStarter{}
	root, _, _ := startWatching(t, st, func(o *AutoOptions) { o.MaxDirs = 5 })
	for i := 0; i < 8; i++ {
		d := filepath.Join(root, fmt.Sprintf("Artist %d", i))
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
		write(t, filepath.Join(d, "01.mp3"))
	}
	calls := st.waitFor(t, 1, 5*time.Second)
	if calls[0].dirs != nil {
		t.Errorf("scan covers %v, want a full scan", dirPaths(calls[0].dirs))
	}
}

// Nothing is started once the server is shutting down, and Close returns.
func TestWatcherStopsWithTheServer(t *testing.T) {
	st := &fakeStarter{}
	root := t.TempDir()
	logger, _ := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: root, Debounce: 50 * time.Millisecond, Logger: logger})
	write(t, filepath.Join(root, "01.mp3"))
	cancel()
	done := make(chan struct{})
	go func() { a.Close(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("Close did not return after the context ended")
	}
	n := len(st.started())
	write(t, filepath.Join(root, "02.mp3"))
	time.Sleep(200 * time.Millisecond)
	if len(st.started()) != n {
		t.Errorf("a scan started after shutdown")
	}
}

// C6: a music folder mounted read-only is watched without complaint, and the
// watcher notices changes made from outside (the share's owner copying music).
func TestWatcherWorksOnAReadOnlyMusicFolder(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("directory permissions work differently")
	}
	st := &fakeStarter{}
	root := t.TempDir()
	album := filepath.Join(root, "A", "One")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(album, "01.mp3"))
	readOnly(t, root)

	logger, sink := watchLogger()
	ctx, cancel := context.WithCancel(context.Background())
	a := StartAuto(ctx, st, AutoOptions{Root: root, Debounce: 50 * time.Millisecond, Logger: logger})
	t.Cleanup(func() { cancel(); a.Close() })
	if !a.Watching() {
		t.Fatalf("the watcher did not start on a read-only folder; log:\n%s", sink.String())
	}
	if strings.Contains(sink.String(), `"level":"WARN"`) || strings.Contains(sink.String(), `"level":"ERROR"`) {
		t.Errorf("a read-only folder logged a warning:\n%s", sink.String())
	}

	// The owner writes from outside, with its own permissions.
	if err := os.Chmod(album, 0o755); err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(album, "02.mp3"))
	st.waitFor(t, 1, 5*time.Second)
}

func TestLogsNameWhatWasWatched(t *testing.T) {
	st := &fakeStarter{}
	root, _, sink := startWatching(t, st, nil)
	var rec map[string]any
	for _, r := range sink.records(t) {
		if strings.Contains(fmt.Sprint(r["msg"]), "watching") {
			rec = r
		}
	}
	if rec == nil || rec["path"] != root || rec["directories"] != float64(5) {
		t.Errorf("start record = %v, want the folder and its 5 directories (root, A, A/One, B, B/Two)", rec)
	}
}
