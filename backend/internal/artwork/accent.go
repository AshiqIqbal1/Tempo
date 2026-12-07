package artwork

import (
	"fmt"
	"image"

	"github.com/nfnt/resize"
)

const (
	// accentSide is the longest side, in pixels, that a cover is scaled down to
	// before its colours are counted. A cover that is smaller is not enlarged.
	accentSide = 48
	// hueBuckets is how many equal slices of the colour wheel the histogram has.
	hueBuckets = 24
	// minSaturation and minValue, on a scale of 0 to 255, are how colourful and
	// how bright a pixel must be to count. Below them a pixel is grey, or so
	// dark that its hue is noise from the encoder.
	minSaturation = 40
	minValue      = 40
	// minShare is the percentage of the opaque pixels that must count for the
	// cover to have an accent at all, so a few stray pixels on a grey cover do
	// not give it one.
	minShare = 1
)

// Accent returns the dominant colour of the cover in data as "#RRGGBB" in
// upper-case hex, and true. It returns "" and false when the cover has no
// colour worth using (a greyscale, near black or near white cover, or one
// whose only colour is a few stray pixels) and when data is not an image the
// decoders know or is too large to decode (see decode).
//
// The algorithm:
//
//  1. Scale the cover down to at most 48 pixels on its longest side, which
//     averages away noise and keeps the cost the same for any cover.
//  2. Drop transparent pixels, pixels that are nearly grey (saturation under
//     40/255) and pixels that are nearly black (brightness under 40/255).
//     What is left is the pixels that carry a colour.
//  3. Give each of those pixels a weight of saturation squared times its
//     closeness to mid lightness (a triangle that is 0 at black and at white
//     and 1 at half). A vivid, mid-bright pixel counts far more than a pale or
//     a murky one, so a coloured subject on a white or black background, or a
//     small vivid area on a large muted one, still wins.
//  4. Add each weight to one of 24 hue buckets of 15 degrees. The bucket to
//     use is the one with the most weight when its neighbours are added in
//     half (weights 1, 2, 1), so one hue that falls on both sides of a bucket
//     edge is not outvoted by a smaller area that sits inside one bucket.
//  5. The accent is the weighted mean colour of the pixels in that bucket.
//
// There is no accent when fewer than 1% of the opaque pixels pass step 2.
//
// The same bytes always give the same answer on every platform: the work is
// done in integers, with no random choice, and ties go to the lower bucket.
// Changing the algorithm makes the accents already stored for a library differ
// from what a scan computes for the same cover, so it takes a migration.
func Accent(data []byte) (string, bool) {
	img, err := decode(data)
	if err != nil {
		return "", false
	}
	return accentOf(img)
}

// ThumbAccent returns the accent of a cover's thumbnail, or "" when it has
// none, and whether the thumbnail decoded at all. A thumbnail of at most
// ThumbMax pixels is far cheaper to decode than a cover. When it did not decode
// (no thumbnail was made, or it is damaged) the accent has to come from the
// cover itself: see CoverAccent.
func ThumbAccent(thumb []byte) (accent string, decoded bool) {
	img, err := decode(thumb)
	if err != nil {
		return "", false
	}
	accent, _ = accentOf(img)
	return accent, true
}

// CoverAccent returns the accent of a stored cover: that of its thumbnail when
// the thumbnail decodes, else that of the cover. A thumbnail that decodes and
// has no accent settles it. It is the same picture, so the cover would give no
// accent either, and decoding it would only cost more.
//
// This is the one definition of the accent of a cover. A new cover, a scan and
// the backfill of covers stored before accents existed all use it, so the same
// cover always gets the same accent.
func CoverAccent(full, thumb []byte) (string, bool) {
	if accent, decoded := ThumbAccent(thumb); decoded {
		return accent, accent != ""
	}
	return Accent(full)
}

func accentOf(img image.Image) (string, bool) {
	if b := img.Bounds(); b.Dx() > accentSide || b.Dy() > accentSide {
		img = resize.Thumbnail(accentSide, accentSide, img, resize.Bilinear)
	}

	var (
		weight   [hueBuckets]int64    // the weights of the pixels in a bucket
		sum      [hueBuckets][3]int64 // red, green and blue times weight
		opaque   int
		coloured int
	)
	b := img.Bounds()
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r16, g16, b16, a16 := img.At(x, y).RGBA()
			if a16 < 0x8000 {
				continue // see-through: the cover shows nothing there
			}
			opaque++
			// RGBA is premultiplied by alpha; undo that and drop to 8 bits.
			r := int64(r16) * 0xffff / int64(a16) >> 8
			g := int64(g16) * 0xffff / int64(a16) >> 8
			bl := int64(b16) * 0xffff / int64(a16) >> 8

			hi, lo := max(r, g, bl), min(r, g, bl)
			if hi < minValue {
				continue
			}
			sat := 255 * (hi - lo) / hi
			if sat < minSaturation {
				continue
			}
			coloured++

			// half is how far lightness is from black or white, 0 to 255.
			half := 255 - abs64(hi+lo-255)
			w := sat * sat * half
			bucket := hue(r, g, bl, hi-lo) * hueBuckets / 360
			weight[bucket] += w
			sum[bucket][0] += r * w
			sum[bucket][1] += g * w
			sum[bucket][2] += bl * w
		}
	}
	if coloured == 0 || coloured*100 < opaque*minShare {
		return "", false
	}

	best, bestScore := -1, int64(-1)
	for i := range weight {
		prev, next := (i+hueBuckets-1)%hueBuckets, (i+1)%hueBuckets
		if score := weight[prev] + 2*weight[i] + weight[next]; score > bestScore {
			best, bestScore = i, score
		}
	}
	w := weight[best]
	if w == 0 {
		// The neighbours won, but the winner has no pixels of its own to
		// average. The weights are zero only at pure white or black, which the
		// thresholds above have already dropped, so this does not happen.
		return "", false
	}
	mean := func(c int64) int64 { return (c + w/2) / w }
	return fmt.Sprintf("#%02X%02X%02X", mean(sum[best][0]), mean(sum[best][1]), mean(sum[best][2])), true
}

// hue returns the hue of a pixel in whole degrees, 0 up to 359, from its
// channels and the spread between its largest and smallest, which is not zero.
func hue(r, g, b, spread int64) int {
	var h int64
	switch max(r, g, b) {
	case r:
		h = 60 * (g - b) / spread
	case g:
		h = 120 + 60*(b-r)/spread
	default:
		h = 240 + 60*(r-g)/spread
	}
	return int((h + 360) % 360)
}

func abs64(n int64) int64 {
	if n < 0 {
		return -n
	}
	return n
}
