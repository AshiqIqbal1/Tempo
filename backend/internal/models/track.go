package models

import "time"

type Track struct {
	ID       int64   `json:"id"`
	Title    string  `json:"title"`
	Artist   string  `json:"artist"`
	Album    string  `json:"album"`
	Path     string  `json:"path"`
	Year     int     `json:"year"`
	Genre    string  `json:"genre"`
	Duration float64 `json:"duration"`
	// ArtHash names the track's cover: GET /api/v1/art/{art_hash}. Tracks
	// with the same cover have the same hash. It is empty, and left out of
	// the JSON, for a track without a cover.
	ArtHash string `json:"art_hash,omitempty"`
	// Accent is the dominant colour of the track's cover as "#RRGGBB" (see
	// artwork.Accent), for the app to tint its player with. It is empty, and
	// left out of the JSON, for a track without a cover, a cover with no
	// colour (greyscale, near black or near white) and a cover whose accent
	// has not been worked out yet.
	Accent string `json:"accent,omitempty"`
}

// ArtSize picks the full cover or its thumbnail.
type ArtSize int

const (
	ArtFull ArtSize = iota
	ArtThumb
)

// Artwork is one stored image, full size or thumbnail. Hash is the SHA-256
// of the full image in hex, and names both. MIME, Width and Height describe
// the full image; Data is the bytes of the size that was asked for.
type Artwork struct {
	Hash          string
	MIME          string
	Width, Height int
	Data          []byte
}

type ArtistGroup struct {
	Artist     string `json:"artist"`
	TrackCount int    `json:"track_count"`
	// PhotoHash names the artist's photo: GET /api/v1/artist-photos/{photo_hash}.
	// It is empty, and left out of the JSON, for an artist without a photo.
	PhotoHash string `json:"photo_hash,omitempty"`
}

// ArtistPhoto is what the server knows about the photo of one artist. A check
// that found no photo is kept too (Hash is empty), so that the artist is not
// looked up again at once.
type ArtistPhoto struct {
	// Key is db.ArtistKey of the name: every spelling of a name shares a record.
	Key  string
	Name string
	// Hash is the SHA-256 of the image in hex, which is also its file name in
	// the photo cache. Empty when the check found no photo.
	Hash string
	// SourceID is the artist's id at the service the photo came from.
	SourceID  string
	CheckedAt time.Time
}

type AlbumGroup struct {
	Album        string `json:"album"`
	Artist       string `json:"artist"`
	TrackCount   int    `json:"track_count"`
	Year         int    `json:"year"`
	FirstTrackID int64  `json:"first_track_id"`
	// Accent is the accent of the cover of the album's first track, as
	// Track.Accent describes it. The album lists (GetAlbums and ListAlbums) set
	// it; the assistant's album lookup does not.
	Accent string `json:"accent,omitempty"`
}

// Playlist is a playlist as the lists show it. A smart playlist fills itself
// from rules (see SmartRules), and its tracks cannot be edited by hand. Smart
// is left out for an ordinary playlist. BuiltIn marks the ones every user has,
// which no one can rename, edit or delete; their ids are negative. Rules is
// set for a smart playlist that its owner made, so an editor can show it.
type Playlist struct {
	ID         int64       `json:"id"`
	Name       string      `json:"name"`
	TrackCount int         `json:"track_count"`
	Smart      bool        `json:"smart,omitempty"`
	BuiltIn    bool        `json:"builtin,omitempty"`
	Rules      *SmartRules `json:"rules,omitempty"`
}

// Waveform is the stored analysis of a track's audio. It is valid only for the
// source file it was computed from, identified by size and modification time.
type Waveform struct {
	Size    int64
	ModTime int64  // Unix nanoseconds
	Peaks   []byte // one value per point, 0..255; nil when the analysis failed
	Failure string // why the analysis failed; empty when it succeeded
}

// Roles an account can have.
const (
	RoleAdmin = "admin"
	RoleUser  = "user"
)

// User is an account. The password hash never leaves the db package except
// through GetUserCredentials.
type User struct {
	ID        int64     `json:"id"`
	Username  string    `json:"username"`
	Role      string    `json:"role"`
	CreatedAt time.Time `json:"created_at"`
	Disabled  bool      `json:"disabled"`
	// MFAEnabled says whether the account has two-step verification on. A setup
	// that was started and not confirmed does not count.
	MFAEnabled bool `json:"mfa_enabled"`
	// MFAEnrollmentRequired is set, and only then present in the JSON, for an
	// admin whom the server's policy requires to use two-step verification and
	// who has not set it up: until they have, the server answers 403
	// mfa_enrollment_required to everything but setting it up, /me and /logout.
	// The database never holds it; the API works it out for every user it sends.
	MFAEnrollmentRequired bool `json:"mfa_enrollment_required,omitempty"`
}

// UserListItem is a User with what an admin needs to see before deleting it:
// deleting an account deletes the playlists it owns.
type UserListItem struct {
	User
	PlaylistCount int `json:"playlist_count"`
}

// Invite is a pending one-time code that lets one person create an account.
// The code itself is only shown when the invite is created.
type Invite struct {
	ID        int64     `json:"id"`
	Role      string    `json:"role"`
	CreatedBy int64     `json:"created_by"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
}
