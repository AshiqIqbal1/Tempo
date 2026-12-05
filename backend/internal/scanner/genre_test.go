package scanner

import (
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
	"github.com/dhowden/tag"
)

// storedGenre returns the genre column of the track at path.
func storedGenre(t *testing.T, e *env, path string) string {
	t.Helper()
	var genre string
	if err := e.conn.QueryRow("SELECT genre FROM tracks WHERE path = ?", path).Scan(&genre); err != nil {
		t.Fatalf("reading the genre of %s: %v", path, err)
	}
	return genre
}

// SD1: a scanned file with a genre tag stores that genre, and the track the
// store returns carries it.
func TestScanStoresTheGenreTag(t *testing.T) {
	e := newEnv(t)
	path := e.file("A/One/01.mp3")
	testmedia.Write(t, path, testmedia.MP3{Title: "Song", Artist: "A", Album: "One", Year: "2022", Genre: "Rock"})

	sum := e.scan(Options{})
	if sum.Added != 1 || sum.Unreadable != 0 {
		t.Fatalf("summary = %+v, want one track added and none unreadable", sum)
	}
	if got := storedGenre(t, e, path); got != "Rock" {
		t.Errorf("stored genre = %q, want Rock", got)
	}
	track, err := e.db.GetTrack(e.trackIDs()[path])
	if err != nil {
		t.Fatal(err)
	}
	if track.Genre != "Rock" {
		t.Errorf("GetTrack genre = %q, want Rock", track.Genre)
	}
}

// SD1: a file without a genre tag stores an empty genre. It is still a
// readable track, not an error.
func TestScanStoresAnEmptyGenreForAFileWithoutOne(t *testing.T) {
	e := newEnv(t)
	path := e.file("A/One/01.mp3")
	testmedia.Write(t, path, testmedia.MP3{Title: "Song", Artist: "A", Album: "One", Year: "2022"})

	sum := e.scan(Options{})
	if sum.Added != 1 || sum.Unreadable != 0 {
		t.Fatalf("summary = %+v, want one track added and none unreadable", sum)
	}
	if got := storedGenre(t, e, path); got != "" {
		t.Errorf("stored genre = %q, want empty", got)
	}
}

// A file retagged with another genre takes it on the next scan.
func TestRescanStoresAChangedGenre(t *testing.T) {
	e := newEnv(t)
	path := e.file("A/One/01.mp3")
	testmedia.Write(t, path, testmedia.MP3{Title: "Song", Artist: "A", Album: "One", Genre: "Rock"})
	touch(t, path, 0)
	e.scan(Options{})

	testmedia.Write(t, path, testmedia.MP3{Title: "Song", Artist: "A", Album: "One", Genre: "Jazz"})
	touch(t, path, time.Minute)
	sum := e.scan(Options{})
	if sum.Updated != 1 {
		t.Fatalf("summary = %+v, want one track updated", sum)
	}
	if got := storedGenre(t, e, path); got != "Jazz" {
		t.Errorf("stored genre = %q, want Jazz", got)
	}
}

// SD1: the tag pass reads the genre and the ReplayGain tags.
func TestTagReaderReadsGenreAndReplayGain(t *testing.T) {
	path := writeTemp(t, testmedia.MP3{
		Title: "Song", Artist: "A", Album: "One", Genre: "Electronic",
		UserText: map[string]string{
			"REPLAYGAIN_TRACK_GAIN": "-6.50 dB",
			"REPLAYGAIN_ALBUM_GAIN": "+2.10 dB",
			"REPLAYGAIN_TRACK_PEAK": "0.988553",
			"REPLAYGAIN_ALBUM_PEAK": "1.000000",
		},
	})
	meta, err := TagReader{}.Read(path)
	if err != nil {
		t.Fatal(err)
	}
	if meta.Genre != "Electronic" {
		t.Errorf("genre = %q, want Electronic", meta.Genre)
	}
	rg := meta.ReplayGain
	assertFloat(t, "track gain", rg.TrackGain, -6.5)
	assertFloat(t, "album gain", rg.AlbumGain, 2.1)
	assertFloat(t, "track peak", rg.TrackPeak, 0.988553)
	assertFloat(t, "album peak", rg.AlbumPeak, 1.0)
}

