package artwork

import (
	"bytes"
	"container/list"
	"fmt"
	"image/jpeg"
	"sync"

	"github.com/nfnt/resize"
)

// VariantSteps are the longest sides, in pixels, a cover can be asked for. The
// first is the stored thumbnail; the others are made on demand from the full
// cover and kept in memory (see Variants). A request for any other width is
// snapped up to the next step (see SnapStep), so a client cannot make the
// server hold a variant of every width. Keep this in step with
// coverVariantSteps in the app (frontend/lib/src/api/cover_variants.dart).
var VariantSteps = []int{ThumbMax, 512, 768, 1024, 1536}

// variantQuality is the JPEG quality of a variant. A variant is shown at about
// its own size, so it keeps the detail the screen can show. 85 rather than the
// thumbnail's 90 makes a 512 pixel variant of a 640 pixel cover about a fifth
// smaller (60 KB against 76 KB on a library of 925 covers, 33.1 dB against
// 34.2 dB from the lossless resize) which matters on mobile data.
const variantQuality = 85

// SnapStep returns the smallest step that is at least w: the width a client
// that needs w pixels gets. Anything above the last step gets the last step,
// and a width below one gets the first.
func SnapStep(w int) int {
	for _, s := range VariantSteps {
		if w <= s {
			return s
		}
	}
	return VariantSteps[len(VariantSteps)-1]
}

// Resize scales a cover down so that its longest side is step, keeping its
// aspect ratio, and returns it as a JPEG. A cover whose longest side is not
// more than step is never enlarged and not re-encoded: Resize returns false
// and no bytes, and the caller sends the cover as it is. It fails for bytes
// that are not an image, and for one too large to decode safely.
func Resize(data []byte, step int) ([]byte, bool, error) {
	cfg, err := config(data)
	if err != nil {
		return nil, false, err
	}
	if max(cfg.Width, cfg.Height) <= step {
		return nil, false, nil
	}
	img, err := decode(data)
	if err != nil {
		return nil, false, err
	}
	w, h := fit(cfg.Width, cfg.Height, step)
	img = resize.Resize(uint(w), uint(h), img, resize.Lanczos3)
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: variantQuality}); err != nil {
		return nil, false, err
	}
	// The buffer has grown by doubling and holds spare room; a copy holds only
	// the picture, which is what the cache counts against its budget.
	return bytes.Clone(buf.Bytes()), true, nil
}

// entryOverhead is counted against the budget for every entry, so a cache of
// covers that need no resize (which hold no bytes) is bounded too.
const entryOverhead = 128

// maxConcurrentResizes bounds how many covers are decoded at once. A cold
// start of the app asks for a screenful of variants at the same moment, and
// each decode holds the whole picture in memory.
const maxConcurrentResizes = 4

type variantKey struct {
	hash string
	step int
}

type variantEntry struct {
	key  variantKey
	data []byte // nil: the cover is not larger than the step, send it as it is
}

func (e *variantEntry) cost() int64 { return int64(len(e.data)) + entryOverhead }

// A variantFlight is one resize that several requests are waiting for.
type variantFlight struct {
	done    chan struct{}
	data    []byte
	resized bool
	err     error
}

// Variants makes covers at a given step on demand and keeps the most recently
// used ones, up to a budget of bytes. A request for a variant that is being
// made waits for that one instead of making its own, and a failure is not
// remembered. It is safe for concurrent use.
type Variants struct {
	max int64
	sem chan struct{}

	mu      sync.Mutex
	size    int64
	order   *list.List // front is the most recently used
	items   map[variantKey]*list.Element
	flights map[variantKey]*variantFlight
}

// NewVariants returns a Variants that keeps at most maxBytes.
func NewVariants(maxBytes int64) *Variants {
	return &Variants{
		max:     maxBytes,
		sem:     make(chan struct{}, maxConcurrentResizes),
		order:   list.New(),
		items:   make(map[variantKey]*list.Element),
		flights: make(map[variantKey]*variantFlight),
	}
}

// Bytes returns how much the cache holds, counted against its budget.
func (v *Variants) Bytes() int64 {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.size
}

// Get returns the cover named hash at step as a JPEG, with true. When the
// cover is not larger than step it returns nil, false and a nil error, and the
// caller sends the cover as it is. full loads the cover's bytes, and is called
// only when the answer is not already known. The returned bytes are shared and
// must not be changed.
func (v *Variants) Get(hash string, step int, full func() ([]byte, error)) ([]byte, bool, error) {
	key := variantKey{hash, step}
	v.mu.Lock()
	if el, ok := v.items[key]; ok {
		v.order.MoveToFront(el)
		data := el.Value.(*variantEntry).data
		v.mu.Unlock()
		return data, data != nil, nil
	}
	if f, ok := v.flights[key]; ok {
		v.mu.Unlock()
		<-f.done
		return f.data, f.resized, f.err
	}
	f := &variantFlight{done: make(chan struct{})}
	v.flights[key] = f
	v.mu.Unlock()

	f.data, f.resized, f.err = v.build(key, full)

	v.mu.Lock()
	delete(v.flights, key)
	if f.err == nil {
		v.keep(&variantEntry{key: key, data: f.data})
	}
	v.mu.Unlock()
	close(f.done)
	return f.data, f.resized, f.err
}

// build loads and resizes one cover. A panic in a decoder is reported as an
// error: the requests waiting for this resize must be released, and a cover
// that cannot be decoded must not take the server's other covers with it.
func (v *Variants) build(key variantKey, full func() ([]byte, error)) (data []byte, resized bool, err error) {
	defer func() {
		if r := recover(); r != nil {
			data, resized, err = nil, false, fmt.Errorf("resizing a cover failed: %v", r)
		}
	}()
	src, err := full()
	if err != nil {
		return nil, false, err
	}
	v.sem <- struct{}{}
	defer func() { <-v.sem }()
	return Resize(src, key.step)
}

// keep stores e and pushes out the least recently used entries until the
// budget holds. An entry that is larger than the whole budget is not kept.
// The caller holds v.mu.
func (v *Variants) keep(e *variantEntry) {
	if e.cost() > v.max {
		return
	}
	v.size += e.cost()
	v.items[e.key] = v.order.PushFront(e)
	for v.size > v.max {
		last := v.order.Back()
		old := last.Value.(*variantEntry)
		v.order.Remove(last)
		delete(v.items, old.key)
		v.size -= old.cost()
	}
}
