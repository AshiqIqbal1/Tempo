package db

import (
	"database/sql"
	"errors"
	"sort"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// settingArtistPhotos is the key of the switch that lets the server look up
// artist photos at an outside service. It is off until an admin turns it on.
const settingArtistPhotos = "artist_photos"

func (db *DB) setting(key string) (string, bool, error) {
	var v string
	err := db.read.QueryRow("SELECT value FROM settings WHERE key = ?", key).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false, nil
	}
	return v, err == nil, err
}

func (db *DB) setSetting(key, value string) error {
	_, err := db.write.Exec(`
		INSERT INTO settings (key, value) VALUES (?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

// ArtistPhotosEnabled reports whether artist photos may be looked up. A new
// database says no.
func (db *DB) ArtistPhotosEnabled() (bool, error) {
	v, _, err := db.setting(settingArtistPhotos)
	return v == "on", err
}

// SetArtistPhotosEnabled turns the lookup of artist photos on or off.
func (db *DB) SetArtistPhotosEnabled(on bool) error {
	v := "off"
	if on {
		v = "on"
	}
	return db.setSetting(settingArtistPhotos, v)
}

// ArtistPhotoTargets returns the artists that have at least minTracks tracks,
// sorted by name: the artists the app lists, under their lead artist (see
// PrimaryArtist). Only these names are ever sent to the photo service.
func (db *DB) ArtistPhotoTargets(minTracks int) ([]models.ArtistGroup, error) {
	counts, err := db.artistCounts()
	if err != nil {
		return nil, err
	}
	var out []models.ArtistGroup
	for name, n := range counts {
		if n >= minTracks && strings.TrimSpace(name) != "" {
			out = append(out, models.ArtistGroup{Artist: name, TrackCount: n})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Artist < out[j].Artist })
	return out, nil
}

// ArtistPhotoRecords returns every artist photo record by its key.
func (db *DB) ArtistPhotoRecords() (map[string]models.ArtistPhoto, error) {
	rows, err := db.read.Query("SELECT key, name, hash, source_id, checked_at FROM artist_photos")
	if err != nil {
		return nil, err
	}
	records, err := collect(rows, func(rows *sql.Rows) (models.ArtistPhoto, error) {
		var p models.ArtistPhoto
		var hash sql.NullString
		var checked int64
		err := rows.Scan(&p.Key, &p.Name, &hash, &p.SourceID, &checked)
		p.Hash = hash.String
		p.CheckedAt = time.Unix(checked, 0).UTC()
		return p, err
	})
	if err != nil {
		return nil, err
	}
	out := make(map[string]models.ArtistPhoto, len(records))
	for _, p := range records {
		out[p.Key] = p
	}
	return out, nil
}

// SaveArtistPhoto stores the outcome of looking an artist up, replacing the
// earlier one. An empty Hash records that no photo was found.
func (db *DB) SaveArtistPhoto(p models.ArtistPhoto) error {
	var hash any // nil stores NULL
	if p.Hash != "" {
		hash = p.Hash
	}
	_, err := db.write.Exec(`
		INSERT INTO artist_photos (key, name, hash, source_id, checked_at) VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(key) DO UPDATE SET
			name = excluded.name, hash = excluded.hash,
			source_id = excluded.source_id, checked_at = excluded.checked_at`,
		p.Key, p.Name, hash, p.SourceID, p.CheckedAt.Unix())
	return err
}

// artistPhotoHashes returns the photo hash of each artist that has one, by key.
func (db *DB) artistPhotoHashes() (map[string]string, error) {
	rows, err := db.read.Query("SELECT key, hash FROM artist_photos WHERE hash IS NOT NULL")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	hashes := map[string]string{}
	for rows.Next() {
		var key, hash string
		if err := rows.Scan(&key, &hash); err != nil {
			return nil, err
		}
		hashes[key] = hash
	}
	return hashes, rows.Err()
}

// withPhotos sets the photo of each artist in the list that has one.
func (db *DB) withPhotos(artists []models.ArtistGroup) ([]models.ArtistGroup, error) {
	if len(artists) == 0 {
		return artists, nil
	}
	hashes, err := db.artistPhotoHashes()
	if err != nil || len(hashes) == 0 {
		return artists, err
	}
	for i := range artists {
		artists[i].PhotoHash = hashes[ArtistKey(artists[i].Artist)]
	}
	return artists, nil
}
