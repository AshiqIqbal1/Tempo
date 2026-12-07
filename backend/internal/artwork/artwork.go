// Package artwork identifies, describes and shrinks album covers. A cover is
// named by the SHA-256 of its bytes, so the same picture embedded in every
// track of an album is stored, resized and cached once.
package artwork

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"net/http"
	"strings"

	// Decoders for the cover formats players embed.
	_ "image/gif"
	_ "image/png"

	"github.com/nfnt/resize"
)

const (
	// ThumbMax is the longest side of a thumbnail, in pixels.
	ThumbMax = 256
	// thumbQuality is the JPEG quality of thumbnails.
	thumbQuality = 90
	// maxPixels is the largest cover that is decoded. A picture header can
	// claim a size that would need gigabytes to decode, and a cover is never
	// close to this large.
	maxPixels = 64 << 20
)

// Hash returns the name of a cover: the SHA-256 of its bytes in lower-case hex.
func Hash(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// ValidHash reports whether s has the form of a Hash.
func ValidHash(s string) bool {
	if len(s) != sha256.Size*2 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// Info describes a cover.
type Info struct {
	MIME          string
	Width, Height int
}

// Describe returns the type of a cover, sniffed from its bytes, and its size
// in pixels. Bytes that are not an image the decoders know keep a type
// (image/jpeg, which is what covers nearly always are) and a size of zero, so
// describing never fails.
func Describe(data []byte) Info {
	info := Info{MIME: http.DetectContentType(data)}
	if !strings.HasPrefix(info.MIME, "image/") {
		info.MIME = "image/jpeg"
	}
	if cfg, _, err := image.DecodeConfig(bytes.NewReader(data)); err == nil {
		info.Width, info.Height = cfg.Width, cfg.Height
	}
	return info
}

// ThumbSize returns the size of the thumbnail of a w by h cover: the cover
// scaled down to fit in ThumbMax by ThumbMax with its aspect ratio kept. A
// cover that already fits is not enlarged.
func ThumbSize(w, h int) (int, int) { return fit(w, h, ThumbMax) }

// fit returns the size of a w by h cover scaled down to fit in side by side
// with its aspect ratio kept. A cover that already fits is not enlarged.
func fit(w, h, side int) (int, int) {
	if w <= side && h <= side {
		return w, h
	}
	nw, nh := w, h
	if w > side {
		nw, nh = side, max(1, h*side/w)
	}
	if nh > side {
		nw, nh = max(1, nw*side/nh), side
	}
	return nw, nh
}

// config reads the size a cover's header claims and checks it, so a picture
// that would need gigabytes is refused before any pixel is allocated. It fails
// for bytes that are not an image the decoders know.
func config(data []byte) (image.Config, error) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return cfg, err
	}
	if cfg.Width < 1 || cfg.Height < 1 {
		return cfg, errors.New("the image has no pixels")
	}
	if int64(cfg.Width)*int64(cfg.Height) > maxPixels {
		return cfg, fmt.Errorf("the image is %dx%d, too large to decode", cfg.Width, cfg.Height)
	}
	return cfg, nil
}

// decode decodes a cover after checking its size (see config). It fails for
// bytes that are not an image the decoders know.
func decode(data []byte) (image.Image, error) {
	if _, err := config(data); err != nil {
		return nil, err
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	return img, err
}

// Thumbnail decodes a cover and returns its thumbnail as a JPEG. It fails for
// bytes that are not an image, and for one too large to decode safely.
func Thumbnail(data []byte) ([]byte, error) {
	img, err := decode(data)
	if err != nil {
		return nil, err
	}
	b := img.Bounds()
	if w, h := ThumbSize(b.Dx(), b.Dy()); w != b.Dx() || h != b.Dy() {
		img = resize.Resize(uint(w), uint(h), img, resize.Lanczos3)
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: thumbQuality}); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}
