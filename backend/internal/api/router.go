package api

import (
	"context"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artistphoto"
	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/transcode"
	"github.com/AshiqIqbal1/Tempo/backend/internal/voice"
	"github.com/AshiqIqbal1/Tempo/backend/internal/waveform"
)

// Store is the data access the HTTP layer needs. *db.DB implements it.
// Lookups of a single row return sql.ErrNoRows when the row does not exist,
// and AddTrackToPlaylist wraps it when the playlist or the track does not.
// CreatePlaylist returns db.ErrPlaylistExists when the owner already has a
// playlist with that name. PlaylistAccess returns sql.ErrNoRows for a playlist
// that does not exist and for one that belongs to another user. The account
// methods return db.ErrUserExists, db.ErrSetupDone, db.ErrLastAdmin and
// db.ErrInviteInvalid as their comments say, and sql.ErrNoRows for a missing
// row. The two-step verification methods return the db.ErrMFA... errors that
// their comments in package db name, always after the failed check has been
// counted, and *db.MFALockedError for an account that is locked. The smart playlist methods return sql.ErrNoRows for a smart playlist
// that does not exist, is not smart, or is another user's, and
// db.ErrPlaylistExists when the name is taken; PlaylistRules returns nil for
// a playlist that is not smart. SmartTracks is keyset-paginated like the other
// lists and returns db.ErrInvalidCursor for a cursor it did not make.
// GetSession returns sql.ErrNoRows for a token that is unknown, expired
// or belongs to a disabled user. RecordPlay returns sql.ErrNoRows when the
// track does not exist.
// The List methods and QueryTracks are keyset-paginated: they return up to
// limit items after the cursor, and db.ErrInvalidCursor for a cursor they did
// not make. QueryTracks returns db.ErrInvalidQuery for text it cannot search.
type Store interface {
	GetTracks(limit, offset int) ([]models.Track, error)
	GetRandomTracks(limit int) ([]models.Track, error)
	QueryTracks(q db.Query) (models.Page[models.Track], error)
	GetTrack(id int64) (*models.Track, error)
	TrackExists(id int64) (bool, error)
	GetTrackArtwork(trackID int64, size models.ArtSize) (models.Artwork, error)
	GetArtwork(hash string, size models.ArtSize) (models.Artwork, error)
	GetArtists() ([]models.ArtistGroup, error)
	GetAlbums() ([]models.AlbumGroup, error)
	GetTracksByArtist(artist string) ([]models.Track, error)
	GetTracksByAlbum(album, artist string) ([]models.Track, error)
	ListAlbums(after string, limit int) (models.Page[models.AlbumGroup], error)
	ListArtists(search, after string, limit int) (models.Page[models.ArtistGroup], error)
	ListArtistTracks(artist, after string, limit int) (models.Page[models.Track], error)
	ListAlbumTracks(album, artist, after string, limit int) (models.Page[models.Track], error)
	ListPlaylistTracks(playlistID int64, after string, limit int) (models.Page[models.Track], error)
	GetPlaylists(userID int64) ([]models.Playlist, error)
	CreatePlaylist(ownerID int64, name string) (int64, error)
	GetPlaylistTracks(playlistID int64, limit, offset int) ([]models.Track, error)
	AddTrackToPlaylist(playlistID, trackID int64) error
	RemoveTrackFromPlaylist(playlistID, trackID int64) error
	DeletePlaylist(playlistID int64) error
	PlaylistAccess(id, userID int64) (system bool, err error)
	PlaylistRules(id int64) (*models.SmartRules, error)
	ListSmartPlaylists(userID int64) ([]db.SmartPlaylist, error)
	GetSmartPlaylist(id, userID int64) (db.SmartPlaylist, error)
	CreateSmartPlaylist(ownerID int64, name string, rules models.SmartRules) (int64, error)
	UpdateSmartPlaylist(id, ownerID int64, name *string, rules *models.SmartRules) error
	SmartTracks(q db.SmartQuery) (models.Page[models.Track], error)
	CountSmartTracks(q db.SmartQuery) (int, error)
	DecadeCounts() ([]db.DecadeCount, error)
	AudiobookFolders() ([]string, error)
	SetAudiobookFolders(folders []string) error
	RecordPlay(p db.NewPlay) (int64, error)

	CreateFirstAdmin(username, passwordHash string, now time.Time) (models.User, error)
	CreateUser(username, passwordHash, role string, now time.Time) (models.User, error)
	GetUserCredentials(username string) (models.User, string, error)
	GetUser(id int64) (models.User, error)
	ListUsers() ([]models.UserListItem, error)
	DeleteUser(id int64) error
	SetUserDisabled(id int64, disabled bool, now time.Time) error
	SetPassword(userID int64, passwordHash string, keepSession []byte) error
	UpgradePasswordHash(userID int64, oldHash, newHash string) error
	CreateSession(s db.NewSession) error
	CreatePasswordSession(s db.NewSession, passwordHash string) (bool, error)
	GetSession(tokenHash []byte, now time.Time) (models.User, db.SessionInfo, error)
	TouchSession(tokenHash []byte, lastUsed, expires time.Time) error
	DeleteSession(tokenHash []byte) error
	PurgeSessions(now time.Time) error
	CreateInvite(n db.NewInvite) (models.Invite, error)
	ListInvites(now time.Time) ([]models.Invite, error)
	DeleteInvite(id int64) error
	RedeemInvite(codeHash []byte, username, passwordHash string, now time.Time) (models.User, error)

	StartMFAEnrollment(userID int64, sealed []byte, keyID string, now time.Time) error
	ConfirmMFAEnrollment(userID int64, code db.MFACode, backupHashes [][]byte, now time.Time, open db.MFAOpener, keepSession []byte) error
	DisableMFA(userID int64, code db.MFACode, now time.Time, open db.MFAOpener, keepSession []byte, refuseAdmin bool) error
	RegenerateMFABackupCodes(userID int64, code db.MFACode, hashes [][]byte, now time.Time, open db.MFAOpener) error
	GetMFAStatus(userID int64, now time.Time) (db.MFAStatus, error)
	CreateMFAChallenge(tokenHash []byte, userID int64, passwordHash string, now time.Time) (time.Time, error)
	VerifyMFAChallenge(tokenHash []byte, code db.MFACode, now time.Time, open db.MFAOpener, session db.NewSession) (int64, db.MFAMethod, error)
	ResetMFAAs(actor db.AdminActor, targetID int64, now time.Time) (bool, error)
}

