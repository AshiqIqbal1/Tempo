package api

import (
	"context"
	"log/slog"
	"net/http"
	"strings"
	"sync"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
	"github.com/AshiqIqbal1/Tempo/backend/internal/waveform"
)

// Store is the data access the HTTP layer needs. *db.DB implements it.
// Lookups of a single row return sql.ErrNoRows when the row does not exist,
// and AddTrackToPlaylist wraps it when the playlist or the track does not.
// CreatePlaylist returns db.ErrPlaylistExists when the name is taken.
// The List methods are keyset-paginated: they return up to limit items after
// the cursor, and db.ErrInvalidCursor for a cursor they did not make.
type Store interface {
	GetTracks(limit, offset int) ([]models.Track, error)
	GetRandomTracks(limit int) ([]models.Track, error)
	SearchTracks(query string, limit int) ([]models.Track, error)
	GetTrack(id int64) (*models.Track, error)
	TrackExists(id int64) (bool, error)
	GetArt(trackID int64) ([]byte, error)
	GetThumbnail(trackID int64) ([]byte, error)
	GetArtists() ([]models.ArtistGroup, error)
	GetAlbums() ([]models.AlbumGroup, error)
	GetTracksByArtist(artist string) ([]models.Track, error)
	GetTracksByAlbum(album, artist string) ([]models.Track, error)
	ListTracks(after string, limit int) (models.Page[models.Track], error)
	ListAlbums(after string, limit int) (models.Page[models.AlbumGroup], error)
	ListArtists(search, after string, limit int) (models.Page[models.ArtistGroup], error)
	ListArtistTracks(artist, after string, limit int) (models.Page[models.Track], error)
	ListAlbumTracks(album, artist, after string, limit int) (models.Page[models.Track], error)
	ListPlaylistTracks(playlistID int64, after string, limit int) (models.Page[models.Track], error)
	GetPlaylists() ([]models.Playlist, error)
	PlaylistExists(id int64) (bool, error)
	CreatePlaylist(name string) (int64, error)
	GetPlaylistTracks(playlistID int64, limit, offset int) ([]models.Track, error)
	AddTrackToPlaylist(playlistID, trackID int64) error
	RemoveTrackFromPlaylist(playlistID, trackID int64) error
	DeletePlaylist(playlistID int64) error
}

// ScanFunc indexes the music folder. Its context is the server's root context,
// which is canceled at shutdown.
type ScanFunc func(ctx context.Context) error

// Options configures the HTTP API.
type Options struct {
	Store Store
	// MusicDir is the music folder exactly as configured. Track paths are
	// reported relative to it, and only files inside it are streamed.
	MusicDir string
	Version  string
	Logger   *slog.Logger
	Scan     ScanFunc
	// Context is the server's root context. It is canceled when the server
	// starts shutting down; background work started by handlers derives from it.
	Context context.Context
	// Transcoder serves ?quality= streams. It may be nil, in which case every
	// stream is the original file. The router closes it as soon as Context is
	// canceled, so shutdown kills running ffmpeg processes and removes their
	// temporary files instead of waiting for those streams to drain.
	Transcoder *transcode.Manager
	// Waveforms serves GET /api/v1/tracks/{id}/waveform. It may be nil, in
	// which case every track reports its waveform as unavailable.
	Waveforms *waveform.Analyzer
}

// Router is the API's http.Handler. It also runs library scans, one at a time,
// for both POST /scan and the scan at startup.
type Router struct {
	store    Store
	musicDir string
	version  string
	logger   *slog.Logger
	scan     ScanFunc
	baseCtx  context.Context
	mux      *http.ServeMux

	transcoder *transcode.Manager
	waveforms  *waveform.Analyzer

	scanMu   sync.Mutex
	scanning bool
}

// handlerFunc is an HTTP handler that reports failure by returning an error,
// which is written as the JSON error envelope.
type handlerFunc func(w http.ResponseWriter, r *http.Request) error

