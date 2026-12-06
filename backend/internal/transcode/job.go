package transcode

import (
	"context"
	"errors"
	"os"
	"strings"
	"sync"
	"time"
)

// job is one in-flight transcode shared by every request for its key.
type job struct {
	key     key
	src     string
	info    sourceInfo
	preset  Preset
	reserve int64
	final   string
	ctx     context.Context
	cancel  context.CancelFunc

	// Guarded by Manager.mu.
	waiters int
	idle    *time.Timer
	onDisk  int64 // bytes of reserve already written

	mu      sync.Mutex
	tmpPath string
	written int64
	done    bool
	err     error
	changed chan struct{} // closed and replaced on every state change
}

func (j *job) snapshot() (written int64, done bool, changed <-chan struct{}, err error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.written, j.done, j.changed, j.err
}

func (j *job) broadcastLocked() {
	close(j.changed)
	j.changed = make(chan struct{})
}

func (j *job) setTemp(path string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.tmpPath = path
}

func (j *job) add(n int64) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.written += n
	j.broadcastLocked()
}

// publish renames the temporary file to its cache name and marks the job
// done. Holding j.mu keeps open from racing the rename.
func (j *job) publish(final string) error {
	j.mu.Lock()
	defer j.mu.Unlock()
	err := os.Rename(j.tmpPath, final)
	if err != nil {
		_ = os.Remove(j.tmpPath)
	}
	j.done, j.err = true, err
	j.broadcastLocked()
	return err
}

// finish marks the job failed and returns its temporary file path.
func (j *job) finish(err error) string {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.done, j.err = true, err
	j.broadcastLocked()
	return j.tmpPath
}

// open returns a reader positioned at the start of the output. An open file
// stays readable after rename, eviction or deletion.
func (j *job) open() (*os.File, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	switch {
	case j.done && j.err == nil:
		return os.Open(j.final)
	case j.tmpPath != "" && !j.done:
		return os.Open(j.tmpPath)
	}
	return nil, errors.New("transcode output unavailable")
}

// tailBuffer keeps the last few hundred bytes written to it (ffmpeg stderr).
type tailBuffer struct {
	mu  sync.Mutex
	buf []byte
}

func (t *tailBuffer) Write(p []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.buf = tail(append(t.buf, p...), 512)
	return len(p), nil
}

func (t *tailBuffer) String() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return strings.TrimSpace(string(t.buf))
}
