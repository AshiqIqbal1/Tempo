package scanner

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/fsnotify/fsnotify"
)

// Starter is what the automatic updates need from a Manager: a way to ask for a
// scan of some directories, or of everything when none are named.
type Starter interface {
	StartDirs(trigger string, dirs []Dir) (status Status, started bool, err error)
}

const (
	defaultDebounce   = 10 * time.Second
	defaultMaxWait    = 2 * time.Minute
	defaultRetryDelay = 2 * time.Second
	defaultMaxDirs    = 200
)

// AutoOptions tunes the automatic updates. The zero value, with Root set, is
// right for production apart from Interval, which is off at zero.
type AutoOptions struct {
	// Root is the music folder, as configured.
	Root string
	// Interval is how often a scheduled scan of the whole folder runs. Zero
	// turns the schedule off.
	Interval time.Duration
	// Debounce is how long the folder must be quiet before the watcher asks for
	// a scan, so that copying an album is one scan. Default 10 s.
	Debounce time.Duration
	// MaxWait is the longest the watcher holds a scan back while changes keep
	// arriving. Default 2 min.
	MaxWait time.Duration
	// RetryDelay is how long a request waits before asking again when a scan is
	// already running. Default 2 s.
	RetryDelay time.Duration
	// MaxDirs is how many changed directories one watcher scan may name; beyond
	// it the scan covers the whole folder, which is cheaper than listing them
	// all. Default 200.
	MaxDirs int
	// Logger receives the logs. Default slog.Default().
	Logger *slog.Logger

	// Seams for tests.
	fsType      func(dir string) (fstype string, network bool, err error)
	newFS       func() (fsWatcher, error)
	tickOnStart bool
}

func (o AutoOptions) withDefaults() AutoOptions {
	if o.Debounce <= 0 {
		o.Debounce = defaultDebounce
	}
	if o.MaxWait <= 0 {
		o.MaxWait = defaultMaxWait
	}
	if o.RetryDelay <= 0 {
		o.RetryDelay = defaultRetryDelay
	}
	if o.MaxDirs <= 0 {
		o.MaxDirs = defaultMaxDirs
	}
	if o.Logger == nil {
		o.Logger = slog.Default()
	}
	if o.fsType == nil {
		o.fsType = db.NetworkFilesystem
	}
	if o.newFS == nil {
		o.newFS = newFSNotify
	}
	return o
}

// Auto keeps the library up to date without anyone asking: a watcher on the
// music folder asks for a scan of the directories where something changed, and
// a schedule asks for a scan of everything now and then as a safety net for
// changes the watcher cannot see.
type Auto struct {
	cancel   context.CancelFunc
	wg       sync.WaitGroup
	watching atomic.Bool
}

// StartAuto starts the watcher and the schedule, which run until ctx ends or
// Close is called. A watcher that cannot start is not an error: the reason is
// logged as a warning and the schedule carries on alone.
func StartAuto(ctx context.Context, st Starter, opts AutoOptions) *Auto {
	opts = opts.withDefaults()
	ctx, cancel := context.WithCancel(ctx)
	a := &Auto{cancel: cancel}

	w, err := newDirWatcher(opts, st)
	if err != nil {
		if opts.Interval > 0 {
			opts.Logger.Warn("the music folder is not being watched, so new music is found by the scheduled scan",
				"path", opts.Root, "reason", err.Error(), "scan_interval", opts.Interval.String())
		} else {
			opts.Logger.Warn("the music folder is not being watched and scheduled scans are off, so new music appears only when an admin starts a scan",
				"path", opts.Root, "reason", err.Error())
		}
	} else {
		a.watching.Store(true)
		a.wg.Add(1)
		go func() {
			defer a.wg.Done()
			defer w.close()
			w.run(ctx)
		}()
	}

	if opts.Interval > 0 {
		opts.Logger.Info("scheduled scans on", "scan_interval", opts.Interval.String())
		a.wg.Add(1)
		go func() {
			defer a.wg.Done()
			runSchedule(ctx, st, opts)
		}()
	}
	return a
}

// Watching reports whether the watcher started.
func (a *Auto) Watching() bool { return a.watching.Load() }

// Close stops the watcher and the schedule and waits for them to finish.
func (a *Auto) Close() {
	a.cancel()
	a.wg.Wait()
}

func runSchedule(ctx context.Context, st Starter, opts AutoOptions) {
	tick := time.NewTicker(opts.Interval)
	defer tick.Stop()
	if opts.tickOnStart {
		if !scheduledScan(ctx, st, opts) {
			return
		}
	}
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			if !scheduledScan(ctx, st, opts) {
				return
			}
		}
	}
}

