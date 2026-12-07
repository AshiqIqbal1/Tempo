package artwork

import (
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"testing"
)

func solid(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{R: byte(x), G: byte(y), B: byte(x ^ y), A: 255})
		}
	}
	return img
}

func jpegOf(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, solid(w, h), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func pngOf(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, solid(w, h)); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func dims(t *testing.T, data []byte) (int, int) {
	t.Helper()
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	return cfg.Width, cfg.Height
}

func TestHashIsHexSHA256(t *testing.T) {
	data := []byte("some cover bytes")
	sum := sha256.Sum256(data)
	if got, want := Hash(data), hex.EncodeToString(sum[:]); got != want {
		t.Errorf("Hash = %q, want %q", got, want)
	}
	if !ValidHash(Hash(data)) {
		t.Errorf("ValidHash rejects the hash of real data")
	}
	for _, bad := range []string{"", "abc", Hash(data)[:63], Hash(data) + "0", "G" + Hash(data)[1:], "A" + Hash(data)[1:]} {
		if ValidHash(bad) {
			t.Errorf("ValidHash(%q) = true", bad)
		}
	}
}

// Criterion: given a 1200x600 cover, the thumbnail keeps the 2:1 aspect ratio.
func TestThumbnailKeepsAspectRatio(t *testing.T) {
	for _, tc := range []struct {
		name         string
		w, h         int
		wantW, wantH int
	}{
		{"wide 2:1", 1200, 600, 256, 128},
		{"tall 1:2", 600, 1200, 128, 256},
		{"square", 600, 600, 256, 256},
		{"already small, not enlarged", 100, 50, 100, 50},
		{"very wide, never zero tall", 4000, 3, 256, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			thumb, err := Thumbnail(jpegOf(t, tc.w, tc.h))
			if err != nil {
				t.Fatal(err)
			}
			if w, h := dims(t, thumb); w != tc.wantW || h != tc.wantH {
				t.Errorf("thumbnail of %dx%d is %dx%d, want %dx%d", tc.w, tc.h, w, h, tc.wantW, tc.wantH)
			}
			if w, h := ThumbSize(tc.w, tc.h); w != tc.wantW || h != tc.wantH {
				t.Errorf("ThumbSize(%d, %d) = %dx%d, want %dx%d", tc.w, tc.h, w, h, tc.wantW, tc.wantH)
			}
		})
	}
}

func TestThumbnailOfAPNGIsAJPEG(t *testing.T) {
	thumb, err := Thumbnail(pngOf(t, 600, 600))
	if err != nil {
		t.Fatal(err)
	}
	if _, format, err := image.DecodeConfig(bytes.NewReader(thumb)); err != nil || format != "jpeg" {
		t.Errorf("thumbnail format = %q, err %v, want jpeg", format, err)
	}
}

func TestThumbnailRejectsWhatIsNotAnImage(t *testing.T) {
	if _, err := Thumbnail([]byte("not an image")); err == nil {
		t.Error("Thumbnail of text succeeded")
	}
	if _, err := Thumbnail(nil); err == nil {
		t.Error("Thumbnail of nothing succeeded")
	}
}

// Criterion: given a PNG cover, its type is image/png.
func TestDescribeReportsTypeAndSize(t *testing.T) {
	got := Describe(pngOf(t, 600, 300))
	if got.MIME != "image/png" || got.Width != 600 || got.Height != 300 {
		t.Errorf("Describe(png) = %+v, want image/png 600x300", got)
	}
	got = Describe(jpegOf(t, 1200, 600))
	if got.MIME != "image/jpeg" || got.Width != 1200 || got.Height != 600 {
		t.Errorf("Describe(jpeg) = %+v, want image/jpeg 1200x600", got)
	}
}

// Bytes that do not decode keep a type (sniffed, else JPEG as before) and a
// size of zero, so a stored row never needs a decoder to be served.
func TestDescribeOfBytesThatDoNotDecode(t *testing.T) {
	png := append([]byte("\x89PNG\r\n\x1a\n"), make([]byte, 16)...)
	if got := Describe(png); got.MIME != "image/png" || got.Width != 0 || got.Height != 0 {
		t.Errorf("Describe(truncated png) = %+v, want image/png 0x0", got)
	}
	if got := Describe([]byte("cover")); got.MIME != "image/jpeg" {
		t.Errorf("Describe(text) mime = %q, want the image/jpeg fallback", got.MIME)
	}
}

// pngClaiming returns the first bytes of a PNG whose header says it is w by h.
// DecodeConfig is satisfied by the header alone; decoding it would need
// gigabytes.
func pngClaiming(w, h uint32) []byte {
	var buf bytes.Buffer
	buf.WriteString("\x89PNG\r\n\x1a\n")
	ihdr := make([]byte, 13)
	binary.BigEndian.PutUint32(ihdr[0:], w)
	binary.BigEndian.PutUint32(ihdr[4:], h)
	ihdr[8], ihdr[9] = 8, 2 // 8 bits, RGB
	chunk := append([]byte("IHDR"), ihdr...)
	binary.Write(&buf, binary.BigEndian, uint32(len(ihdr)))
	buf.Write(chunk)
	binary.Write(&buf, binary.BigEndian, crc32.ChecksumIEEE(chunk))
	return buf.Bytes()
}

// A cover that claims an absurd size is refused before anything is allocated
// for it, so a crafted file cannot take the server down at startup or in a scan.
func TestThumbnailRefusesAnImageTooLargeToDecode(t *testing.T) {
	huge := pngClaiming(60000, 60000)
	if got := Describe(huge); got.Width != 60000 || got.Height != 60000 {
		t.Fatalf("the crafted header is not read as 60000x60000: %+v", got)
	}
	if _, err := Thumbnail(huge); err == nil {
		t.Error("Thumbnail accepted a 60000x60000 image")
	}
}
