package scanner

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"math"
	"os"
	"sort"
	"strconv"
	"strings"

	"github.com/dhowden/tag"
	"github.com/nfnt/resize"
	taglib "github.com/wtolson/go-taglib"
)

// Meta is what a Reader finds in an audio file. Title, Artist, Album and Genre
// are empty when the file has no such tag.
type Meta struct {
	Title, Artist, Album, Genre string
	Year                        int
	// Duration is in seconds. taglib reports whole seconds, which is enough to
	// display; the player reports exact durations.
	Duration       float64
	Art, Thumbnail []byte
	// ReplayGain is the loudness the file's tags state. The scan does not store
	// it yet.
	ReplayGain ReplayGain
}

// ReplayGain holds the ReplayGain tags of a file. A nil field means the file
// has no such tag, or its value is not a number. Gains are in decibels. A peak
// is a linear sample value, where 1 is full scale.
type ReplayGain struct {
	TrackGain, AlbumGain *float64
	TrackPeak, AlbumPeak *float64
}

// A Reader reads the tags, duration and cover of one audio file. It returns an
// error for a file that is not playable audio. Scan calls Read from several
// goroutines at once, and a test can count the calls to prove an unchanged
// library costs none.
type Reader interface {
	Read(path string) (Meta, error)
}

// TagReader reads files with taglib (tags and duration) and dhowden/tag (cover
// and ReplayGain). It never starts another process.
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
		Genre:    strings.TrimSpace(tl.Genre()),
		Year:     tl.Year(),
		Duration: tl.Length().Seconds(),
	}
	// taglib accepts some MP3s that hold no audio at all.
	if tl.Length() == 0 && tl.Bitrate() == 0 && tl.Samplerate() == 0 && tl.Channels() == 0 {
		return Meta{}, errNoAudio
	}
	m.Art, m.Thumbnail, m.ReplayGain = readEmbedded(path)
	return m, nil
}

// readEmbedded returns what the taglib wrapper cannot: the cover embedded in
// the file at path and its thumbnail (nils if it has none that decodes), and
// the ReplayGain tags. One pass over the file serves both.
func readEmbedded(path string) (art, thumb []byte, rg ReplayGain) {
	file, err := os.Open(path)
	if err != nil {
		return nil, nil, rg
	}
	defer file.Close()
	meta, err := tag.ReadFrom(file)
	if err != nil {
		return nil, nil, rg
	}
	rg = parseReplayGain(meta.Raw())
	pic := meta.Picture()
	if pic == nil {
		return nil, nil, rg
	}
	thumb, err = generateThumbnail(pic.Data)
	if err != nil {
		return nil, nil, rg
	}
	return pic.Data, thumb, rg
}

// parseReplayGain finds the ReplayGain tags in the raw tags dhowden/tag reads.
// ID3v2 keeps them in user text frames (TXXX, with the name as description),
// Vorbis comments (FLAC, Ogg, Opus) under lower-cased keys, and MP4 in custom
// atoms named after the tag. Names compare ignoring case. A value that is not
// a finite number is ignored, so a badly tagged file is read, not failed.
func parseReplayGain(raw map[string]interface{}) ReplayGain {
	// Visit the keys in order, so a file that repeats a tag always gives the
	// same answer.
	keys := make([]string, 0, len(raw))
	for k := range raw {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	var rg ReplayGain
	for _, key := range keys {
		name, text := key, ""
		switch v := raw[key].(type) {
		case string:
			text = v
		case *tag.Comm:
			if !strings.HasPrefix(key, "TXXX") && !strings.HasPrefix(key, "TXX") {
				continue
			}
			name, text = v.Description, v.Text
		default:
			continue
		}
		var field **float64
		switch strings.ToLower(strings.TrimSpace(name)) {
		case "replaygain_track_gain":
			field = &rg.TrackGain
		case "replaygain_album_gain":
			field = &rg.AlbumGain
		case "replaygain_track_peak":
			field = &rg.TrackPeak
		case "replaygain_album_peak":
			field = &rg.AlbumPeak
		default:
			continue
		}
		if *field != nil {
			continue
		}
		if f, ok := parseReplayGainValue(text); ok {
			*field = &f
		}
	}
	return rg
}

// parseReplayGainValue reads a number such as "-6.50 dB", "+2.1" or "0.988".
func parseReplayGainValue(s string) (float64, bool) {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && strings.EqualFold(s[len(s)-2:], "db") {
		s = strings.TrimSpace(s[:len(s)-2])
	}
	f, err := strconv.ParseFloat(s, 64)
	if err != nil || math.IsNaN(f) || math.IsInf(f, 0) {
		return 0, false
	}
	return f, true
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
