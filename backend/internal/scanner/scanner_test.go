package scanner

import (
	"bytes"
	"database/sql"
	"encoding/binary"
	"os"
	"path/filepath"
	"sort"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	_ "modernc.org/sqlite"
)

// writeMP3 writes a short MPEG-1 Layer III file with an ID3v2.3 tag.
func writeMP3(t *testing.T, path, title, artist, album, year string) {
	t.Helper()
	var frames bytes.Buffer
	for _, f := range [][2]string{{"TIT2", title}, {"TPE1", artist}, {"TALB", album}, {"TYER", year}} {
		body := append([]byte{0}, f[1]...) // ISO-8859-1 text
		frames.WriteString(f[0])
		binary.Write(&frames, binary.BigEndian, uint32(len(body)))
		frames.Write([]byte{0, 0})
		frames.Write(body)
	}
	size := frames.Len()
	var out bytes.Buffer
	out.WriteString("ID3")
	out.Write([]byte{3, 0, 0})
	out.Write([]byte{byte(size >> 21 & 0x7f), byte(size >> 14 & 0x7f), byte(size >> 7 & 0x7f), byte(size & 0x7f)})
	out.Write(frames.Bytes())
	// 40 frames of 128 kbps, 44.1 kHz stereo audio (417 bytes each, about 1 s).
	frame := make([]byte, 417)
	copy(frame, []byte{0xFF, 0xFB, 0x90, 0x00})
	for i := 0; i < 40; i++ {
		out.Write(frame)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, out.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func trackIDs(t *testing.T, conn *sql.DB) map[string]int64 {
	t.Helper()
	rows, err := conn.Query("SELECT path, id FROM tracks")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	ids := map[string]int64{}
	for rows.Next() {
		var p string
		var id int64
		if err := rows.Scan(&p, &id); err != nil {
			t.Fatal(err)
		}
		ids[p] = id
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return ids
}

func playlistTitles(t *testing.T, conn *sql.DB, name string) []string {
	t.Helper()
	rows, err := conn.Query(`
		SELECT t.title FROM playlist_tracks pt
		JOIN playlists p ON p.id = pt.playlist_id
		JOIN tracks t ON t.id = pt.track_id
		WHERE p.name = ?`, name)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var titles []string
	for rows.Next() {
		var s string
		if err := rows.Scan(&s); err != nil {
			t.Fatal(err)
		}
		titles = append(titles, s)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	sort.Strings(titles)
	return titles
}

// TestRescanAfterAddingFiles reproduces report section 13.5: after new files
// are added, a rescan must leave existing tracks alone, put the new tracks in
// the existing auto playlists, and write no rows under missing playlist ids.
func TestRescanAfterAddingFiles(t *testing.T) {
	dir := t.TempDir()
	music := filepath.Join(dir, "music")
	dbPath := filepath.Join(dir, "tempo.db")
	writeMP3(t, filepath.Join(music, "A", "One", "01.mp3"), "Old 2022 a", "A", "One", "2022")
	writeMP3(t, filepath.Join(music, "A", "One", "02.mp3"), "Old 2022 b", "A", "One", "2022")
	writeMP3(t, filepath.Join(music, "B", "Two", "01.mp3"), "Old 1999", "B", "Two", "1999")
	writeMP3(t, filepath.Join(music, "Piranesi", "part1.mp3"), "Piranesi 1", "Susanna Clarke", "Piranesi", "2020")

	database, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	if err := Scan(music, database); err != nil {
		t.Fatal(err)
	}
	conn, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	before := trackIDs(t, conn)
	if len(before) != 4 {
		t.Fatalf("first scan stored %d tracks, want 4", len(before))
	}
	if got := playlistTitles(t, conn, "2021-2026"); len(got) != 2 {
		t.Fatalf("2021-2026 after first scan = %v, want the two 2022 tracks", got)
	}

	// New files sort first, so every existing file is visited after them.
	writeMP3(t, filepath.Join(music, "AAA", "New", "01.mp3"), "New 2023", "AAA", "New", "2023")
	writeMP3(t, filepath.Join(music, "AAA", "New", "02.mp3"), "New 1990", "AAA", "New", "1990")
	writeMP3(t, filepath.Join(music, "Piranesi", "part2.mp3"), "Piranesi 2", "Susanna Clarke", "Piranesi", "2020")
	if err := Scan(music, database); err != nil {
		t.Fatal(err)
	}

	after := trackIDs(t, conn)
	if len(after) != 7 {
		t.Errorf("rescan stored %d tracks, want 7", len(after))
	}
	for path, id := range before {
		if after[path] != id {
			t.Errorf("%s changed id from %d to %d", path, id, after[path])
		}
	}
	want := []string{"New 2023", "Old 2022 a", "Old 2022 b"}
	if got := playlistTitles(t, conn, "2021-2026"); !equal(got, want) {
		t.Errorf("2021-2026 after rescan = %v, want %v", got, want)
	}
	if got := playlistTitles(t, conn, "Audiobooks"); !equal(got, []string{"Piranesi 1", "Piranesi 2"}) {
		t.Errorf("Audiobooks after rescan = %v", got)
	}

	var orphans, playlists int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM playlist_tracks
		WHERE playlist_id NOT IN (SELECT id FROM playlists)
		   OR track_id NOT IN (SELECT id FROM tracks)`).Scan(&orphans); err != nil {
		t.Fatal(err)
	}
	if orphans != 0 {
		t.Errorf("%d playlist rows point at missing playlists or tracks", orphans)
	}
	if err := conn.QueryRow("SELECT COUNT(*) FROM playlists").Scan(&playlists); err != nil {
		t.Fatal(err)
	}
	if playlists != 2 {
		t.Errorf("%d playlists, want 2", playlists)
	}
}

func equal(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
