package transcode

import (
	"container/list"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	contentType = "audio/ogg"
	cacheHeader = "X-Transcode-Cache"
	cacheExt    = ".opus"
	tmpPrefix   = "tmp-"
	tmpSuffix   = ".part"
	// failedTTL is how long a source that ffmpeg could not transcode is
	// served as the original without retrying.
	failedTTL = 10 * time.Minute
)

// ErrBusy is returned by Serve when no transcode slot freed up within the
// queue timeout. Nothing has been written except the Retry-After header.
var ErrBusy = errors.New("all transcode slots are busy")

var (
	errTooLarge = errors.New("transcode would not fit in the cache")
	errNoSpace  = errors.New("not enough free disk space for the transcode")
	errClosed   = errors.New("transcoder is shut down")
)

// entryName matches finished cache files: <track>_<size>_<mtime>_<preset>.opus.
var entryName = regexp.MustCompile(`^(\d+)_(\d+)_(-?\d+)_([a-z]+)\.opus$`)

// key identifies one transcode. Any change to the source's size or
// modification time produces a new key, so stale results are never served.
type key struct {
	track  int64
	size   int64
	mtime  int64
	preset string
}

func (k key) name() string {
	return fmt.Sprintf("%d_%d_%d_%s%s", k.track, k.size, k.mtime, k.preset, cacheExt)
}

// entry is a finished transcode in the cache.
type entry struct {
	name   string
	track  int64
	preset string
	size   int64
	elem   *list.Element
}

// tempFile is the subset of *os.File the transcoder writes through; tests
// substitute it to simulate a full disk.
type tempFile interface {
	io.Writer
	Sync() error
	Close() error
	Name() string
}

// Stats is a snapshot of the cache and in-flight work.
type Stats struct {
	Entries int   // finished transcodes in the cache
	Bytes   int64 // their total size
	Jobs    int   // transcodes in flight or waiting for a slot
	Running int   // ffmpeg processes running now
}

// Manager serves transcoded tracks. A nil *Manager is valid and transcodes
// nothing, so callers can always fall back to the original file.
type Manager struct {
	cfg      Config
	enabled  bool
	ctx      context.Context
	cancel   context.CancelFunc
	wg       sync.WaitGroup
	sem      chan struct{}
	probes   probeCache
	log      *slog.Logger
	running  atomic.Int64
	reported sync.Once

	mu       sync.Mutex
	closed   bool
	jobs     map[key]*job
	entries  map[string]*entry
	lru      *list.List // front is the most recently served
	bytes    int64      // size of finished entries
	reserved int64      // estimated size of in-flight transcodes
	onDisk   int64      // bytes of reserved, already written to temporary files
	failed   map[key]time.Time

	// Test hooks.
	maxRunning atomic.Int64
	createTemp func(dir, pattern string) (tempFile, error)
	diskFree   func(dir string) (uint64, error)
}

// New prepares the cache directory, deletes temporary files left by an
// earlier run, indexes finished transcodes and checks for ffmpeg. A missing
// ffmpeg is not an error: the Manager is returned disabled and every request
// is served the original file.
func New(cfg Config) (*Manager, error) {
	if cfg.CacheDir == "" || cfg.MaxCacheBytes <= 0 || cfg.MaxConcurrent < 1 {
		return nil, fmt.Errorf("transcode: invalid config (cache dir %q, max %d bytes, concurrency %d)",
			cfg.CacheDir, cfg.MaxCacheBytes, cfg.MaxConcurrent)
	}
	if err := os.MkdirAll(cfg.CacheDir, 0o750); err != nil {
		return nil, fmt.Errorf("transcode: creating cache dir: %w", err)
	}
	m := &Manager{
		cfg:     cfg,
		sem:     make(chan struct{}, cfg.MaxConcurrent),
		log:     slog.Default().With("component", "transcode"),
		jobs:    make(map[key]*job),
		entries: make(map[string]*entry),
		lru:     list.New(),
		failed:  make(map[key]time.Time),
		createTemp: func(dir, pattern string) (tempFile, error) {
			return os.CreateTemp(dir, pattern)
		},
		diskFree: diskFree,
	}
	m.ctx, m.cancel = context.WithCancel(context.Background())
	if err := m.loadCache(); err != nil {
		return nil, err
	}
	if err := m.checkFFmpeg(); err != nil {
		m.log.Warn("transcoding disabled, quality requests will get the original file", "err", err)
	} else {
		m.enabled = true
	}
	return m, nil
}

