// Package transcode shrinks tracks for mobile data by transcoding them to
// Opus in Ogg on demand. Results are kept in a size-capped disk cache with
// least-recently-served eviction, the number of concurrent ffmpeg processes is
// capped, and concurrent requests for the same track and preset share one
// transcode. Original files are never modified.
package transcode

import (
	"errors"
	"fmt"
	"strings"
)

// Preset is a streaming quality. Bitrate is the Opus target in bits per
// second; Original (Bitrate 0) means the file is served untouched.
type Preset struct {
	Name    string
	Bitrate int
}

// The presets accepted by the quality query parameter.
var (
	Original = Preset{Name: "original"}
	High     = Preset{Name: "high", Bitrate: 128_000}
	Medium   = Preset{Name: "medium", Bitrate: 96_000}
	Low      = Preset{Name: "low", Bitrate: 64_000}
)

// ErrUnknownQuality is returned by ParseQuality for an unrecognised value.
var ErrUnknownQuality = errors.New("unknown quality")

// ParseQuality maps a quality query value to a preset. An empty value means
// Original, so URLs without the parameter keep their current behaviour.
func ParseQuality(s string) (Preset, error) {
	switch strings.ToLower(s) {
	case "", Original.Name:
		return Original, nil
	case High.Name:
		return High, nil
	case Medium.Name:
		return Medium, nil
	case Low.Name:
		return Low, nil
	}
	return Original, fmt.Errorf("%w %q: use original, high, medium or low", ErrUnknownQuality, s)
}

// bitrateTolerance is the percentage a lossy source's measured bitrate may
// exceed the target and still count as "at or below" it. Measured bitrates
// include container overhead and VBR jitter, so a 128 kbps MP3 can measure
// slightly above 128000; re-encoding it to Opus 128k would cost quality and
// CPU for almost no saving.
const bitrateTolerance = 5

// shouldTranscode reports whether a source is worth transcoding to p. Lossless
// sources always are. A lossy source already at or below the target bitrate is
// served as is, because transcoding it would lose quality without saving data.
func shouldTranscode(info sourceInfo, p Preset) bool {
	if info.Codec == "" || p.Bitrate <= 0 {
		return false
	}
	if isLossless(info.Codec) {
		return true
	}
	br := info.Bitrate
	if br <= 0 && info.Duration > 0 && info.Size > 0 {
		br = int64(float64(info.Size) * 8 / info.Duration)
	}
	if br <= 0 {
		return true // unknown bitrate: transcoding is the safe way to cap it
	}
	return br*100 > int64(p.Bitrate)*(100+bitrateTolerance)
}

func isLossless(codec string) bool {
	switch codec {
	case "flac", "alac", "ape", "wavpack", "tta", "tak", "mlp", "truehd",
		"wmalossless", "shorten", "mp4als":
		return true
	}
	return strings.HasPrefix(codec, "pcm_") || strings.HasPrefix(codec, "dsd_")
}

// estimateSize predicts the transcoded size so the cache can make room before
// writing. Opus VBR lands near its target; the margin covers Ogg overhead and
// loud material. Without a duration the source size is a safe upper bound.
func estimateSize(info sourceInfo, p Preset) int64 {
	if info.Duration <= 0 {
		return info.Size
	}
	return int64(info.Duration*float64(p.Bitrate)/8*1.1) + 16<<10
}

// ffmpegArgs builds the ffmpeg argument list. The input is passed with the
// file: protocol prefix so names starting with "-" or containing ":" are never
// read as options or other protocols, and exec.Command passes each argument
// as is (no shell). Output goes to stdout so the caller controls the file.
func ffmpegArgs(src string, info sourceInfo, p Preset) []string {
	args := []string{
		"-nostdin", "-hide_banner", "-loglevel", "error",
		"-threads", "1", "-filter_threads", "1",
		"-i", "file:" + src,
		"-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1",
		"-c:a", "libopus", "-b:a", fmt.Sprint(p.Bitrate), "-threads", "1",
	}
	if info.Channels > 2 {
		args = append(args, "-ac", "2")
	}
	return append(args, "-f", "ogg", "pipe:1")
}
