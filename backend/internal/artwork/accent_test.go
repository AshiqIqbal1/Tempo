package artwork

import (
	"bytes"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"runtime"
	"strings"
	"testing"
)

// fill paints the rectangle r of img with c.
func fill(img *image.RGBA, r image.Rectangle, c color.Color) {
	for y := r.Min.Y; y < r.Max.Y; y++ {
		for x := r.Min.X; x < r.Max.X; x++ {
			img.Set(x, y, c)
		}
	}
}

// flat is a w by h image of one colour.
func flat(w, h int, c color.Color) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	fill(img, img.Bounds(), c)
	return img
}

func encodePNG(t testing.TB, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func encodeJPEG(t testing.TB, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// parseHex reads a "#RRGGBB" the analyzer returned.
func parseHex(t testing.TB, s string) (r, g, b int) {
	t.Helper()
	if _, err := fmt.Sscanf(s, "#%02X%02X%02X", &r, &g, &b); err != nil || len(s) != 7 {
		t.Fatalf("accent %q is not #RRGGBB (upper-case hex): %v", s, err)
	}
	return r, g, b
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// wantAccent checks that data has an accent within tol of each channel of want.
func wantAccent(t *testing.T, name string, data []byte, want color.RGBA, tol int) {
	t.Helper()
	got, ok := Accent(data)
	if !ok {
		t.Errorf("%s: no accent, want about #%02X%02X%02X", name, want.R, want.G, want.B)
		return
	}
	r, g, b := parseHex(t, got)
	if abs(r-int(want.R)) > tol || abs(g-int(want.G)) > tol || abs(b-int(want.B)) > tol {
		t.Errorf("%s: accent %s, want within %d of #%02X%02X%02X", name, got, tol, want.R, want.G, want.B)
	}
}

func wantNoAccent(t *testing.T, name string, data []byte) {
	t.Helper()
	if got, ok := Accent(data); ok || got != "" {
		t.Errorf("%s: accent %q, want none", name, got)
	}
}

var (
	red    = color.RGBA{200, 30, 30, 255}
	blue   = color.RGBA{30, 60, 200, 255}
	green  = color.RGBA{20, 180, 60, 255}
	orange = color.RGBA{255, 120, 0, 255}
	white  = color.RGBA{255, 255, 255, 255}
	black  = color.RGBA{0, 0, 0, 255}
)

func TestAccentOfASolidColourIsThatColour(t *testing.T) {
	for _, c := range []color.RGBA{red, blue, green, orange, {255, 0, 0, 255}, {0, 255, 255, 255}, {90, 40, 140, 255}} {
		name := fmt.Sprintf("#%02X%02X%02X", c.R, c.G, c.B)
		got, ok := Accent(encodePNG(t, flat(40, 40, c)))
		if want := name; !ok || got != want {
			t.Errorf("solid %s: accent %q (ok %v), want %s", name, got, ok, want)
		}
	}
}

func TestAccentIsUpperCaseSixDigitHex(t *testing.T) {
	got, ok := Accent(encodePNG(t, flat(8, 8, color.RGBA{10, 171, 205, 255})))
	if !ok || got != "#0AABCD" {
		t.Errorf("accent = %q, %v, want #0AABCD", got, ok)
	}
}

func TestAccentOfAJPEGIsCloseToTheColour(t *testing.T) {
	wantAccent(t, "jpeg red", encodeJPEG(t, flat(100, 100, red)), red, 6)
	wantAccent(t, "jpeg blue", encodeJPEG(t, flat(100, 100, blue)), blue, 6)
}

// A coloured subject on a mostly white or black cover is what the cover looks
// like, not the background.
func TestAccentFindsTheSubjectOnAWhiteOrBlackBackground(t *testing.T) {
	for _, tc := range []struct {
		name string
		bg   color.RGBA
	}{{"white", white}, {"black", black}, {"light grey", color.RGBA{225, 225, 225, 255}}, {"dark grey", color.RGBA{25, 25, 28, 255}}} {
		// 48 px or less is analysed as it is, so the colour is exact.
		small := flat(48, 48, tc.bg)
		fill(small, image.Rect(16, 16, 24, 24), blue) // 64 of 2304 pixels, 2.8%
		wantAccent(t, tc.name+" background, small", encodePNG(t, small), blue, 0)

		// A bigger cover is scaled down first, which blends the subject's edge
		// with the background, so the colour is close and not exact.
		big := flat(600, 600, tc.bg)
		fill(big, image.Rect(250, 250, 350, 350), blue) // 2.8%
		wantAccent(t, tc.name+" background, big", encodePNG(t, big), blue, 25)
		wantAccent(t, tc.name+" background, big jpeg", encodeJPEG(t, big), blue, 40)
	}
}

// A small vivid area outweighs a large muted one.
func TestAccentPrefersAVividMinorityToAMutedMajority(t *testing.T) {
	img := flat(48, 48, color.RGBA{105, 135, 140, 255}) // a dull teal, saturation 25%
	fill(img, image.Rect(0, 0, 48, 14), orange)         // 29% of the pixels
	wantAccent(t, "vivid minority", encodePNG(t, img), orange, 0)
}

// The biggest area of a colour wins between two equally vivid ones.
func TestAccentTakesTheLargerOfTwoEquallyVividAreas(t *testing.T) {
	img := flat(48, 48, red)
	fill(img, image.Rect(0, 0, 48, 16), blue) // a third
	wantAccent(t, "red majority", encodePNG(t, img), red, 0)

	img = flat(48, 48, blue)
	fill(img, image.Rect(0, 0, 48, 16), red)
	wantAccent(t, "blue majority", encodePNG(t, img), blue, 0)
}

// A hue that falls on both sides of a bucket edge must not lose to a smaller
// area that sits wholly inside one bucket.
func TestAccentDoesNotSplitAHueAcrossABucketEdge(t *testing.T) {
	// Hues of 14.4 and 15.6 degrees fall into neighbouring buckets of 15 degrees.
	a := color.RGBA{200, 52, 0, 255}
	b := color.RGBA{200, 48, 0, 255}
	img := flat(48, 48, white)
	fill(img, image.Rect(0, 0, 48, 10), a)      // 21% of the pixels
	fill(img, image.Rect(0, 10, 48, 20), b)     // 21%
	fill(img, image.Rect(0, 20, 48, 35), green) // 31%, one bucket, a little less vivid
	got, ok := Accent(encodePNG(t, img))
	if !ok {
		t.Fatal("no accent")
	}
	r, g, _ := parseHex(t, got)
	if r < 150 || g > 90 {
		t.Errorf("accent %s, want the red that the two buckets share", got)
	}
}

func TestAccentOfAGreyCoverIsNone(t *testing.T) {
	gray := image.NewGray(image.Rect(0, 0, 64, 64))
	for y := 0; y < 64; y++ {
		for x := 0; x < 64; x++ {
			gray.SetGray(x, y, color.Gray{Y: uint8(x * 4)})
		}
	}
	wantNoAccent(t, "greyscale image", encodePNG(t, gray))
	wantNoAccent(t, "greyscale jpeg", encodeJPEG(t, gray))

	rgb := image.NewRGBA(image.Rect(0, 0, 64, 64))
	for y := 0; y < 64; y++ {
		for x := 0; x < 64; x++ {
			v := uint8(y * 4)
			rgb.Set(x, y, color.RGBA{v, v, v, 255})
		}
	}
	wantNoAccent(t, "grey gradient in RGB", encodePNG(t, rgb))
	wantNoAccent(t, "mid grey", encodePNG(t, flat(30, 30, color.RGBA{128, 128, 128, 255})))
	wantNoAccent(t, "barely tinted grey", encodePNG(t, flat(30, 30, color.RGBA{130, 122, 122, 255})))
}

func TestAccentOfNearBlackAndNearWhiteIsNone(t *testing.T) {
	wantNoAccent(t, "black", encodePNG(t, flat(30, 30, black)))
	wantNoAccent(t, "near black", encodePNG(t, flat(30, 30, color.RGBA{8, 8, 11, 255})))
	wantNoAccent(t, "very dark red", encodePNG(t, flat(30, 30, color.RGBA{28, 0, 0, 255})))
	wantNoAccent(t, "white", encodePNG(t, flat(30, 30, white)))
	wantNoAccent(t, "near white", encodePNG(t, flat(30, 30, color.RGBA{250, 250, 247, 255})))
	wantNoAccent(t, "faint pink", encodePNG(t, flat(30, 30, color.RGBA{252, 243, 243, 255})))
	wantNoAccent(t, "near black jpeg", encodeJPEG(t, flat(64, 64, color.RGBA{6, 6, 9, 255})))
}

// A scatter of coloured pixels that is far too small to be what the cover
// looks like does not count.
func TestAccentIgnoresAFewStrayColouredPixels(t *testing.T) {
	img := flat(48, 48, white)
	img.Set(3, 3, red)
	img.Set(40, 7, red)
	wantNoAccent(t, "two stray pixels", encodePNG(t, img))
}

func TestAccentOfTinyImages(t *testing.T) {
	wantAccent(t, "1x1 red", encodePNG(t, flat(1, 1, color.RGBA{255, 0, 0, 255})), color.RGBA{255, 0, 0, 255}, 0)
	wantAccent(t, "2x1", encodePNG(t, flat(2, 1, blue)), blue, 0)
	wantNoAccent(t, "1x1 grey", encodePNG(t, flat(1, 1, color.RGBA{100, 100, 100, 255})))
	wantNoAccent(t, "1x1 black", encodePNG(t, flat(1, 1, black)))
	// A thin strip keeps its aspect ratio when it is scaled.
	wantAccent(t, "1x300 strip", encodePNG(t, flat(1, 300, green)), green, 2)
	wantAccent(t, "300x1 strip", encodePNG(t, flat(300, 1, green)), green, 2)
}

func TestAccentOfAHugeImage(t *testing.T) {
	if testing.Short() {
		t.Skip("decodes a 12 megapixel image")
	}
	wantAccent(t, "4000x3000", encodePNG(t, flat(4000, 3000, green)), green, 2)
}

// A header that claims a size nobody could decode is refused before any
// pixel is allocated.
func TestAccentRefusesAnImageTooLargeToDecode(t *testing.T) {
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	wantNoAccent(t, "60000x60000", pngClaiming(60000, 60000))
	runtime.ReadMemStats(&after)
	if grown := after.TotalAlloc - before.TotalAlloc; grown > 64<<20 {
		t.Errorf("refusing the image allocated %d bytes", grown)
	}
}

func TestAccentOfTransparentImages(t *testing.T) {
	clear := image.NewNRGBA(image.Rect(0, 0, 32, 32))
	wantNoAccent(t, "fully transparent", encodePNG(t, clear))

	// A subject on a transparent background is its own colour, not a blend of
	// it with the black that transparent pixels hold.
	img := image.NewNRGBA(image.Rect(0, 0, 32, 32))
	for y := 8; y < 24; y++ {
		for x := 8; x < 24; x++ {
			img.SetNRGBA(x, y, color.NRGBA{R: 30, G: 60, B: 200, A: 255})
		}
	}
	wantAccent(t, "subject on transparent", encodePNG(t, img), blue, 0)
}

func TestAccentOfBytesThatAreNotAnImageIsNone(t *testing.T) {
	good := encodePNG(t, flat(20, 20, red))
	for name, data := range map[string][]byte{
		"nil":       nil,
		"empty":     {},
		"text":      []byte("this is not a picture"),
		"zeros":     make([]byte, 1000),
		"truncated": good[:len(good)/2],
		"header":    good[:20],
		"html":      []byte(strings.Repeat("<html>", 100)),
	} {
		wantNoAccent(t, name, data)
	}
}

func gradient(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{uint8(x * 5), uint8(y * 2), uint8(x*y + 7), 255})
		}
	}
	return img
}