// Enabled reports whether ffmpeg was found, so new transcodes can run.
func (m *Manager) Enabled() bool { return m != nil && m.enabled }

func (m *Manager) checkFFmpeg() error {
	ffmpeg, err := exec.LookPath(m.cfg.FFmpegPath)
	if err != nil {
		return fmt.Errorf("ffmpeg not found: %w", err)
	}
	ffprobe, err := exec.LookPath(m.cfg.FFprobePath)
	if err != nil {
		return fmt.Errorf("ffprobe not found: %w", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, ffmpeg, "-hide_banner", "-h", "encoder=libopus").Output()
	if err != nil || !strings.Contains(string(out), "libopus") {
		return fmt.Errorf("%s has no libopus encoder (err %v)", ffmpeg, err)
	}
	m.cfg.FFmpegPath, m.cfg.FFprobePath = ffmpeg, ffprobe
	return nil
}

// loadCache removes leftover temporary files and indexes finished entries,
// oldest first by modification time (which records the last time served).
func (m *Manager) loadCache() error {
	des, err := os.ReadDir(m.cfg.CacheDir)
	if err != nil {
		return fmt.Errorf("transcode: reading cache dir: %w", err)
	}
	type found struct {
		e    *entry
		used time.Time
	}
	var all []found
	for _, de := range des {
		name := de.Name()
		if !de.Type().IsRegular() {
			continue
		}
		if strings.HasPrefix(name, tmpPrefix) && strings.HasSuffix(name, tmpSuffix) {
			if err := os.Remove(filepath.Join(m.cfg.CacheDir, name)); err != nil && !errors.Is(err, os.ErrNotExist) {
				m.log.Warn("removing partial transcode", "file", name, "err", err)
			}
			continue
		}
		e, ok := parseEntry(name)
		if !ok {
			continue
		}
		info, err := de.Info()
		if err != nil {
			continue
		}
		e.size = info.Size()
		all = append(all, found{e, info.ModTime()})
	}
	sort.Slice(all, func(i, j int) bool { return all[i].used.Before(all[j].used) })
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, f := range all {
		f.e.elem = m.lru.PushFront(f.e)
		m.entries[f.e.name] = f.e
		m.bytes += f.e.size
	}
	m.evictLocked(m.cfg.MaxCacheBytes)
	return nil
}

func parseEntry(name string) (*entry, bool) {
	sm := entryName.FindStringSubmatch(name)
	if sm == nil {
		return nil, false
	}
	track, err := strconv.ParseInt(sm[1], 10, 64)
	if err != nil {
		return nil, false
	}
	return &entry{name: name, track: track, preset: sm[4]}, true
}

// Stats returns a snapshot of the cache and in-flight work.
func (m *Manager) Stats() Stats {
	m.mu.Lock()
	defer m.mu.Unlock()
	return Stats{Entries: len(m.entries), Bytes: m.bytes, Jobs: len(m.jobs), Running: int(m.running.Load())}
}

// Close kills running ffmpeg processes, deletes their temporary files and
// waits for them to finish. In-progress responses are aborted. It is safe to
// call more than once.
func (m *Manager) Close() error {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	m.closed = true
	for _, j := range m.jobs {
		if j.idle != nil {
			j.idle.Stop()
		}
	}
	m.mu.Unlock()
	m.cancel()
	m.wg.Wait()
	return nil
}

// Serve answers a stream request for preset p when transcoding applies and
// reports whether it wrote a response. When it returns false and no error,
// nothing has been written and the caller should serve the original file: for the Original
// preset, a source not worth transcoding (see shouldTranscode), a disabled or
// failing ffmpeg, or a transcode that cannot fit in the cache or on disk.
//
// A cached transcode is served with http.ServeContent (Range, Content-Length,
// conditional requests). An uncached one streams progressively from the
// growing temporary file; Range requests other than "bytes=0-" wait for the
// transcode to finish and are then served from the cache. When every slot
// stays busy for the queue timeout it returns ErrBusy.
func (m *Manager) Serve(w http.ResponseWriter, r *http.Request, trackID int64, srcPath string, p Preset) (bool, error) {
	if m == nil || p.Bitrate <= 0 {
		return false, nil
	}
	st, err := os.Stat(srcPath)
	if err != nil || !st.Mode().IsRegular() {
		return false, nil
	}
	k := key{track: trackID, size: st.Size(), mtime: st.ModTime().UnixNano(), preset: p.Name}
	if m.serveCached(w, r, k, "HIT") {
		return true, nil
	}
	if !m.enabled || m.recentlyFailed(k) {
		return false, nil
	}
	info, err := m.probe(r.Context(), srcPath, st)
	if err != nil {
		if r.Context().Err() == nil {
			m.log.Warn("probing source failed, serving original", "track", trackID, "err", err)
		}
		return false, nil
	}
	if !shouldTranscode(info, p) {
		return false, nil
	}
	if r.Method == http.MethodHead {
		w.Header().Set("Content-Type", contentType)
		w.Header().Set(cacheHeader, "MISS")
		w.WriteHeader(http.StatusOK)
		return true, nil
	}
	j, err := m.join(k, srcPath, info, p)
	if err != nil {
		if !errors.Is(err, errClosed) {
			m.log.Info("not transcoding, serving original", "track", trackID, "preset", p.Name, "reason", err)
		}
		return false, nil
	}
	if j == nil { // finished between the cache check and join
		return m.serveCached(w, r, k, "HIT"), nil
	}
	defer m.leave(j)
	return m.serveJob(w, r, j)
}

// serveCached serves a finished transcode if the cache has one. label is the
// X-Transcode-Cache value: HIT, or MISS when this request waited for it.
func (m *Manager) serveCached(w http.ResponseWriter, r *http.Request, k key, label string) bool {
	name := k.name()
	m.mu.Lock()
	e, ok := m.entries[name]
	if ok {
		m.lru.MoveToFront(e.elem)
	}
	m.mu.Unlock()
	if !ok {
		return false
	}
	path := filepath.Join(m.cfg.CacheDir, name)
	f, err := os.Open(path)
	if err != nil {
		m.mu.Lock()
		if m.entries[name] == e {
			m.removeEntryLocked(e)
		}
		m.mu.Unlock()
		return false
	}
	defer f.Close()
	// The file's modification time records when it was last served, so the
	// eviction order survives restarts.
	now := time.Now()
	_ = os.Chtimes(path, now, now)
	h := w.Header()
	h.Set("Content-Type", contentType)
	h.Set("ETag", `"`+strings.TrimSuffix(name, cacheExt)+`"`)
	h.Set(cacheHeader, label)
	http.ServeContent(w, r, "", time.Unix(0, k.mtime), f)
	return true
}

func (m *Manager) recentlyFailed(k key) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	t, ok := m.failed[k]
	if ok && time.Since(t) > failedTTL {
		delete(m.failed, k)
		return false
	}
	return ok
}

