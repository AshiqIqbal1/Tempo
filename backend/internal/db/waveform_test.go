package db

import (
	"bytes"
	"path/filepath"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func peakBytes(v byte) []byte { return bytes.Repeat([]byte{v}, 120) }

func TestWaveformMissingIsNotStored(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	_, ok, err := database.GetWaveform(id)
	if err != nil {
		t.Fatal(err)
	}
	if ok {
		t.Fatal("a track with no analysis reported one")
	}
}

func TestWaveformRoundTrip(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	want := models.Waveform{Size: 1234, ModTime: 99, Peaks: peakBytes(200)}
	if err := database.SaveWaveform(id, want); err != nil {
		t.Fatal(err)
	}
	got, ok, err := database.GetWaveform(id)
	if err != nil || !ok {
		t.Fatalf("get: ok %v err %v", ok, err)
	}
	if got.Size != want.Size || got.ModTime != want.ModTime || !bytes.Equal(got.Peaks, want.Peaks) || got.Failure != "" {
		t.Fatalf("got %+v, want %+v", got, want)
	}
}

func TestWaveformFailureRoundTrip(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	if err := database.SaveWaveform(id, models.Waveform{Size: 5, ModTime: 6, Failure: "decode failed"}); err != nil {
		t.Fatal(err)
	}
	got, ok, err := database.GetWaveform(id)
	if err != nil || !ok {
		t.Fatalf("get: ok %v err %v", ok, err)
	}
	if got.Peaks != nil {
		t.Fatalf("a failed analysis came back with peaks: %v", got.Peaks)
	}
	if got.Failure != "decode failed" {
		t.Fatalf("failure = %q", got.Failure)
	}
}

func TestWaveformSaveReplacesThePreviousRow(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	if err := database.SaveWaveform(id, models.Waveform{Size: 1, Failure: "old"}); err != nil {
		t.Fatal(err)
	}
	if err := database.SaveWaveform(id, models.Waveform{Size: 2, Peaks: peakBytes(9)}); err != nil {
		t.Fatal(err)
	}
	got, _, _ := database.GetWaveform(id)
	if got.Size != 2 || got.Failure != "" || !bytes.Equal(got.Peaks, peakBytes(9)) {
		t.Fatalf("after replace: %+v", got)
	}
}

func TestWaveformIsRemovedWithItsTrack(t *testing.T) {
	database, _ := openTestDB(t)
	id := mustInsert(t, database, "/music/a.mp3")
	if err := database.SaveWaveform(id, models.Waveform{Size: 1, Peaks: peakBytes(1)}); err != nil {
		t.Fatal(err)
	}
	if _, err := database.write.Exec("DELETE FROM tracks WHERE id = ?", id); err != nil {
		t.Fatal(err)
	}
	if _, ok, _ := database.GetWaveform(id); ok {
		t.Fatal("the analysis of a deleted track is still stored")
	}
}

func TestWaveformTableExistsAfterMigration(t *testing.T) {
	_, path := openTestDB(t)
	conn := rawDB(t, filepath.Clean(path))
	var n int
	if err := conn.QueryRow("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'waveforms'").Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 1 {
		t.Fatal("the waveforms table is missing after migrations")
	}
}
