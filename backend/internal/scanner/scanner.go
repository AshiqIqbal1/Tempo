// Package scanner indexes the music folder into the database.
//
// A scan is incremental: it walks the folder, compares each audio file's size
// and modification time with what the database stored when it last read the
// file, and reads only the files that are new or changed. A file that has
// disappeared is marked missing rather than deleted, so its id and its playlist
// entries survive and come back if a file returns to the same path. Files that
// move are not matched: the old path goes missing and the new path is a new
// track.
//
// Exactly one scan runs at a time. Every request for a scan (startup, the API,
// and later a watcher or a schedule) goes through a Manager.
package scanner

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var (
	audioExts        = map[string]bool{".mp3": true, ".flac": true, ".m4a": true, ".m4b": true, ".ogg": true, ".opus": true}
	audiobookFolders = map[string]bool{"Piranesi": true, "ProjectHailMary": true}

	// Auto playlists by 5-year ranges
	yearPlaylists = []struct {
		from, to int
		name     string
	}{
		{2021, 2026, "2021-2026"},
	}
)

const (
	defaultBatchSize = 500
	// maxBatchBytes bounds the cover data a batch holds in memory before it is
	// written, whatever the batch size.
	maxBatchBytes = 32 << 20
	// maxLoggedUnreadable limits how many unreadable files one scan logs one by
	// one; the rest are only counted.
	maxLoggedUnreadable = 20
)

// Summary counts what a scan found. Seen is every audio file in the folder; each
// is exactly one of Unchanged, Added, Updated, Restored or Unreadable. Missing
// counts tracks whose file the scan could no longer find. Restored counts
// tracks that were missing and whose file is back.
type Summary struct {
	Seen       int `json:"seen"`
	Unchanged  int `json:"unchanged"`
	Added      int `json:"added"`
	Updated    int `json:"updated"`
	Restored   int `json:"restored"`
	Missing    int `json:"missing"`
	Unreadable int `json:"unreadable"`
}

// Progress holds the live counts of a scan. A scan updates it as it goes, and
// any goroutine can take a Snapshot while the scan runs.
type Progress struct {
	seen, unchanged, added, updated, restored, missing, unreadable atomic.Int64
}

// Snapshot returns the counts so far.
func (p *Progress) Snapshot() Summary {
	return Summary{
		Seen:       int(p.seen.Load()),
		Unchanged:  int(p.unchanged.Load()),
		Added:      int(p.added.Load()),
		Updated:    int(p.updated.Load()),
		Restored:   int(p.restored.Load()),
		Missing:    int(p.missing.Load()),
		Unreadable: int(p.unreadable.Load()),
	}
}

// Dir is a directory a scan is limited to. A file watcher names the directories
// where something changed, so a new album is found without walking the library.
type Dir struct {
	// Path is the directory, inside the music folder.
	Path string
	// Recursive includes the folders below it. A directory that was created,
	// removed or renamed needs it; one where only a file changed does not.
	Recursive bool
}

// Options tunes a scan. The zero value is right for production.
type Options struct {
	// Reader reads the files that need reading. Default: TagReader.
	Reader Reader
	// Workers is how many files are read at once (reading covers dominates a
	// cold scan). Default: the number of CPUs, between 2 and 8.
	Workers int
	// BatchSize is how many tracks are written per transaction. Default 500.
	BatchSize int
	// Dirs limits the scan to these directories. Only audio files in them are
	// seen, and only tracks in them can be marked missing. A directory that no
	// longer exists counts as empty, so removing an album marks its tracks
	// missing. Directories outside the music folder are ignored. Empty means
	// the whole music folder.
	Dirs []Dir
	// Progress, if set, receives the live counts.
	Progress *Progress
	// Logger receives per-file warnings. Default: slog.Default().
	Logger *slog.Logger
}