// join attaches the caller to the in-flight transcode for k, starting one if
// needed. It returns nil, nil when k finished in the meantime.
func (m *Manager) join(k key, src string, info sourceInfo, p Preset) (*job, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil, errClosed
	}
	if _, ok := m.entries[k.name()]; ok {
		return nil, nil
	}
	if j, ok := m.jobs[k]; ok && j.ctx.Err() == nil {
		j.waiters++
		if j.idle != nil {
			j.idle.Stop()
			j.idle = nil
		}
		return j, nil
	}
	need := estimateSize(info, p)
	if need > m.cfg.MaxCacheBytes {
		return nil, fmt.Errorf("%w (estimated %d bytes, cap %d)", errTooLarge, need, m.cfg.MaxCacheBytes)
	}
	m.evictLocked(m.cfg.MaxCacheBytes - need)
	if err := m.ensureDiskLocked(need); err != nil {
		return nil, err
	}
	m.reserved += need
	j := &job{
		key:     k,
		src:     src,
		info:    info,
		preset:  p,
		reserve: need,
		final:   filepath.Join(m.cfg.CacheDir, k.name()),
		waiters: 1,
		changed: make(chan struct{}),
	}
	j.ctx, j.cancel = context.WithCancel(m.ctx)
	m.jobs[k] = j
	m.reclaimLocked()
	m.wg.Add(1)
	go m.run(j)
	return j, nil
}

