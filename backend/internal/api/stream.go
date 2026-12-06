package api

import (
	"bytes"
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

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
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
	step, err := artWidth(r)
	if err != nil {
		return err
	}
	if step == 0 {
		return a.serveTrackArt(w, r, models.ArtFull, "Album art not found for this track.")
	}
	if step == artwork.ThumbMax {
		return a.serveTrackArt(w, r, models.ArtThumb, "Album art not found for this track.")
	}
	id, err := pathID(r, "id", "Track")
	if err != nil {
		return err
	}
	art, err := a.store.GetTrackArtwork(id, models.ArtFull)
	if err != nil {
		return artError(err, "Album art not found for this track.")
	}
	return a.serveVariant(w, r, art.Hash, step, trackArtCacheControl, func() (models.Artwork, error) { return art, nil })
}

func (a *Router) trackThumbnail(w http.ResponseWriter, r *http.Request) error {
	return a.serveTrackArt(w, r, models.ArtThumb, "Thumbnail not found for this track.")
}

const (
	// trackArtCacheControl is for the per-track art routes. A track's cover can
	// change, so the URL is not immutable.
	trackArtCacheControl = "max-age=2592000"
	// immutableCacheControl is for the hash URL: its content is named by its
	// hash, so it can never change. It is private because the library is for
	// signed-in users: a shared cache must not hand a cover to anyone else.
	immutableCacheControl = "private, max-age=31536000, immutable"
	// variantCacheBytes is how much memory the resized covers may hold (see
	// artwork.Variants). A cover at 512 pixels is about 60 KB, so this keeps
	// around five hundred of them.
	variantCacheBytes = 32 << 20
)

// artWidth reads the w query parameter of the art routes: the width in pixels
// the client needs, snapped up to a step of artwork.VariantSteps. It returns 0
// when there is none (or it is empty), and a 400 for anything that is not a
// whole number of at least one.
func artWidth(r *http.Request) (int, error) {
	s := r.URL.Query().Get("w")
	if s == "" {
		return 0, nil
	}
	bad := badRequest(fmt.Sprintf("Unknown width %q: use a whole number of pixels, such as 512.", s))
	if len(s) > 9 {
		return 0, bad
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, bad
		}
	}
	w, err := strconv.Atoi(s)
	if err != nil || w < 1 {
		return 0, bad
	}
	return artwork.SnapStep(w), nil
}

// artError turns a store error into the response for a cover: a 404 with the
// message when there is none, a 500 otherwise.
func artError(err error, missing string) error {
	if errors.Is(err, sql.ErrNoRows) {
		return notFound(missing)
	}
	return internalError(err)
}

// serveTrackArt serves the cover of the track in the path, by its id. It is the
// route the released app uses; the bytes are the ones /api/v1/art/{hash} serves.
func (a *Router) serveTrackArt(w http.ResponseWriter, r *http.Request, size models.ArtSize, missing string) error {
	id, err := pathID(r, "id", "Track")
	if err != nil {
		return err
	}
	art, err := a.store.GetTrackArtwork(id, size)
	if errors.Is(err, sql.ErrNoRows) {
		return notFound(missing)
	}
	if err != nil {
		return internalError(err)
	}
	serveArtwork(w, r, art, size, trackArtCacheControl)
	return nil
}

// artByHash serves GET /api/v1/art/{hash}?size=full|thumb or ?w=pixels. A
// cover is named by the SHA-256 of its bytes, so the response never changes: it
// carries an ETag and an immutable year-long Cache-Control, and a client that
// sends the ETag back gets 304. w asks for the cover scaled down to the next
// step of artwork.VariantSteps at or above it, and wins over size.
func (a *Router) artByHash(w http.ResponseWriter, r *http.Request) error {
	hash := r.PathValue("hash")
	if !artwork.ValidHash(hash) {
		return badRequest("The art hash must be 64 lower-case hexadecimal characters.")
	}
	step, err := artWidth(r)
	if err != nil {
		return err
	}
	var size models.ArtSize
	switch s := r.URL.Query().Get("size"); s {
	case "", "full":
		size = models.ArtFull
	case "thumb":
		size = models.ArtThumb
	default:
		return badRequest(fmt.Sprintf("Unknown size %q: use full or thumb.", s))
	}
	switch {
	case step == artwork.ThumbMax:
		size = models.ArtThumb
	case step > artwork.ThumbMax:
		return a.serveVariant(w, r, hash, step, immutableCacheControl, func() (models.Artwork, error) {
			return a.store.GetArtwork(hash, models.ArtFull)
		})
	}
	art, err := a.store.GetArtwork(hash, size)
	if err != nil {
		return artError(err, "Album art not found.")
	}
	serveArtwork(w, r, art, size, immutableCacheControl)
	return nil
}

// serveVariant serves a cover scaled down to step, a width above the
// thumbnail's. load returns the full cover, and is called only when the answer
// is not already known. A cover that is not larger than step is sent as it is,
// with the type and validator of the full cover, and so is one that cannot be
// decoded (as before variants existed).
func (a *Router) serveVariant(w http.ResponseWriter, r *http.Request, hash string, step int, cacheControl string, load func() (models.Artwork, error)) error {
	const missing = "Album art not found."
	var full models.Artwork
	var loaded bool
	var loadErr error
	data, resized, err := a.variants.Get(hash, step, func() ([]byte, error) {
		art, err := load()
		if err != nil {
			loadErr = err
			return nil, err
		}
		full, loaded = art, true
		return art.Data, nil
	})
	if loadErr != nil {
		return artError(loadErr, missing)
	}
	if err != nil {
		a.logger.Warn("resizing a cover", "hash", hash, "width", step, "error", err)
	}
	if resized && err == nil {
		serveBytes(w, r, "image/jpeg", `"`+hash+`-w`+strconv.Itoa(step)+`"`, data, cacheControl)
		return nil
	}
	if !loaded {
		art, err := load()
		if err != nil {
			return artError(err, missing)
		}
		full = art
	}
	serveArtwork(w, r, full, models.ArtFull, cacheControl)
	return nil
}

// serveArtwork writes a cover with its type and a validator built from its
// hash. http.ServeContent answers If-None-Match and Range.
func serveArtwork(w http.ResponseWriter, r *http.Request, art models.Artwork, size models.ArtSize, cacheControl string) {
	etag := `"` + art.Hash + `"`
	contentType := art.MIME
	if size == models.ArtThumb {
		// A thumbnail is not in the format of its cover.
		etag = `"` + art.Hash + `-thumb"`
		contentType = imageContentType(art.Data)
	}
	serveBytes(w, r, contentType, etag, art.Data, cacheControl)
}

// serveBytes writes an image with its validator. http.ServeContent answers
// If-None-Match and Range.
func serveBytes(w http.ResponseWriter, r *http.Request, contentType, etag string, data []byte, cacheControl string) {
	h := w.Header()
	h.Set("Content-Type", contentType)
	h.Set("Cache-Control", cacheControl)
	h.Set("ETag", etag)
	http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
}

// imageContentType sniffs a stored image so a PNG is not labeled JPEG.
func imageContentType(data []byte) string {
	if t := http.DetectContentType(data); strings.HasPrefix(t, "image/") {
		return t
	}
	return "image/jpeg"
}
