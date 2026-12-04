package api

import (
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
)

// audioTypes maps audio file extensions to their media types. It is explicit
// because the system MIME database varies by platform (m4b is missing from
// most, and macOS reports flac as audio/x-flac).
var audioTypes = map[string]string{
	".mp3":  "audio/mpeg",
	".flac": "audio/flac",
	".m4a":  "audio/mp4",
	".m4b":  "audio/mp4",
	".mp4":  "audio/mp4",
	".aac":  "audio/aac",
	".ogg":  "audio/ogg",
	".oga":  "audio/ogg",
	".opus": "audio/ogg",
	".wav":  "audio/wav",
}

func audioContentType(path string) string {
	ext := strings.ToLower(filepath.Ext(path))
	if t, ok := audioTypes[ext]; ok {
		return t
	}
	if t := mime.TypeByExtension(ext); t != "" {
		return t
	}
	return "application/octet-stream"
}

var (
	errOutsideMusicDir = errors.New("file is outside MUSIC_DIR")
	errTranscoderBusy  = &apiError{
		status:  http.StatusServiceUnavailable,
		code:    "unavailable",
		message: "Every transcode slot is busy. Retry shortly, or play the original quality.",
	}
)

func (a *Router) streamTrack(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "Track")
	if err != nil {
		return err
	}
	quality := r.URL.Query().Get("quality")
	preset, err := transcode.ParseQuality(quality)
	if err != nil {
		return badRequest(fmt.Sprintf("Unknown quality %q: use original, high, medium or low.", quality))
	}
	track, err := a.store.GetTrack(id)
	if errors.Is(err, sql.ErrNoRows) {
		return notFound("Track not found.")
	}
	if err != nil {
		return internalError(err)
	}

	// The MUSIC_DIR check runs first for every quality, so ffprobe and
	// ffmpeg only ever see files inside the music folder.
	f, realFile, err := a.openAudio(track.Path)
	switch {
	case errors.Is(err, errOutsideMusicDir):
		a.logger.Warn("refused to stream a file outside MUSIC_DIR",
			"request_id", infoFrom(r).id, "track_id", id, "path", track.Path)
		return notFound("The audio file for this track is not available.")
	case errors.Is(err, fs.ErrNotExist):
		return notFound("The audio file for this track is not available.")
	case err != nil:
		return internalError(err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return internalError(err)
	}
	if !info.Mode().IsRegular() {
		return notFound("The audio file for this track is not available.")
	}

	// A player reads a stream at playback pace and may pause for minutes, so
	// the server-wide read and write timeouts do not apply here. Dead peers
	// are still detected by TCP keep-alive.
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Time{})
	_ = rc.SetWriteDeadline(time.Time{})

	// The transcoder gets the resolved path, not the stored one, so a symlink
	// re-pointed after the check is not followed. It declines (returns false)
	// for quality=original, sources not worth transcoding and ffmpeg failures,
	// and the original file is served instead.
	served, err := a.transcoder.Serve(w, r, track.ID, realFile, preset)
	if errors.Is(err, transcode.ErrBusy) {
		return errTranscoderBusy
	}
	if served {
		return nil
	}
	w.Header().Set("Content-Type", audioContentType(f.Name()))
	http.ServeContent(w, r, info.Name(), info.ModTime(), f)
	return nil
}

// openAudio opens path only if its real location, after resolving every
// symlink, is inside the real music folder, and also returns that real
// location. The file is opened through os.Root so a symlink swapped in after
// the check still cannot escape.
func (a *Router) openAudio(path string) (*os.File, string, error) {
	root, err := realPath(a.musicDir)
	if err != nil {
		return nil, "", fmt.Errorf("resolve MUSIC_DIR: %w", err)
	}
	file, err := realPath(path)
	if err != nil {
		return nil, "", err
	}
	rel, err := filepath.Rel(root, file)
	if err != nil || !filepath.IsLocal(rel) {
		return nil, "", errOutsideMusicDir
	}
	f, err := os.OpenInRoot(root, rel)
	if err != nil {
		return nil, "", err
	}
	return f, file, nil
}

func realPath(p string) (string, error) {
	resolved, err := filepath.EvalSymlinks(p)
	if err != nil {
		return "", err
	}
	return filepath.Abs(resolved)
}

func (a *Router) trackArt(w http.ResponseWriter, r *http.Request) error {
	return serveImage(w, r, a.store.GetArt, "Album art not found for this track.")
}

func (a *Router) trackThumbnail(w http.ResponseWriter, r *http.Request) error {
	return serveImage(w, r, a.store.GetThumbnail, "Thumbnail not found for this track.")
}

func serveImage(w http.ResponseWriter, r *http.Request, load func(int64) ([]byte, error), missing string) error {
	id, err := pathID(r, "id", "Track")
	if err != nil {
		return err
	}
	data, err := load(id)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && len(data) == 0) {
		return notFound(missing)
	}
	if err != nil {
		return internalError(err)
	}
	h := w.Header()
	h.Set("Content-Type", imageContentType(data))
	h.Set("Cache-Control", "max-age=2592000")
	h.Set("Content-Length", strconv.Itoa(len(data)))
	_, _ = w.Write(data)
	return nil
}

// imageContentType sniffs the stored image so PNG covers are not labeled JPEG.
func imageContentType(data []byte) string {
	if t := http.DetectContentType(data); strings.HasPrefix(t, "image/") {
		return t
	}
	return "image/jpeg"
}