// scheduledScan asks for a full scan, and asks again while another scan is
// running, so a busy moment does not cost a whole interval. It returns false
// when the server is shutting down.
func scheduledScan(ctx context.Context, st Starter, opts AutoOptions) bool {
	for {
		_, started, err := st.StartDirs("schedule", nil)
		switch {
		case errors.Is(err, ErrShuttingDown):
			return false
		case err != nil:
			opts.Logger.Error("could not start the scheduled scan", "error", err)
			return true
		case started:
			return true
		}
		select {
		case <-ctx.Done():
			return false
		case <-time.After(opts.RetryDelay):
		}
	}
}

// fsWatcher is the part of a file watcher the directory watcher uses.
type fsWatcher interface {
	Add(path string) error
	Remove(path string) error
	Close() error
	Events() <-chan fsnotify.Event
	Errors() <-chan error
}

type fsnotifyWatcher struct{ *fsnotify.Watcher }

func (w fsnotifyWatcher) Events() <-chan fsnotify.Event { return w.Watcher.Events }
func (w fsnotifyWatcher) Errors() <-chan error          { return w.Watcher.Errors }

func newFSNotify() (fsWatcher, error) {
	w, err := fsnotify.NewWatcher()
	if err != nil {
		return nil, err
	}
	return fsnotifyWatcher{w}, nil
}

// dirWatcher turns file system events into scans of the directories that
// changed. Linux watches one directory at a time, so it adds a watch for every
// directory under the music folder and for each one created later.
type dirWatcher struct {
	opts AutoOptions
	st   Starter
	fs   fsWatcher
	log  *slog.Logger

	dirs map[string]struct{} // the directories being watched

	pending     map[string]bool // changed directories, and whether to include what is below
	full        bool            // events were lost: scan everything
	first, last time.Time       // when the first and the latest pending change came
	armed       bool
	limitLogged bool
}

// newDirWatcher starts watching the music folder, or says why it cannot.
func newDirWatcher(opts AutoOptions, st Starter) (*dirWatcher, error) {
	if fstype, network, err := opts.fsType(opts.Root); err == nil && network {
		return nil, fmt.Errorf("%s is on a network filesystem (%s), which does not report changes made from other machines", opts.Root, fstype)
	}
	f, err := opts.newFS()
	if err != nil {
		return nil, watchError(opts.Root, err, 0)
	}
	w := &dirWatcher{opts: opts, st: st, fs: f, log: opts.Logger, dirs: map[string]struct{}{}, pending: map[string]bool{}}
	if err := w.watchTree(opts.Root, true); err != nil {
		f.Close()
		return nil, watchError(opts.Root, err, len(w.dirs))
	}
	w.log.Info("watching the music folder for changes", "path", opts.Root, "directories", len(w.dirs),
		"debounce", opts.Debounce.String())
	return w, nil
}

func (w *dirWatcher) close() { w.fs.Close() }

// watchError explains in operator terms why watching failed.
func watchError(root string, err error, watched int) error {
	switch {
	case errors.Is(err, syscall.ENOSPC):
		return fmt.Errorf("the limit on watched directories was reached after %d directories (fs.inotify.max_user_watches); raise it, for example with sysctl fs.inotify.max_user_watches=524288", watched)
	case errors.Is(err, syscall.EMFILE), errors.Is(err, syscall.ENFILE):
		return fmt.Errorf("too many open files or file watchers (fs.inotify.max_user_instances on Linux): %w", err)
	case errors.Is(err, syscall.ENOTSUP), errors.Is(err, syscall.ENOSYS), errors.Is(err, syscall.EINVAL):
		return fmt.Errorf("the filesystem of %s does not support file change notifications: %w", root, err)
	}
	return fmt.Errorf("cannot watch %s: %w", root, err)
}

// isLimit reports whether err is the system running out of watches.
func isLimit(err error) bool {
	return errors.Is(err, syscall.ENOSPC) || errors.Is(err, syscall.EMFILE) || errors.Is(err, syscall.ENFILE)
}

// watchTree watches dir and every directory below it. A directory that cannot be
// entered is skipped with a warning. The watch limit stops it, and so does a
// failure at dir when strict is set (the music folder itself).
func (w *dirWatcher) watchTree(dir string, strict bool) error {
	start := dir
	if strict {
		// Follow the music folder if it is a symbolic link, as scans do.
		start = strings.TrimRight(dir, string(filepath.Separator)) + string(filepath.Separator)
	}
	return filepath.WalkDir(start, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			if strict && (path == start || d == nil) {
				return err
			}
			w.log.Warn("not watching a folder that cannot be read; changes in it wait for the scheduled scan", "path", path, "error", err)
			return nil
		}
		if !d.IsDir() {
			return nil
		}
		watch := path
		if path == start {
			watch = dir
		}
		if _, ok := w.dirs[filepath.Clean(watch)]; ok {
			return nil
		}
		if err := w.fs.Add(watch); err != nil {
			if isLimit(err) || (strict && path == start) {
				return err
			}
			w.log.Warn("not watching a folder; changes in it wait for the scheduled scan", "path", path, "error", err)
			return nil
		}
		w.dirs[filepath.Clean(watch)] = struct{}{}
		return nil
	})
}