// Scans runs library scans, one at a time. *scanner.Manager implements it.
type Scans interface {
	// Start starts a scan unless one is running, and returns the status of the
	// running scan and whether this call started it. It returns
	// scanner.ErrShuttingDown once the server is stopping.
	Start(trigger string) (status scanner.Status, started bool, err error)
	// Status returns the status of the current scan, or of the last one.
	Status() scanner.Status
	// LastRun returns the scan that finished last, and false before any has.
	LastRun() (scanner.Status, bool)
}

// Options configures the HTTP API.
type Options struct {
	Store Store
	// MusicDir is the music folder exactly as configured. Track paths are
	// reported relative to it, and only files inside it are streamed.
	MusicDir string
	Version  string
	Logger   *slog.Logger
	// Scans runs the library scans that POST /scan requests and GET /scan
	// reports on. It owns the only scan goroutine, so the startup scan and every
	// other trigger go through it too. It is required.
	Scans Scans
	// Context is the server's root context. It is canceled when the server
	// starts shutting down.
	Context context.Context
	// Transcoder serves ?quality= streams. It may be nil, in which case every
	// stream is the original file. The router closes it as soon as Context is
	// canceled, so shutdown kills running ffmpeg processes and removes their
	// temporary files instead of waiting for those streams to drain.
	Transcoder *transcode.Manager
	// Waveforms serves GET /api/v1/tracks/{id}/waveform. It may be nil, in
	// which case every track reports its waveform as unavailable.
	Waveforms *waveform.Analyzer
	// Assistant serves the /api/v1/assistant routes. It may be nil, in which case
	// the assistant is reported off and chat is refused. The caller closes it.
	Assistant *assistant.Service
	// Voice serves POST /api/v1/voice/resolve. It may be nil, in which case the
	// route answers 503. It needs no provider, key or network.
	Voice *voice.Resolver
	// ArtistPhotos serves the /api/v1/artist-photos routes. It may be nil, in
	// which case the admin routes answer 503 and no photo is found. The caller
	// closes it.
	ArtistPhotos *artistphoto.Service
	// SetupCode is the one-time code that creates the first admin through
	// POST /setup. Leave it empty when an admin exists or setup is closed.
	SetupCode string
	// Hasher hashes and verifies passwords. The default is argon2id with the
	// OWASP minimum parameters.
	Hasher PasswordHasher
	// Now is the clock for sessions, invites and rate limits. The default is time.Now.
	Now func() time.Time
	// TrustedProxies are the reverse proxies whose X-Forwarded-For header
	// names the client address. Empty trusts no one.
	TrustedProxies []netip.Prefix
	// MFAKeys provides the key that seals authenticator secrets. It may be nil, in
	// which case nobody can set up two-step verification and an account that has
	// it cannot sign in (503 mfa_unavailable): a missing key never turns the
	// second step off.
	MFAKeys *mfa.Keys
	// RequireAdminMFA makes two-step verification required for admins: an admin
	// who has not set it up gets 403 mfa_enrollment_required from every route but
	// the setup routes, GET /me and POST /logout. It is checked on every request,
	// so it applies to sessions that were open before it was turned on.
	RequireAdminMFA bool
}

