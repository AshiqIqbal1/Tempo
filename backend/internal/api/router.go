package api

import (
	"context"
	"log/slog"
	"net/http"
	"sync"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
)

// Store is the data access the HTTP layer needs. *db.DB implements it.
// Lookups of a single row return sql.ErrNoRows when the row does not exist,
// and AddTrackToPlaylist wraps it when the playlist or the track does not.
// CreatePlaylist returns db.ErrPlaylistExists when the name is taken.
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

	a.handle("GET /health", a.health)
	a.handle("GET /tracks", a.listTracks)
	a.handle("GET /tracks/search", a.searchTracks)
	a.handle("GET /tracks/shuffle", a.shuffleTracks)
	a.handle("GET /tracks/{id}/stream", a.streamTrack)
	a.handle("GET /tracks/{id}/art", a.trackArt)
	a.handle("GET /tracks/{id}/art/thumbnail", a.trackThumbnail)
	a.handle("GET /artists", a.listArtists)
	a.handle("GET /artists/tracks", a.artistTracks)
	a.handle("GET /albums", a.listAlbums)
	a.handle("GET /albums/tracks", a.albumTracks)
	a.handle("POST /scan", a.triggerScan)
	a.handle("GET /playlists", a.listPlaylists)
	a.handle("POST /playlists", a.createPlaylist)
	a.handle("GET /playlists/{id}/tracks", a.playlistTracks)
	a.handle("POST /playlists/{id}/tracks", a.addToPlaylist)
	a.handle("DELETE /playlists/{id}/tracks/{trackId}", a.removeFromPlaylist)
	a.handle("DELETE /playlists/{id}", a.deletePlaylist)
	return a
}

func (a *Router) handle(pattern string, h handlerFunc) {
	a.mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
		if err := h(w, r); err != nil {
			writeError(w, r, err)
		}
	})
}