// reclaimLocked cancels transcodes nobody is listening to when there are more
// jobs than slots, so a lingering transcode never holds or takes a slot that a
// listened-to job is waiting for.
func (m *Manager) reclaimLocked() {
	if len(m.jobs) <= m.cfg.MaxConcurrent {
		return
	}
	for _, j := range m.jobs {
		if j.waiters == 0 {
			j.cancel()
		}
	}
}

// ensureDiskLocked evicts least recently served entries until the volume has
// room for need bytes plus in-flight work and the MinFreeBytes reserve, so the
// cache never fills the disk it shares with the database.
func (m *Manager) ensureDiskLocked(need int64) error {
	want := uint64(need + m.reserved - m.onDisk + m.cfg.MinFreeBytes)
	for {
		free, err := m.diskFree(m.cfg.CacheDir)
		if err != nil {
			m.reported.Do(func() { m.log.Warn("cannot read free disk space, relying on the cache cap", "err", err) })
			return nil
		}
		if free >= want {
			return nil
		}
		back := m.lru.Back()
		if back == nil {
			return fmt.Errorf("%w (%d bytes free, need %d)", errNoSpace, free, want)
		}
		m.removeEntryLocked(back.Value.(*entry))
	}
}

// leave detaches a caller. When nobody is left the transcode is cancelled,
// after the Linger grace period that lets a seeking player reconnect, or at
// once when another job is waiting for a slot.
func (m *Manager) leave(j *job) {
	m.mu.Lock()
	defer m.mu.Unlock()
	j.waiters--
	if j.waiters > 0 || m.jobs[j.key] != j {
		return
	}
	if m.cfg.Linger <= 0 {
		j.cancel()
		return
	}
	if m.reclaimLocked(); j.ctx.Err() != nil {
		return
	}
	j.idle = time.AfterFunc(m.cfg.Linger, func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		if j.waiters == 0 {
			j.cancel()
		}
	})
}

// evictLocked removes least recently served entries until finished plus
// reserved bytes fit within limit.
func (m *Manager) evictLocked(limit int64) {
	for m.bytes+m.reserved > limit {
		back := m.lru.Back()
		if back == nil {
			return
		}
		m.removeEntryLocked(back.Value.(*entry))
	}
}

func (m *Manager) removeEntryLocked(e *entry) {
	if err := os.Remove(filepath.Join(m.cfg.CacheDir, e.name)); err != nil && !errors.Is(err, os.ErrNotExist) {
		m.log.Warn("evicting transcode", "file", e.name, "err", err)
	}
	m.lru.Remove(e.elem)
	delete(m.entries, e.name)
	m.bytes -= e.size
}