func (o Options) withDefaults() Options {
	if o.Reader == nil {
		o.Reader = TagReader{}
	}
	if o.Workers <= 0 {
		o.Workers = min(8, max(2, runtime.NumCPU()))
	}
	if o.BatchSize <= 0 {
		o.BatchSize = defaultBatchSize
	}
	if o.Progress == nil {
		o.Progress = &Progress{}
	}
	if o.Logger == nil {
		o.Logger = slog.Default()
	}
	return o
}

// outcome is what a changed file turns into once it is read.
type outcome int

const (
	outAdded outcome = iota
	outUpdated
	outRestored
)

type job struct {
	path    string
	size    int64
	mtimeNs int64
	outcome outcome
}

type result struct {
	job
	meta Meta
	// cover is what to store as the track's cover; hasCover is false for a
	// file without one, or whose picture cannot be used.
	cover    coverArt
	hasCover bool
	err      error
}

// Scan brings the database in line with the audio files under dir and returns
// what it found. Reading is spread over a pool of workers and one goroutine
// writes, in batches of one transaction each, so a scan that is interrupted
// loses at most the batch in flight and the next scan finishes the job.
//
// A scan that cannot read dir, or that finds no audio files in it while the
// library lists tracks, fails without marking anything missing, because an
// unmounted or emptied folder must not wipe the library. Tracks under a
// subfolder the scan could not read are never marked missing either. A canceled
// scan stops between transactions and marks nothing missing.
func Scan(ctx context.Context, dir string, database *db.DB, opts Options) (Summary, error) {
	opts = opts.withDefaults()
	s := &scan{dir: dir, db: database, opts: opts, p: opts.Progress}
	if len(opts.Dirs) > 0 {
		s.scoped = true
		s.scope = normalizeDirs(dir, opts.Dirs, opts.Logger)
	}
	err := s.run(ctx)
	if err != nil && ctx.Err() != nil {
		err = ctx.Err()
	}
	return s.p.Snapshot(), err
}

type scan struct {
	dir  string
	db   *db.DB
	opts Options
	p    *Progress
	art  *artCache

	// scoped is set when the scan covers only scope, a cleaned list without
	// overlaps, instead of the whole folder.
	scoped bool
	scope  []Dir

	unreadableLogged atomic.Int64
}

func (s *scan) run(parent context.Context) error {
	rootEmpty, err := checkRoot(s.dir)
	if err != nil {
		return err
	}
	index, err := s.db.ScanIndex(parent)
	if err != nil {
		return fmt.Errorf("loading the library index: %w", err)
	}
	stored, err := s.db.ArtworkHashes(parent)
	if err != nil {
		return fmt.Errorf("loading the stored covers: %w", err)
	}
	s.art = newArtCache(stored)
	present := 0
	for _, e := range index {
		if !e.Missing {
			present++
		}
	}

	// A scan of a few directories cannot tell an unmounted drive from an
	// emptied folder by what it walks, so it looks at the folder itself.
	if s.scoped && rootEmpty && present > 0 {
		return fmt.Errorf("the music folder %s has no audio files, but the library lists %d tracks; not marking them missing", s.dir, present)
	}

	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	jobs := make(chan job, s.opts.Workers*2)
	results := make(chan result, s.opts.Workers*2)

	w := &walker{scan: s, index: index, seen: make(map[string]struct{}, len(index))}
	walkErr := make(chan error, 1)
	go func() {
		err := w.walk(ctx, jobs)
		close(jobs)
		walkErr <- err
	}()

	var readers sync.WaitGroup
	for i := 0; i < s.opts.Workers; i++ {
		readers.Add(1)
		go func() {
			defer readers.Done()
			s.read(ctx, jobs, results)
		}()
	}
	go func() {
		readers.Wait()
		close(results)
	}()

	writeErr := s.write(ctx, results)
	if writeErr != nil {
		cancel()
		for range results { // let the workers finish
		}
	}
	walkResult := <-walkErr

	switch {
	case writeErr != nil:
		return writeErr
	case parent.Err() != nil:
		return parent.Err()
	case walkResult != nil:
		return walkResult
	}

	if len(w.restore) > 0 {
		if err := s.db.RestoreTracks(parent, w.restore); err != nil {
			return fmt.Errorf("restoring tracks whose files returned: %w", err)
		}
		s.p.restored.Add(int64(len(w.restore)))
	}
	if !s.scoped && len(w.seen) == 0 && present > 0 {
		return fmt.Errorf("the music folder %s has no audio files, but the library lists %d tracks; not marking them missing", s.dir, present)
	}
	var gone []int64
	for path, e := range index {
		if e.Missing {
			continue
		}
		if _, ok := w.seen[path]; ok || w.underUnreadableFolder(path) || !s.inScope(path) {
			continue
		}
		gone = append(gone, e.ID)
	}
	if s.scoped && len(w.seen) == 0 && present > 0 && len(gone) == present {
		return fmt.Errorf("the music folder %s has no audio files, but the library lists %d tracks; not marking them missing", s.dir, present)
	}
	if err := s.db.MarkMissing(parent, gone, time.Now()); err != nil {
		return fmt.Errorf("marking missing tracks: %w", err)
	}
	s.p.missing.Add(int64(len(gone)))

	// Only a scan that ran to the end prunes. The covers it replaced or removed
	// are unused now, and no write is in flight that could still refer to one.
	if n, err := s.db.PruneArtwork(parent); err != nil {
		s.opts.Logger.Warn("could not remove unused covers; the next scan tries again", "error", err)
	} else if n > 0 {
		s.opts.Logger.Debug("removed covers no track uses", "count", n)
	}
	return nil
}

