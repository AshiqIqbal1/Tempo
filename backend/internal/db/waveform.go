package db

import (
	"database/sql"
	"errors"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// GetWaveform returns the stored analysis of a track. ok is false when the
// track has not been analysed yet.
func (db *DB) GetWaveform(trackID int64) (w models.Waveform, ok bool, err error) {
	var peaks []byte
	err = db.read.QueryRow(
		"SELECT size, mtime, peaks, failure FROM waveforms WHERE track_id = ?", trackID,
	).Scan(&w.Size, &w.ModTime, &peaks, &w.Failure)
	if errors.Is(err, sql.ErrNoRows) {
		return models.Waveform{}, false, nil
	}
	if err != nil {
		return models.Waveform{}, false, err
	}
	w.Peaks = peaks
	return w, true, nil
}

// SaveWaveform stores the analysis of a track, replacing any earlier one.
func (db *DB) SaveWaveform(trackID int64, w models.Waveform) error {
	var peaks any // NULL for a failed analysis
	if w.Peaks != nil {
		peaks = w.Peaks
	}
	_, err := db.write.Exec(
		`INSERT OR REPLACE INTO waveforms (track_id, size, mtime, peaks, failure)
		 VALUES (?, ?, ?, ?, ?)`,
		trackID, w.Size, w.ModTime, peaks, w.Failure,
	)
	return err
}