// forget drops the watches of dir and everything below it.
func (w *dirWatcher) forget(dir string) {
	prefix := strings.TrimRight(dir, string(filepath.Separator)) + string(filepath.Separator)
	for d := range w.dirs {
		if d == dir || strings.HasPrefix(d, prefix) {
			_ = w.fs.Remove(d) // already gone when the folder was deleted
			delete(w.dirs, d)
		}
	}
}

func (w *dirWatcher) run(ctx context.Context) {
	timer := time.NewTimer(time.Hour)
	if !timer.Stop() {
		<-timer.C
	}
	defer timer.Stop()
	arm := func(d time.Duration) {
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		timer.Reset(d)
		w.armed = true
	}

	for {
		select {
		case <-ctx.Done():
			return
		case ev, ok := <-w.fs.Events():
			if !ok {
				return
			}
			if w.handle(ev) && !w.armed {
				arm(w.opts.Debounce)
			}
		case err, ok := <-w.fs.Errors():
			if !ok {
				return
			}
			if errors.Is(err, fsnotify.ErrEventOverflow) {
				w.log.Warn("the file watcher lost events; scanning the whole music folder to catch up")
				w.markFull()
				if !w.armed {
					arm(w.opts.Debounce)
				}
				continue
			}
			w.log.Warn("file watcher error", "error", err)
		case <-timer.C:
			w.armed = false
			if !w.hasPending() {
				continue
			}
			now := time.Now()
			quiet, waited := now.Sub(w.last), now.Sub(w.first)
			if quiet < w.opts.Debounce && waited < w.opts.MaxWait {
				arm(min(w.opts.Debounce-quiet, w.opts.MaxWait-waited))
				continue
			}
			switch w.flush() {
			case flushRetry:
				arm(w.opts.RetryDelay)
			case flushStop:
				return
			}
		}
	}
}

type flushResult int

const (
	flushed flushResult = iota
	flushRetry
	flushStop
)

func (w *dirWatcher) hasPending() bool { return w.full || len(w.pending) > 0 }

// flush asks for one scan of everything that changed since the last one. If a
// scan is already running the changes stay pending, with whatever arrives
// meanwhile, and are asked for again shortly.
func (w *dirWatcher) flush() flushResult {
	var dirs []Dir
	if !w.full && len(w.pending) <= w.opts.MaxDirs {
		for p, rec := range w.pending {
			dirs = append(dirs, Dir{Path: p, Recursive: rec})
		}
		slices.SortFunc(dirs, func(a, b Dir) int { return strings.Compare(a.Path, b.Path) })
	}
	_, started, err := w.st.StartDirs("watcher", dirs)
	switch {
	case errors.Is(err, ErrShuttingDown):
		return flushStop
	case err != nil:
		w.log.Error("could not start a scan for the changed directories; trying again", "error", err)
		return flushRetry
	case !started:
		w.log.Debug("a scan is running; the changed directories wait for it")
		return flushRetry
	}
	w.pending = map[string]bool{}
	w.full = false
	w.first = time.Time{}
	return flushed
}

func (w *dirWatcher) markFull() {
	w.full = true
	w.touch()
}

// mark records a change in dir.
func (w *dirWatcher) mark(dir string, recursive bool) {
	w.pending[dir] = w.pending[dir] || recursive
	w.touch()
}

func (w *dirWatcher) touch() {
	w.last = time.Now()
	if w.first.IsZero() {
		w.first = w.last
	}
}

// handle takes in one event and reports whether it is a change to scan for.
func (w *dirWatcher) handle(ev fsnotify.Event) bool {
	path := filepath.Clean(ev.Name)
	audio := audioExts[strings.ToLower(filepath.Ext(path))]

	if ev.Has(fsnotify.Create) {
		if info, err := os.Lstat(path); err == nil {
			switch {
			case info.IsDir():
				// Watch it and what is already inside, then scan it: files may
				// have arrived before the watch did.
				if err := w.watchTree(path, false); err != nil && isLimit(err) && !w.limitLogged {
					w.limitLogged = true
					w.log.Warn("the watch limit was reached; new folders are not watched and wait for the scheduled scan",
						"reason", watchError(path, err, len(w.dirs)).Error())
				}
				w.mark(path, true)
			case audio:
				w.mark(filepath.Dir(path), false)
			}
		}
	}
	if ev.Has(fsnotify.Write) && audio {
		w.mark(filepath.Dir(path), false)
	}
	if ev.Has(fsnotify.Remove) || ev.Has(fsnotify.Rename) {
		if _, ok := w.dirs[path]; ok {
			w.forget(path)
			w.mark(path, true)
		} else if audio {
			w.mark(filepath.Dir(path), false)
		}
	}
	return w.hasPending()
}