// Router is the API's http.Handler.
type Router struct {
	store    Store
	musicDir string
	version  string
	logger   *slog.Logger
	scans    Scans
	baseCtx  context.Context
	mux      *http.ServeMux

	transcoder *transcode.Manager
	waveforms  *waveform.Analyzer
	assistant  *assistant.Service
	voice      *voice.Resolver

	artistPhotos *artistphoto.Service
	// variants makes covers at the widths of artwork.VariantSteps on demand.
	variants *artwork.Variants

	hasher      PasswordHasher
	now         func() time.Time
	setup       *setupGate
	userLimiter *auth.Limiter // sign-in attempts per username
	ipLimiter   *auth.Limiter // sign-in and code attempts per client address
	// trustedProxies are the peers whose X-Forwarded-For names the client.
	trustedProxies []netip.Prefix
	mfaKeys        *mfa.Keys
	// requireAdminMFA is the operator's policy, constant for the life of the router.
	requireAdminMFA bool
	routes          []string // every registered pattern; the tests check each one is protected
	adminRoutes     []string // the patterns only admins may call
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
		scans:    opts.Scans,
		baseCtx:  opts.Context,
		mux:      http.NewServeMux(),

		transcoder: opts.Transcoder,
		waveforms:  opts.Waveforms,
		assistant:  opts.Assistant,
		voice:      opts.Voice,

		artistPhotos: opts.ArtistPhotos,
		variants:     artwork.NewVariants(variantCacheBytes),

		hasher:         opts.Hasher,
		now:            opts.Now,
		setup:          &setupGate{code: opts.SetupCode},
		trustedProxies: opts.TrustedProxies,
		mfaKeys:        opts.MFAKeys,

		requireAdminMFA: opts.RequireAdminMFA,
	}
	if a.hasher == nil {
		a.hasher = auth.NewDefaultHasher()
	}
	if a.now == nil {
		a.now = time.Now
	}
	a.userLimiter = auth.NewLimiter(signInAttemptsPerUsername, signInWindow, a.now)
	a.ipLimiter = auth.NewLimiter(signInAttemptsPerAddress, signInWindow, a.now)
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
	// Every route needs a signed-in user unless it is registered with
	// public (no session) or admin (an admin session).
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

	// New in /api/v1 only: smart playlists. The built-in ones and the user's own
	// are listed with the playlists and read through /playlists/{id}/tracks.
	a.handleV1("POST /smart-playlists", a.createSmartPlaylist)
	a.handleV1("POST /smart-playlists/preview", a.previewSmartPlaylist)
	a.handleV1("PATCH /smart-playlists/{id}", a.updateSmartPlaylist)
	a.adminV1("GET /settings/audiobook-folders", a.getAudiobookFolders)
	a.adminV1("PUT /settings/audiobook-folders", a.putAudiobookFolders)

	// New in /api/v1 only: the peak waveform of one track, a play of one track
	// by the signed-in user, and a cover by the hash of its content.
	a.handleV1("GET /tracks/{id}/waveform", a.trackWaveform)
	a.handleV1("POST /history/plays", a.recordPlay)
	a.handleV1("GET /art/{hash}", a.artByHash)

	// New in /api/v1 only: the assistant. Chat is a stream of server-sent events.
	a.handleV1("GET /assistant/status", a.assistantStatus)
	a.handleV1("GET /assistant/consent", a.assistantConsent)
	a.handleV1("POST /assistant/chat", a.assistantChat)
	// History: the signed-in user's own chats. These read storage and never call a model.
	a.handleV1("GET /assistant/chats", a.assistantChats)
	a.handleV1("GET /assistant/chats/{id}", a.assistantChatByID)

	// New in /api/v1 only: what a person said, resolved to an action without a model.
	a.handleV1("POST /voice/resolve", a.voiceResolve)

	// New in /api/v1 only: the photos of artists. Any signed-in user may fetch a
	// photo by the hash in an artist's photo_hash; only an admin may read or change
	// the setting that lets the server look photos up, or ask for a refresh.
	a.handleV1("GET /artist-photos/{hash}", a.artistPhoto)
	a.adminV1("GET /artist-photos", a.artistPhotosStatus)
	a.adminV1("PUT /artist-photos", a.setArtistPhotos)
	a.adminV1("POST /artist-photos/refresh", a.refreshArtistPhotos)

	// Routes that are the same in both trees.
	a.publicBoth("GET /health", a.health)
	a.publicBoth("POST /setup", a.setupAdmin)
	a.publicBoth("POST /login", a.login)
	a.publicBoth("POST /register", a.register)

	a.handleBoth("POST /logout", a.logout)
	a.handleBoth("GET /me", a.me)
	a.handleBoth("POST /me/password", a.changePassword)

	// New in /api/v1 only: two-step verification. The code step of a sign-in is
	// public like the password step before it; the rest need a session.
	a.publicV1("POST /login/mfa", a.loginMFA)
	a.handleV1("GET /me/mfa", a.mfaStatus)
	a.handleV1("POST /me/mfa/enroll", a.mfaEnrollStart)
	a.handleV1("POST /me/mfa/enroll/confirm", a.mfaEnrollConfirm)
	a.handleV1("POST /me/mfa/backup-codes", a.mfaBackupCodes)
	a.handleV1("POST /me/mfa/disable", a.mfaDisable)
	a.handleBoth("GET /tracks/{id}/stream", a.streamTrack)
	a.handleBoth("GET /tracks/{id}/art", a.trackArt)
	a.handleBoth("GET /tracks/{id}/art/thumbnail", a.trackThumbnail)
	a.handleBoth("POST /playlists", a.createPlaylist)
	a.handleBoth("POST /playlists/{id}/tracks", a.addToPlaylist)
	a.handleBoth("DELETE /playlists/{id}/tracks/{trackId}", a.removeFromPlaylist)
	a.handleBoth("DELETE /playlists/{id}", a.deletePlaylist)

	a.adminBoth("POST /scan", a.triggerScan)
	a.adminBoth("GET /scan", a.scanStatus)
	a.adminBoth("GET /users", a.listUsers)
	a.adminBoth("POST /users", a.createUser)
	a.adminBoth("PATCH /users/{id}", a.updateUser)
	a.adminBoth("DELETE /users/{id}", a.deleteUser)
	// New in /api/v1 only: an administrator ends someone's two-step verification.
	a.adminV1("POST /users/{id}/mfa/reset", a.mfaReset)
	a.adminBoth("GET /invites", a.listInvites)
	a.adminBoth("POST /invites", a.createInvite)
	a.adminBoth("DELETE /invites/{id}", a.deleteInvite)
	return a
}