// A file with no genre and no ReplayGain tags reads as empty, without an error.
func TestTagReaderLeavesGenreAndReplayGainEmptyWhenAbsent(t *testing.T) {
	path := writeTemp(t, testmedia.MP3{Title: "Song", Artist: "A", Album: "One"})
	meta, err := TagReader{}.Read(path)
	if err != nil {
		t.Fatal(err)
	}
	if meta.Genre != "" {
		t.Errorf("genre = %q, want empty", meta.Genre)
	}
	if rg := meta.ReplayGain; rg.TrackGain != nil || rg.AlbumGain != nil || rg.TrackPeak != nil || rg.AlbumPeak != nil {
		t.Errorf("ReplayGain = %+v, want none", rg)
	}
}

// A ReplayGain value that is not a number is ignored, and so is one that is
// not finite. The other tags in the file still count.
func TestTagReaderIgnoresReplayGainValuesItCannotParse(t *testing.T) {
	path := writeTemp(t, testmedia.MP3{
		Title: "Song", Artist: "A", Album: "One",
		UserText: map[string]string{
			"REPLAYGAIN_TRACK_GAIN": "loud",
			"REPLAYGAIN_ALBUM_GAIN": "NaN dB",
			"REPLAYGAIN_TRACK_PEAK": "Inf",
			"REPLAYGAIN_ALBUM_PEAK": "0.75",
		},
	})
	meta, err := TagReader{}.Read(path)
	if err != nil {
		t.Fatal(err)
	}
	rg := meta.ReplayGain
	if rg.TrackGain != nil || rg.AlbumGain != nil || rg.TrackPeak != nil {
		t.Errorf("ReplayGain = %+v, want only the album peak", rg)
	}
	assertFloat(t, "album peak", rg.AlbumPeak, 0.75)
}

// The raw tags of each format name ReplayGain differently: ID3v2 keeps it in
// user text frames, Vorbis comments (FLAC, Ogg, Opus) in lower-cased keys, and
// MP4 in a custom atom named after the tag.
func TestParseReplayGainReadsEveryTagFormat(t *testing.T) {
	cases := []struct {
		name string
		raw  map[string]interface{}
		want [4]float64 // track gain, album gain, track peak, album peak; NaN-free, 0 means absent
	}{
		{
			name: "id3v2 user text frames",
			raw: map[string]interface{}{
				"TIT2":   "Song",
				"TXXX":   &tag.Comm{Description: "REPLAYGAIN_TRACK_GAIN", Text: "-7.20 dB"},
				"TXXX_0": &tag.Comm{Description: "replaygain_track_peak", Text: "0.9"},
				"TXXX_1": &tag.Comm{Description: "MusicBrainz Album Id", Text: "abc"},
			},
			want: [4]float64{-7.2, 0, 0.9, 0},
		},
		{
			name: "vorbis comments",
			raw: map[string]interface{}{
				"title":                 "Song",
				"replaygain_album_gain": "-3.10 dB",
				"replaygain_album_peak": "0.8",
			},
			want: [4]float64{0, -3.1, 0, 0.8},
		},
		{
			name: "mp4 custom atom",
			raw: map[string]interface{}{
				"REPLAYGAIN_TRACK_GAIN": "-1.00 dB",
				"replaygain_track_peak": "0.5",
			},
			want: [4]float64{-1, 0, 0.5, 0},
		},
		{
			name: "a comment frame is not a ReplayGain tag",
			raw: map[string]interface{}{
				"COMM": &tag.Comm{Description: "REPLAYGAIN_TRACK_GAIN", Text: "-9.00 dB"},
			},
		},
		{name: "no tags", raw: nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rg := parseReplayGain(tc.raw)
			for i, got := range []*float64{rg.TrackGain, rg.AlbumGain, rg.TrackPeak, rg.AlbumPeak} {
				if tc.want[i] == 0 {
					if got != nil {
						t.Errorf("field %d = %v, want absent", i, *got)
					}
					continue
				}
				assertFloat(t, tc.name, got, tc.want[i])
			}
		})
	}
}

// A gain of exactly 0 dB is a real value, not an absent one.
func TestParseReplayGainKeepsAZeroGain(t *testing.T) {
	rg := parseReplayGain(map[string]interface{}{"replaygain_track_gain": "0.00 dB"})
	assertFloat(t, "track gain", rg.TrackGain, 0)
}

func assertFloat(t *testing.T, what string, got *float64, want float64) {
	t.Helper()
	if got == nil {
		t.Errorf("%s is absent, want %v", what, want)
		return
	}
	if d := *got - want; d > 1e-9 || d < -1e-9 {
		t.Errorf("%s = %v, want %v", what, *got, want)
	}
}

// writeTemp writes m to a temporary file and returns its path.
func writeTemp(t *testing.T, m testmedia.MP3) string {
	t.Helper()
	path := t.TempDir() + "/song.mp3"
	testmedia.Write(t, path, m)
	return path
}