// checkRoot fails, naming the folder and the operating system error, unless
// dir is a folder the scan can list. It also reports whether the folder has
// nothing in it at all.
func checkRoot(dir string) (empty bool, err error) {
	f, err := os.Open(dir)
	if err != nil {
		return false, fmt.Errorf("cannot read the music folder: %w", err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return false, fmt.Errorf("cannot read the music folder: %w", err)
	}
	if !info.IsDir() {
		return false, fmt.Errorf("the music folder %s is not a directory", dir)
	}
	if _, err := f.Readdirnames(1); errors.Is(err, io.EOF) {
		return true, nil
	} else if err != nil {
		return false, fmt.Errorf("cannot read the music folder: %w", err)
	}
	return false, nil
}

// normalizeDirs cleans the directories a scan was asked to cover, drops those
// outside the music folder (with a warning), and merges duplicates and those
// that lie inside a recursive entry, so no file is looked at twice.
func normalizeDirs(root string, dirs []Dir, log *slog.Logger) []Dir {
	prefix := strings.TrimRight(filepath.Clean(root), string(filepath.Separator)) + string(filepath.Separator)
	recursive := map[string]bool{}
	for _, d := range dirs {
		p := filepath.Clean(d.Path)
		if p+string(filepath.Separator) != prefix && !strings.HasPrefix(p, prefix) {
			log.Warn("ignoring a directory outside the music folder", "path", d.Path)
			continue
		}
		recursive[p] = recursive[p] || d.Recursive
	}
	var out []Dir
	for p, rec := range recursive {
		covered := false
		for q, qrec := range recursive {
			if qrec && q != p && strings.HasPrefix(p, strings.TrimRight(q, string(filepath.Separator))+string(filepath.Separator)) {
				covered = true
				break
			}
		}
		if !covered {
			out = append(out, Dir{Path: p, Recursive: rec})
		}
	}
	slices.SortFunc(out, func(a, b Dir) int { return cmp.Compare(a.Path, b.Path) })
	return out
}

// inScope reports whether a scan that did not find path may conclude that it is
// gone: always for a full scan, and for a scoped one only inside its directories.
func (s *scan) inScope(path string) bool {
	if !s.scoped {
		return true
	}
	for _, d := range s.scope {
		if d.Recursive {
			if strings.HasPrefix(path, strings.TrimRight(d.Path, string(filepath.Separator))+string(filepath.Separator)) {
				return true
			}
		} else if filepath.Dir(path) == d.Path {
			return true
		}
	}
	return false
}

// walker finds the files that need reading.
type walker struct {
	*scan
	index map[string]db.ScanEntry
	seen  map[string]struct{}
	// restore holds the ids of missing tracks whose file is back unchanged.
	restore []int64
	// unreadable holds folders the walk could not list.
	unreadable []string
}

func (w *walker) walk(ctx context.Context, jobs chan<- job) error {
	// A trailing separator makes the walk follow the folder if it is a symbolic
	// link; stored paths still start with dir as configured.
	root := strings.TrimRight(w.dir, string(filepath.Separator)) + string(filepath.Separator)
	if !w.scoped {
		return w.walkDir(ctx, jobs, root, true, root)
	}
	for _, d := range w.scope {
		start := d.Path
		if start+string(filepath.Separator) == root || filepath.Clean(root) == start {
			start = root
		}
		if err := w.walkDir(ctx, jobs, start, d.Recursive, ""); err != nil {
			return err
		}
	}
	return nil
}

// walkDir looks at the audio files under start, below its subfolders too when
// recursive is set. strict is the music folder itself, whose failure fails the
// scan; any other start that cannot be listed is an unreadable folder, or gone.
func (w *walker) walkDir(ctx context.Context, jobs chan<- job, start string, recursive bool, strict string) error {
	return filepath.WalkDir(start, func(path string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			if strict != "" && (d == nil || path == strict || path == w.dir) {
				return fmt.Errorf("cannot read the music folder: %w", err)
			}
			if path == start && (errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOTDIR)) {
				w.opts.Logger.Debug("a directory the scan was asked about is gone", "path", path)
				return nil
			}
			w.unreadable = append(w.unreadable, path)
			w.opts.Logger.Warn("skipping a folder the scan cannot read; its tracks stay as they are", "path", path, "error", err)
			return nil
		}
		if d.IsDir() && !recursive && path != start {
			return fs.SkipDir
		}
		if d.IsDir() || !audioExts[strings.ToLower(filepath.Ext(d.Name()))] {
			return nil
		}
		info, err := statAudio(path, d)
		switch {
		case errors.Is(err, errNotAFile):
			return nil
		case errors.Is(err, fs.ErrNotExist) && d.Type()&fs.ModeSymlink == 0:
			return nil // deleted since the folder was listed
		case err != nil:
			w.seen[path] = struct{}{}
			w.p.seen.Add(1)
			w.unreadableFile(path, err)
			return nil
		}

		w.seen[path] = struct{}{}
		w.p.seen.Add(1)
		j := job{path: path, size: info.Size(), mtimeNs: info.ModTime().UnixNano()}
		entry, known := w.index[path]
		switch {
		case known && entry.Size == j.size && entry.MtimeNs == j.mtimeNs:
			if entry.Missing {
				w.restore = append(w.restore, entry.ID)
			} else {
				w.p.unchanged.Add(1)
			}
			return nil
		case known && entry.Missing:
			j.outcome = outRestored
		case known:
			j.outcome = outUpdated
		default:
			j.outcome = outAdded
		}
		select {
		case jobs <- j:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
}

var errNotAFile = errors.New("not a regular file")

// statAudio returns the size and modification time of the audio file at path.
// A symbolic link is followed, so an edit to its target is noticed.
func statAudio(path string, d fs.DirEntry) (fs.FileInfo, error) {
	if d.Type()&fs.ModeSymlink != 0 {
		info, err := os.Stat(path)
		if err == nil && !info.Mode().IsRegular() {
			return nil, errNotAFile
		}
		return info, err
	}
	if !d.Type().IsRegular() {
		return nil, errNotAFile
	}
	return d.Info()
}

// underUnreadableFolder reports whether path is inside a folder the walk could
// not list, so its absence from the walk proves nothing.
func (w *walker) underUnreadableFolder(path string) bool {
	for _, dir := range w.unreadable {
		if strings.HasPrefix(path, dir+string(filepath.Separator)) {
			return true
		}
	}
	return false
}

func (s *scan) unreadableFile(path string, err error) {
	s.p.unreadable.Add(1)
	switch n := s.unreadableLogged.Add(1); {
	case n <= maxLoggedUnreadable:
		s.opts.Logger.Warn("skipping an unreadable audio file", "path", path, "error", err)
	case n == maxLoggedUnreadable+1:
		s.opts.Logger.Warn("more unreadable audio files; they are counted but not logged one by one")
	}
}

// read reads each job's file. A reader that panics only fails its file.
func (s *scan) read(ctx context.Context, jobs <-chan job, results chan<- result) {
	for j := range jobs {
		if ctx.Err() != nil {
			return
		}
		meta, err := s.safeRead(j.path)
		r := result{job: j, meta: meta, err: err}
		if err == nil && len(meta.Art) > 0 {
			r.cover, r.hasCover = s.art.resolve(meta.Art)
		}
		select {
		case results <- r:
		case <-ctx.Done():
			return
		}
	}
}

func (s *scan) safeRead(path string) (meta Meta, err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("reading the file panicked: %v", r)
		}
	}()
	return s.opts.Reader.Read(path)
}