// apiV1 is the prefix of the versioned API.
const apiV1 = "/api/v1"

// v1Pattern puts the /api/v1 prefix into a route pattern written without it,
// such as "GET /tracks".
func v1Pattern(pattern string) string {
	method, path, ok := strings.Cut(pattern, " ")
	if !ok {
		panic("route pattern needs a method: " + pattern)
	}
	return method + " " + apiV1 + path
}

// handleV1 registers a route under /api/v1 that needs a signed-in user.
func (a *Router) handleV1(pattern string, h handlerFunc) { a.handle(v1Pattern(pattern), h) }

// handleBoth registers a route that behaves the same without a prefix and
// under /api/v1, and needs a signed-in user.
func (a *Router) handleBoth(pattern string, h handlerFunc) {
	a.handle(pattern, h)
	a.handleV1(pattern, h)
}

// publicV1 registers a route under /api/v1 that works without a session.
func (a *Router) publicV1(pattern string, h handlerFunc) { a.public(v1Pattern(pattern), h) }

// publicBoth is handleBoth for a route that works without a session.
func (a *Router) publicBoth(pattern string, h handlerFunc) {
	a.public(pattern, h)
	a.public(v1Pattern(pattern), h)
}

// adminV1 registers a route under /api/v1 that needs a signed-in admin.
func (a *Router) adminV1(pattern string, h handlerFunc) { a.admin(v1Pattern(pattern), h) }

// adminBoth is handleBoth for a route that needs a signed-in admin.
func (a *Router) adminBoth(pattern string, h handlerFunc) {
	a.admin(pattern, h)
	a.admin(v1Pattern(pattern), h)
}

// handle registers a route that needs a signed-in user. It is the default: a
// route is only open if it is registered with public.
func (a *Router) handle(pattern string, h handlerFunc) { a.add(pattern, a.requireSession(pattern, h)) }

// public registers a route that works without a session.
func (a *Router) public(pattern string, h handlerFunc) { a.add(pattern, h) }

// admin registers a route that needs a signed-in admin.
func (a *Router) admin(pattern string, h handlerFunc) {
	a.adminRoutes = append(a.adminRoutes, pattern)
	a.add(pattern, a.requireSession(pattern, a.requireAdmin(h)))
}

func (a *Router) add(pattern string, h handlerFunc) {
	a.routes = append(a.routes, pattern)
	a.mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
		if err := h(w, r); err != nil {
			writeError(w, r, err)
		}
	})
}