// serveJob waits for the transcode to produce output, then streams it, or
// for a seek waits for completion and serves the finished file.
func (m *Manager) serveJob(w http.ResponseWriter, r *http.Request, j *job) (bool, error) {
	ctx := r.Context()
	seek := r.Header.Get("Range") != "" && r.Header.Get("Range") != "bytes=0-"
	for {
		written, done, changed, err := j.snapshot()
		if done {
			switch {
			case err == nil:
				return m.serveCached(w, r, j.key, "MISS"), nil
			case errors.Is(err, ErrBusy):
				secs := max(1, int(m.cfg.QueueTimeout.Round(time.Second)/time.Second))
				w.Header().Set("Retry-After", strconv.Itoa(secs))
				return false, ErrBusy
			default:
				return false, nil // nothing sent yet: the original is still playable
			}
		}
		if written > 0 && !seek {
			break
		}
		select {
		case <-changed:
		case <-ctx.Done():
			return true, nil
		}
	}

	f, err := j.open()
	if err != nil {
		return false, nil
	}
	defer f.Close()
	h := w.Header()
	h.Set("Content-Type", contentType)
	h.Set(cacheHeader, "MISS")
	h.Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusOK)
	rc := http.NewResponseController(w)
	buf := make([]byte, 64<<10)
	var off int64
	for {
		written, done, changed, jobErr := j.snapshot()
		for off < written {
			n, err := f.ReadAt(buf[:min(int64(len(buf)), written-off)], off)
			if n == 0 && err != nil {
				// The bytes were reported written; failing to read them
				// means the file is unusable. Abort rather than end cleanly.
				panic(http.ErrAbortHandler)
			}
			if _, werr := w.Write(buf[:n]); werr != nil {
				return true, nil // client went away
			}
			off += int64(n)
		}
		_ = rc.Flush()
		if done {
			if jobErr != nil {
				// Abort the connection so the client sees a broken stream
				// rather than a short track that looks complete.
				panic(http.ErrAbortHandler)
			}
			return true, nil
		}
		select {
		case <-changed:
		case <-ctx.Done():
			return true, nil
		}
	}
}

// run waits for a slot, transcodes, and publishes the result.
func (m *Manager) run(j *job) {
	defer m.wg.Done()
	select {
	case m.sem <- struct{}{}:
	default:
		timer := time.NewTimer(m.cfg.QueueTimeout)
		select {
		case m.sem <- struct{}{}:
			timer.Stop()
		case <-timer.C:
			m.fail(j, ErrBusy)
			return
		case <-j.ctx.Done():
			timer.Stop()
			m.fail(j, j.ctx.Err())
			return
		}
	}
	defer func() { <-m.sem }()
	if err := j.ctx.Err(); err != nil {
		m.fail(j, err)
		return
	}
	start := time.Now()
	size, err := m.transcode(j)
	if err != nil {
		m.fail(j, err)
		return
	}
	m.complete(j, size, time.Since(start))
}

// ffmpegError is a failure of ffmpeg itself (as opposed to cancellation or a
// cache write error); such sources are remembered and served as originals.
type ffmpegError struct {
	err    error
	stderr string
}

func (e *ffmpegError) Error() string {
	if e.stderr == "" {
		return "ffmpeg: " + e.err.Error()
	}
	return fmt.Sprintf("ffmpeg: %v: %s", e.err, e.stderr)
}

func (e *ffmpegError) Unwrap() error { return e.err }

// wrote counts n more bytes of j on disk, up to its reservation, so that free
// space already taken by them is not asked for a second time.
func (m *Manager) wrote(j *job, n int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c := min(n, j.reserve-j.onDisk)
	j.onDisk += c
	m.onDisk += c
}