func TestAccentIsDeterministic(t *testing.T) {
	data := encodePNG(t, gradient(300, 200))
	first, ok := Accent(data)
	if !ok {
		t.Fatal("no accent for a colourful gradient")
	}
	for i := 0; i < 20; i++ {
		if got, _ := Accent(data); got != first {
			t.Fatalf("run %d: accent %s, the first was %s", i, got, first)
		}
	}
}

// The value for a cover that is not scaled is pinned, so a change to the
// algorithm is a decision: the accents stored for existing libraries would no
// longer match what a scan computes for the same cover. (A cover that is
// scaled goes through floating point in the resizer, so it is not pinned.)
func TestAccentOfAGradientIsPinned(t *testing.T) {
	got, ok := Accent(encodePNG(t, gradient(40, 40)))
	if want := "#8622C3"; !ok || got != want {
		t.Errorf("accent = %q, %v, want %s", got, ok, want)
	}
}

func TestAccentDoesNotChangeWithTheImageFormat(t *testing.T) {
	img := flat(120, 120, white)
	fill(img, image.Rect(30, 30, 90, 90), orange)
	fromPNG, ok1 := Accent(encodePNG(t, img))
	fromJPEG, ok2 := Accent(encodeJPEG(t, img))
	if !ok1 || !ok2 {
		t.Fatalf("no accent: png %v, jpeg %v", ok1, ok2)
	}
	r1, g1, b1 := parseHex(t, fromPNG)
	r2, g2, b2 := parseHex(t, fromJPEG)
	if abs(r1-r2) > 12 || abs(g1-g2) > 12 || abs(b1-b2) > 12 {
		t.Errorf("png %s and jpeg %s differ by more than the JPEG loss", fromPNG, fromJPEG)
	}
}

