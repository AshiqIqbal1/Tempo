// Package testmedia writes tiny, real audio files for tests: MP3s with ID3v2
// tags and an optional embedded cover that taglib and dhowden/tag both read.
package testmedia

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"testing"
)

// MP3 describes a file to write. The zero value is a tagless, coverless clip of
// about one second.
type MP3 struct {
	Title, Artist, Album, Year string
	// Genre is written as a TCON frame; empty writes none.
	Genre string
	// UserText holds user-defined text frames (TXXX) by description, such as
	// "REPLAYGAIN_TRACK_GAIN": "-6.50 dB".
	UserText map[string]string
	// Frames is the number of MPEG frames of audio, about 26 ms each. Zero
	// means 40 (about 1 s).
	Frames int
	// Cover is the embedded front cover (a JPEG or PNG), or nil for none.
	Cover []byte
}

// Cover returns a small JPEG whose pixels depend on seed, so two seeds give
// two different pictures.
func Cover(seed int) []byte {
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for y := 0; y < 16; y++ {
		for x := 0; x < 16; x++ {
			img.Set(x, y, color.RGBA{R: byte(seed*37 + x*9), G: byte(seed*91 + y*13), B: byte(seed*53 + x*y), A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		panic(err)
	}
	return buf.Bytes()
}

// Image returns a w by h picture, a PNG if asPNG is set and a JPEG otherwise,
// whose pixels depend on seed. Use it for covers whose size or type matters.
func Image(w, h, seed int, asPNG bool) []byte {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{R: byte(seed*37 + x/3), G: byte(seed*91 + y/3), B: byte(seed*53 + (x+y)/5), A: 255})
		}
	}
	var buf bytes.Buffer
	var err error
	if asPNG {
		err = png.Encode(&buf, img)
	} else {
		err = jpeg.Encode(&buf, img, nil)
	}
	if err != nil {
		panic(err)
	}
	return buf.Bytes()
}

// Solid returns a w by h picture of one colour, a PNG if asPNG is set and a
// JPEG otherwise. Use it for covers whose colour matters.
func Solid(w, h int, c color.RGBA, asPNG bool) []byte {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	var err error
	if asPNG {
		err = png.Encode(&buf, img)
	} else {
		err = jpeg.Encode(&buf, img, nil)
	}
	if err != nil {
		panic(err)
	}
	return buf.Bytes()
}

// Bytes returns the file content for m.
func (m MP3) Bytes() []byte {
	var frames bytes.Buffer
	writeFrame := func(id string, body []byte) {
		frames.WriteString(id)
		binary.Write(&frames, binary.BigEndian, uint32(len(body)))
		frames.Write([]byte{0, 0})
		frames.Write(body)
	}
	for _, f := range [][2]string{{"TIT2", m.Title}, {"TPE1", m.Artist}, {"TALB", m.Album}, {"TYER", m.Year}, {"TCON", m.Genre}} {
		if f[1] != "" {
			writeFrame(f[0], append([]byte{0}, f[1]...)) // ISO-8859-1 text
		}
	}
	descs := make([]string, 0, len(m.UserText))
	for desc := range m.UserText {
		descs = append(descs, desc)
	}
	sort.Strings(descs)
	for _, desc := range descs {
		// Latin-1, description, NUL, value.
		writeFrame("TXXX", append(append([]byte{0}, desc...), append([]byte{0}, m.UserText[desc]...)...))
	}
	if m.Cover != nil {
		// Latin-1, MIME type, front cover, empty description, picture data.
		mime := http.DetectContentType(m.Cover)
		if mime != "image/png" {
			mime = "image/jpeg"
		}
		writeFrame("APIC", append([]byte("\x00"+mime+"\x00\x03\x00"), m.Cover...))
	}
	var out bytes.Buffer
	if size := frames.Len(); size > 0 {
		out.WriteString("ID3")
		out.Write([]byte{3, 0, 0})
		out.Write([]byte{byte(size >> 21 & 0x7f), byte(size >> 14 & 0x7f), byte(size >> 7 & 0x7f), byte(size & 0x7f)})
		out.Write(frames.Bytes())
	}
	// Frames of 128 kbps, 44.1 kHz stereo audio (417 bytes each).
	n := m.Frames
	if n == 0 {
		n = 40
	}
	frame := make([]byte, 417)
	copy(frame, []byte{0xFF, 0xFB, 0x90, 0x00})
	for i := 0; i < n; i++ {
		out.Write(frame)
	}
	return out.Bytes()
}

// Write writes m to path, creating the folders above it.
func Write(tb testing.TB, path string, m MP3) {
	tb.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		tb.Fatal(err)
	}
	if err := os.WriteFile(path, m.Bytes(), 0o644); err != nil {
		tb.Fatal(err)
	}
}