// batch is the tracks waiting to be written in one transaction.
type batch struct {
	tracks   []db.NewTrack
	outcomes []outcome
	// newCovers are the hashes of the images this batch adds to the database.
	newCovers []string
	bytes     int
}

// write stores the read files in batches until results closes. It returns early
// with the context's error if ctx is canceled, dropping the batch in flight.
func (s *scan) write(ctx context.Context, results <-chan result) error {
	var b batch
	flush := func() error {
		if len(b.tracks) == 0 {
			return nil
		}
		if _, err := s.db.UpsertTracks(ctx, b.tracks, time.Now()); err != nil {
			return err
		}
		s.art.markStored(b.newCovers)
		for _, o := range b.outcomes {
			switch o {
			case outAdded:
				s.p.added.Add(1)
			case outUpdated:
				s.p.updated.Add(1)
			case outRestored:
				s.p.restored.Add(1)
			}
		}
		b = batch{}
		return nil
	}
	for r := range results {
		if r.err != nil {
			s.unreadableFile(r.path, r.err)
			continue
		}
		b.tracks = append(b.tracks, s.newTrack(r))
		b.outcomes = append(b.outcomes, r.outcome)
		if len(r.cover.Data) > 0 {
			b.newCovers = append(b.newCovers, r.cover.Hash)
		}
		b.bytes += len(r.cover.Data) + len(r.cover.Thumb)
		if len(b.tracks) >= s.opts.BatchSize || b.bytes >= maxBatchBytes {
			if err := flush(); err != nil {
				return err
			}
		}
	}
	if ctx.Err() != nil {
		return nil // canceled: the caller reports it, and the batch in flight is dropped
	}
	return flush()
}