func TestCoverAccentUsesTheThumbnailWhenItDecodes(t *testing.T) {
	full := encodePNG(t, flat(40, 40, red))
	thumb := encodePNG(t, flat(10, 10, blue))
	if got, ok := CoverAccent(full, thumb); !ok || got != "#1E3CC8" {
		t.Errorf("accent = %q, %v, want the thumbnail's #1E3CC8", got, ok)
	}
	// A thumbnail without a colour is the answer too: the cover is the same
	// picture, so decoding it would only be slower.
	grey := encodePNG(t, flat(10, 10, color.RGBA{128, 128, 128, 255}))
	if got, ok := CoverAccent(full, grey); ok {
		t.Errorf("accent = %q, want none for a grey thumbnail", got)
	}
}

func TestCoverAccentFallsBackToTheCover(t *testing.T) {
	full := encodePNG(t, flat(40, 40, red))
	for name, thumb := range map[string][]byte{"none": nil, "empty": {}, "junk": []byte("thumb")} {
		if got, ok := CoverAccent(full, thumb); !ok || got != "#C81E1E" {
			t.Errorf("thumbnail %s: accent = %q, %v, want #C81E1E from the cover", name, got, ok)
		}
	}
	if got, ok := CoverAccent(nil, nil); ok {
		t.Errorf("no image at all: accent = %q", got)
	}
}

func BenchmarkAccentOfAThumbnail(b *testing.B) {
	img := image.NewRGBA(image.Rect(0, 0, ThumbMax, ThumbMax))
	for y := 0; y < ThumbMax; y++ {
		for x := 0; x < ThumbMax; x++ {
			img.Set(x, y, color.RGBA{uint8(x), uint8(y), uint8(x ^ y), 255})
		}
	}
	data := encodeJPEG(b, img)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		Accent(data)
	}
}
