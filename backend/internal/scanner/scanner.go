package scanner

import (
	"bytes"
	"cmp"
	"image"
	"image/jpeg"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/dhowden/tag"
	"github.com/nfnt/resize"
	taglib "github.com/wtolson/go-taglib"
)

func _GenerateThumbnail(data []byte) ([]byte, error) {
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	thumb := resize.Resize(256, 256, img, resize.Lanczos3)
	var buf bytes.Buffer
	err = jpeg.Encode(&buf, thumb, &jpeg.Options{Quality: 90})
	return buf.Bytes(), err
}

func getDuration(path string) float64 {
	out, err := exec.Command("ffprobe", "-v", "quiet", "-print_format", "default=noprint_wrappers=1:nokey=1", "-show_entries", "format=duration", path).Output()
	if err != nil {
		return 0
	}
	d, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64)
	if err != nil {
		return 0
	}
	return d
}

var (
	audioExts        = map[string]bool{".mp3": true, ".flac": true, ".m4a": true, ".m4b": true, ".ogg": true, ".opus": true}
	audiobookFolders = map[string]bool{"Piranesi": true, "ProjectHailMary": true}

	// Auto playlists by 5-year ranges
	yearPlaylists = []struct {
		from, to int
		name     string
	}{
		{2021, 2026, "2021-2026"},
	}
)

// Scan stores every audio file under dir that is not stored yet. Each new
// file is written with its cover and its auto playlist entries in one
// transaction, so an interrupted scan loses nothing the next scan cannot add.
func Scan(dir string, database *db.DB) error {
	return filepath.Walk(dir, func(path string, info fs.FileInfo, err error) error {
		if err != nil || info.IsDir() || !audioExts[strings.ToLower(filepath.Ext(path))] {
			return nil
		}
		if stored, err := database.HasTrack(path); err == nil && stored {
			return nil
		}
		if _, _, err := database.InsertTrack(readTrack(dir, path)); err != nil {
			log.Printf("scanner: storing %s: %v", path, err)
		}
		return nil
	})
}

// readTrack reads the tags, duration and cover of the file at path and
// works out the auto playlists it belongs to.
func readTrack(dir, path string) db.NewTrack {
	base := filepath.Base(path)
	t := db.NewTrack{Track: models.Track{
		Title:  strings.TrimSuffix(base, filepath.Ext(base)),
		Artist: "Unknown Artist",
		Album:  "Unknown Album",
		Path:   path,
	}}
	// Use taglib for metadata (handles all formats). If it cannot read the
	// file, keep the filename and look no further for a cover.
	if tl, err := taglib.Read(path); err == nil {
		t.Title = cmp.Or(tl.Title(), t.Title)
		t.Artist = cmp.Or(tl.Artist(), t.Artist)
		t.Album = cmp.Or(tl.Album(), t.Album)
		t.Year = tl.Year()
		tl.Close()
		t.Art, t.Thumbnail = readCover(path)
	}
	t.Duration = getDuration(path)

	for _, r := range yearPlaylists {
		if t.Year >= r.from && t.Year <= r.to {
			t.Playlists = append(t.Playlists, r.name)
		}
	}
	rel, _ := filepath.Rel(dir, path)
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) > 1 && audiobookFolders[parts[0]] {
		t.Playlists = append(t.Playlists, "Audiobooks")
	}
	return t
}

// readCover returns the cover embedded in the file at path and its
// thumbnail, or nils if it has none that decodes.
func readCover(path string) (art, thumb []byte) {
	// Use dhowden/tag for picture extraction (taglib wrapper doesn't support pictures)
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
	thumb, err = _GenerateThumbnail(pic.Data)
	if err != nil {
		return nil, nil
	}
	return pic.Data, thumb
}
