package scanner

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"math/rand"
	"os"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// benchCovers returns n distinct 1000x1000 JPEG covers of about 150 to 250 KB,
// the size the assessment fixture used.
func benchCovers(n int) [][]byte {
	covers := make([][]byte, n)
	for i := range covers {
		rng := rand.New(rand.NewSource(int64(i)))
		img := image.NewRGBA(image.Rect(0, 0, 1000, 1000))
		for y := 0; y < 1000; y++ {
			for x := 0; x < 1000; x++ {
				noise := rng.Intn(48)
				img.Set(x, y, color.RGBA{
					R: byte(x*(i%7+1)/4 + noise),
					G: byte(y*(i%5+1)/4 + noise),
					B: byte((x ^ y) + i*5 + noise),
					A: 255,
				})
			}
		}
		var buf bytes.Buffer
		if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 85}); err != nil {
			panic(err)
		}
		covers[i] = buf.Bytes()
	}
	return covers
}

// benchLibrary writes the fixture library: TEMPO_BENCH_FILES files (default 300)
// in albums of ten, with 51 distinct covers as in the assessment fixture.
func benchLibrary(b *testing.B) (music string, files int) {
	b.Helper()
	files = 300
	if v := os.Getenv("TEMPO_BENCH_FILES"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 {
			b.Fatalf("TEMPO_BENCH_FILES=%q is not a positive number", v)
		}
		files = n
	}
	music = filepath.Join(b.TempDir(), "music")
	covers := benchCovers(51)
	for i := 0; i < files; i++ {
		album := i / 10
		testmedia.Write(b, filepath.Join(music, fmt.Sprintf("Artist %d", album/2), fmt.Sprintf("Album %d", album), fmt.Sprintf("%02d.mp3", i%10)),
			testmedia.MP3{Title: fmt.Sprintf("Track %d", i), Artist: fmt.Sprintf("Artist %d", album/2), Album: fmt.Sprintf("Album %d", album),
				Year: strconv.Itoa(1970 + album%56), Cover: covers[album%len(covers)], Frames: 40})
	}
	return music, files
}

// BenchmarkColdScan times a scan of the fixture into an empty database. The
// assessment baseline for 3,073 files was 127.6 s (TEMPO_BENCH_FILES=3073).
func BenchmarkColdScan(b *testing.B) {
	music, files := benchLibrary(b)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		b.StopTimer()
		database, err := db.New(filepath.Join(b.TempDir(), "tempo.db"))
		if err != nil {
			b.Fatal(err)
		}
		b.StartTimer()
		sum, err := Scan(context.Background(), music, database, Options{})
		b.StopTimer()
		database.Close()
		if err != nil || sum.Added != files {
			b.Fatalf("scan = %+v, %v, want %d added", sum, err, files)
		}
	}
	b.ReportMetric(float64(files), "files")
}

// BenchmarkUnchangedRescan times a rescan of the fully scanned fixture. The
// assessment baseline for 3,073 files was 72 s.
func BenchmarkUnchangedRescan(b *testing.B) {
	music, files := benchLibrary(b)
	database, err := db.New(filepath.Join(b.TempDir(), "tempo.db"))
	if err != nil {
		b.Fatal(err)
	}
	defer database.Close()
	if _, err := Scan(context.Background(), music, database, Options{}); err != nil {
		b.Fatal(err)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		sum, err := Scan(context.Background(), music, database, Options{})
		if err != nil || sum.Unchanged != files {
			b.Fatalf("rescan = %+v, %v, want %d unchanged", sum, err, files)
		}
	}
	b.ReportMetric(float64(files), "files")
}