// transcode runs ffmpeg into a new temporary file in the cache directory and
// returns the output size. ffmpeg writes to a pipe and this process writes
// the file, so readers always know exactly how many bytes are on disk.
func (m *Manager) transcode(j *job) (int64, error) {
	tmp, err := m.createTemp(m.cfg.CacheDir, tmpPrefix+"*"+tmpSuffix)
	if err != nil {
		return 0, fmt.Errorf("creating temporary file: %w", err)
	}
	j.setTemp(tmp.Name())
	closeTmp := func() { _ = tmp.Close() }

	cmd := exec.CommandContext(j.ctx, m.cfg.FFmpegPath, ffmpegArgs(j.src, j.info, j.preset)...)
	cmd.WaitDelay = 5 * time.Second
	var stderr tailBuffer
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		closeTmp()
		return 0, err
	}
	if err := cmd.Start(); err != nil {
		closeTmp()
		return 0, &ffmpegError{err: err}
	}
	if n := m.running.Add(1); n > m.maxRunning.Load() {
		m.maxRunning.Store(n)
	}

	var written int64
	var writeErr error
	buf := make([]byte, 64<<10)
	for {
		n, rerr := stdout.Read(buf)
		if n > 0 {
			if _, err := tmp.Write(buf[:n]); err != nil {
				writeErr = err
				j.cancel() // stop ffmpeg; nothing more can be stored
				_, _ = io.Copy(io.Discard, stdout)
				break
			}
			written += int64(n)
			j.add(int64(n))
			m.wrote(j, int64(n))
		}
		if rerr != nil {
			break
		}
	}
	waitErr := cmd.Wait()
	m.running.Add(-1)

	switch {
	case writeErr != nil:
		closeTmp()
		return 0, fmt.Errorf("writing transcode: %w", writeErr)
	case j.ctx.Err() != nil:
		closeTmp()
		return 0, j.ctx.Err()
	case waitErr != nil:
		closeTmp()
		return 0, &ffmpegError{err: waitErr, stderr: stderr.String()}
	case written == 0:
		closeTmp()
		return 0, &ffmpegError{err: errors.New("no output")}
	}
	if err := tmp.Sync(); err != nil {
		closeTmp()
		return 0, fmt.Errorf("writing transcode: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return 0, fmt.Errorf("writing transcode: %w", err)
	}
	return written, nil
}

// complete renames the temporary file into the cache, drops stale entries for
// the same track and preset, and evicts down to the cap.
func (m *Manager) complete(j *job, size int64, took time.Duration) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.reserved -= j.reserve
	m.onDisk -= j.onDisk
	if m.jobs[j.key] == j {
		delete(m.jobs, j.key)
	}
	err := j.publish(j.final)
	if err != nil {
		m.log.Error("storing transcode", "track", j.key.track, "err", err)
		return
	}
	name := j.key.name()
	for _, e := range m.entries {
		if e.track == j.key.track && e.preset == j.key.preset && e.name != name {
			m.removeEntryLocked(e) // an older version of the source
		}
	}
	if old, ok := m.entries[name]; ok {
		// A superseded job for the same key finished first; the rename just
		// replaced its file, so only drop the index entry.
		m.lru.Remove(old.elem)
		delete(m.entries, name)
		m.bytes -= old.size
	}
	e := &entry{name: name, track: j.key.track, preset: j.key.preset, size: size}
	e.elem = m.lru.PushFront(e)
	m.entries[e.name] = e
	m.bytes += size
	m.evictLocked(m.cfg.MaxCacheBytes)
	m.log.Info("transcoded", "track", j.key.track, "preset", j.key.preset,
		"bytes", size, "seconds", took.Seconds(), "cache_bytes", m.bytes)
}

// fail removes a job that will not produce a cache entry and deletes its
// temporary file.
func (m *Manager) fail(j *job, err error) {
	var fe *ffmpegError
	markFailed := errors.As(err, &fe) && j.ctx.Err() == nil

	// Delete the partial file before the job leaves m.jobs, so that once the
	// job is gone no temporary file of it is left behind.
	tmp := j.finish(err)
	j.cancel()
	if tmp != "" {
		if rerr := os.Remove(tmp); rerr != nil && !errors.Is(rerr, os.ErrNotExist) {
			m.log.Warn("removing partial transcode", "file", tmp, "err", rerr)
		}
	}

	m.mu.Lock()
	m.reserved -= j.reserve
	m.onDisk -= j.onDisk
	if m.jobs[j.key] == j {
		delete(m.jobs, j.key)
	}
	if j.idle != nil {
		j.idle.Stop()
	}
	if markFailed {
		m.failed[j.key] = time.Now()
		if len(m.failed) > 1024 {
			for k, t := range m.failed {
				if time.Since(t) > failedTTL {
					delete(m.failed, k)
				}
			}
		}
	}
	m.mu.Unlock()
	switch {
	case errors.Is(err, context.Canceled):
	case errors.Is(err, ErrBusy):
		m.log.Warn("transcode slots busy", "track", j.key.track, "limit", m.cfg.MaxConcurrent)
	default:
		m.log.Error("transcode failed", "track", j.key.track, "preset", j.key.preset, "err", err)
	}
}
