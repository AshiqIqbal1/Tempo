package db

import "time"

// NewPlay is one play to record. StartedAt is stored in Unix seconds and
// PlayedMs is how long the user listened, in milliseconds.
type NewPlay struct {
	UserID, TrackID int64
	StartedAt       time.Time
	PlayedMs        int64
	Source          string
}

// RecordPlay stores one play for a user and returns its id. It returns
// sql.ErrNoRows, and stores nothing, when the track does not exist or a scan
// has marked it missing. The track is checked in the same statement that
// inserts the row, so a track removed a moment ago is not recorded.
func (db *DB) RecordPlay(p NewPlay) (int64, error) {
	var id int64
	err := db.write.QueryRow(`
		INSERT INTO play_events (user_id, track_id, started_at, played_ms, source)
		SELECT ?, id, ?, ?, ? FROM tracks WHERE id = ? AND `+notMissing+`
		RETURNING id
	`, p.UserID, p.StartedAt.Unix(), p.PlayedMs, p.Source, p.TrackID).Scan(&id)
	if err != nil {
		return 0, err
	}
	return id, nil
}
