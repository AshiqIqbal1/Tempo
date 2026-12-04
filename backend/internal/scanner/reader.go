package scanner

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"os"

	"github.com/dhowden/tag"
	"github.com/nfnt/resize"
	taglib "github.com/wtolson/go-taglib"
)

// Meta is what a Reader finds in an audio file. Title, Artist and Album are
// empty when the file has no such tag.
type Meta struct {
	Title, Artist, Album string
	Year                 int
	// Duration is in seconds. taglib reports whole seconds, which is enough to
	// display; the player reports exact durations.
	Duration       float64
	Art, Thumbnail []byte
}

// A Reader reads the tags, duration and cover of one audio file. It returns an
// error for a file that is not playable audio. Scan calls Read from several
// goroutines at once, and a test can count the calls to prove an unchanged
// library costs none.
type Reader interface {
	Read(path string) (Meta, error)
}

// TagReader reads files with taglib (tags and duration) and dhowden/tag
// (cover). It never starts another process.
type TagReader struct{}

var (
	errEmptyFile = errors.New("the file is empty")
	errNoAudio   = errors.New("no audio stream found in the file")
)

func (TagReader) Read(path string) (Meta, error) {
	info, err := os.Stat(path)
	if err != nil {
		return Meta{}, err
	}
	if info.Size() == 0 {
		return Meta{}, errEmptyFile
	}
	tl, err := taglib.Read(path)
	if err != nil {
		return Meta{}, fmt.Errorf("not readable as audio: %w", err)
	}
	defer tl.Close()
	m := Meta{
		Title:    tl.Title(),
		Artist:   tl.Artist(),
		Album:    tl.Album(),
		Year:     tl.Year(),
		Duration: tl.Length().Seconds(),
	}
	// taglib accepts some MP3s that hold no audio at all.
	if tl.Length() == 0 && tl.Bitrate() == 0 && tl.Samplerate() == 0 && tl.Channels() == 0 {
		return Meta{}, errNoAudio
	}
	m.Art, m.Thumbnail = readCover(path)
	return m, nil
}

// readCover returns the cover embedded in the file at path and its
// thumbnail, or nils if it has none that decodes.
func readCover(path string) (art, thumb []byte) {
	// Use dhowden/tag for picture extraction (the taglib wrapper does not
	// support pictures).
	file, err := os.Open(path)
	if err != nil {
		return nil, nil
	}
	defer file.Close()
	meta, err := tag.ReadFrom(file)
	if err != nil {
		return nil, nil
	}
	pic := meta.Picture()
	if pic == nil {
		return nil, nil
	}
	thumb, err = generateThumbnail(pic.Data)
	if err != nil {
		return nil, nil
	}
	return pic.Data, thumb
}

func generateThumbnail(data []byte) ([]byte, error) {
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	thumb := resize.Resize(256, 256, img, resize.Lanczos3)
	var buf bytes.Buffer
	err = jpeg.Encode(&buf, thumb, &jpeg.Options{Quality: 90})
	return buf.Bytes(), err
}
