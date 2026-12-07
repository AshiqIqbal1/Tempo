package scanner

import (
	"sync"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
)

// thumbnailer makes the thumbnail of a cover. Tests replace it to count the
// covers a scan decodes.
var thumbnailer = artwork.Thumbnail

// accenter works out the accent of a cover from the cover and its thumbnail.
// Tests replace it to count the covers a scan analyses.
var accenter = artwork.CoverAccent

// artCache lets a scan decode and resize each distinct cover once. It knows
// the images the database holds when the scan starts, and the ones this scan
// has made a thumbnail for. Workers share it.
//
// The ten tracks of an album carry the same picture, and a cold scan reads
// them at the same moment, so the first worker to meet a new cover makes its
// thumbnail while the others wait for it and reuse it.
type artCache struct {
	mu      sync.Mutex
	entries map[string]*artEntry
}

type artEntry struct {
	// stored is set, under artCache.mu, once the database holds the image.
	stored bool
	once   sync.Once
	thumb  []byte
	// accent is "" for a cover that has none.
	accent string
	err    error
}

// newArtCache returns a cache that starts out knowing the images already stored.
func newArtCache(stored map[string]struct{}) *artCache {
	c := &artCache{entries: make(map[string]*artEntry, len(stored))}
	for hash := range stored {
		c.entries[hash] = &artEntry{stored: true}
	}
	return c
}

// coverArt is what a track is stored with. Hash names the image. Data, Thumb
// and Accent are set unless the database already holds the image, and Accent is
// empty then too for a cover that has no accent.
type coverArt struct {
	Hash        string
	Data, Thumb []byte
	Accent      string
}

// resolve returns the cover to store for the picture in data, or false if the
// picture cannot be used (it is not an image, or too large to decode), in which
// case the track is stored without a cover.
func (c *artCache) resolve(data []byte) (coverArt, bool) {
	hash := artwork.Hash(data)
	c.mu.Lock()
	e := c.entries[hash]
	if e == nil {
		e = &artEntry{}
		c.entries[hash] = e
	}
	stored := e.stored
	c.mu.Unlock()
	if stored {
		return coverArt{Hash: hash}, true
	}
	// The accent is worked out here, from the thumbnail, beside the one resize
	// of the cover: the workers do it in parallel, where the database would do
	// it inside the one write that every scan shares.
	e.once.Do(func() {
		e.thumb, e.err = thumbnailer(data)
		if e.err == nil {
			e.accent, _ = accenter(data, e.thumb)
		}
	})
	if e.err != nil {
		return coverArt{}, false
	}
	return coverArt{Hash: hash, Data: data, Thumb: e.thumb, Accent: e.accent}, true
}

// markStored records that the database now holds these images, so the tracks
// that follow carry only the hash.
func (c *artCache) markStored(hashes []string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, h := range hashes {
		if c.entries[h] != nil {
			c.entries[h] = &artEntry{stored: true}
		}
	}
}