// newTrack turns a read file into the track to store, filling in what its tags
// leave out and working out the auto playlists it belongs to.
func (s *scan) newTrack(r result) db.NewTrack {
	base := filepath.Base(r.path)
	t := db.NewTrack{
		Track: models.Track{
			Title:    cmp.Or(r.meta.Title, strings.TrimSuffix(base, filepath.Ext(base))),
			Artist:   cmp.Or(r.meta.Artist, "Unknown Artist"),
			Album:    cmp.Or(r.meta.Album, "Unknown Album"),
			Path:     r.path,
			Year:     r.meta.Year,
			Genre:    r.meta.Genre,
			Duration: r.meta.Duration,
		},
		Art:       r.cover.Data,
		Thumbnail: r.cover.Thumb,
		ArtAccent: r.cover.Accent,
		Size:      r.size,
		MtimeNs:   r.mtimeNs,
	}
	if len(r.cover.Data) == 0 && r.hasCover {
		t.ArtRef = r.cover.Hash // the database holds the image already
	}
	for _, p := range yearPlaylists {
		if t.Year >= p.from && t.Year <= p.to {
			t.Playlists = append(t.Playlists, p.name)
		}
	}
	rel, _ := filepath.Rel(s.dir, r.path)
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) > 1 && audiobookFolders[parts[0]] {
		t.Playlists = append(t.Playlists, "Audiobooks")
	}
	return t
}