// NewRouter returns the API handler with logging, request ids, panic recovery
// and JSON errors applied to every route.
func NewRouter(opts Options) *Router {
	a := &Router{
		store:    opts.Store,
		musicDir: opts.MusicDir,
		version:  opts.Version,
		logger:   opts.Logger,
		scan:     opts.Scan,
		baseCtx:  opts.Context,
		mux:      http.NewServeMux(),

		transcoder: opts.Transcoder,
		waveforms:  opts.Waveforms,
	}
	if a.logger == nil {
		a.logger = slog.Default()
	}
	if a.baseCtx == nil {
		a.baseCtx = context.Background()
	}
	if a.version == "" {
		a.version = "dev"
	}
	if a.transcoder != nil {
		context.AfterFunc(a.baseCtx, func() {
			if err := a.transcoder.Close(); err != nil {
				a.logger.Warn("stopping the transcoder", "error", err)
			}
		})
	}

	// The released app calls the routes without a prefix. They keep their
	// shapes until the app moves to /api/v1, and are removed after that.
	a.handle("GET /tracks", a.listTracks)
	a.handle("GET /tracks/search", a.searchTracks)
	a.handle("GET /tracks/shuffle", a.shuffleTracks)
	a.handle("GET /artists", a.listArtists)
	a.handle("GET /artists/tracks", a.artistTracks)
	a.handle("GET /albums", a.listAlbums)
	a.handle("GET /albums/tracks", a.albumTracks)
	a.handle("GET /playlists", a.listPlaylists)
	a.handle("GET /playlists/{id}/tracks", a.playlistTracks)

	// Under /api/v1 every list is {"items":[...],"next":"..."}.
	a.handleV1("GET /tracks", a.v1ListTracks)
	a.handleV1("GET /tracks/search", a.v1SearchTracks)
	a.handleV1("GET /tracks/shuffle", a.v1ShuffleTracks)
	a.handleV1("GET /artists", a.v1ListArtists)
	a.handleV1("GET /artists/tracks", a.v1ArtistTracks)
	a.handleV1("GET /albums", a.v1ListAlbums)
	a.handleV1("GET /albums/tracks", a.v1AlbumTracks)
	a.handleV1("GET /playlists", a.v1ListPlaylists)
	a.handleV1("GET /playlists/{id}/tracks", a.v1PlaylistTracks)

	// New in /api/v1 only: the peak waveform of one track.
	a.handleV1("GET /tracks/{id}/waveform", a.trackWaveform)

	// Routes that are the same in both trees.
	a.handleBoth("GET /health", a.health)
	a.handleBoth("GET /tracks/{id}/stream", a.streamTrack)
	a.handleBoth("GET /tracks/{id}/art", a.trackArt)
	a.handleBoth("GET /tracks/{id}/art/thumbnail", a.trackThumbnail)
	a.handleBoth("POST /scan", a.triggerScan)
	a.handleBoth("POST /playlists", a.createPlaylist)
	a.handleBoth("POST /playlists/{id}/tracks", a.addToPlaylist)
	a.handleBoth("DELETE /playlists/{id}/tracks/{trackId}", a.removeFromPlaylist)
	a.handleBoth("DELETE /playlists/{id}", a.deletePlaylist)
	return a
}

// apiV1 is the prefix of the versioned API.
const apiV1 = "/api/v1"

// handleV1 registers a route under /api/v1. The pattern is written without
// the prefix, such as "GET /tracks".
func (a *Router) handleV1(pattern string, h handlerFunc) {
	method, path, ok := strings.Cut(pattern, " ")
	if !ok {
		panic("route pattern needs a method: " + pattern)
	}
	a.handle(method+" "+apiV1+path, h)
}

// handleBoth registers a route that behaves the same without a prefix and
// under /api/v1.
func (a *Router) handleBoth(pattern string, h handlerFunc) {
	a.handle(pattern, h)
	a.handleV1(pattern, h)
}

func (a *Router) handle(pattern string, h handlerFunc) {
	a.mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
		if err := h(w, r); err != nil {
			writeError(w, r, err)
		}
	})
}
