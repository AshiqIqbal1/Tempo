package scanner

import (
	"bytes"
	"database/sql"
	"encoding/binary"
	"fmt"
	"image"
	"image/jpeg"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"syscall"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	_ "modernc.org/sqlite"
)

// cover is the front cover embedded in every test file.
var cover = func() []byte {
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for i := range img.Pix {
		img.Pix[i] = byte(i)
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		panic(err)
	}
	return buf.Bytes()
}()

// writeMP3 writes a short MPEG-1 Layer III file with an ID3v2.3 tag that
// holds the given text frames and cover.
func writeMP3(t *testing.T, path, title, artist, album, year string) {
	t.Helper()
	var frames bytes.Buffer
	writeFrame := func(id string, body []byte) {
		frames.WriteString(id)
		binary.Write(&frames, binary.BigEndian, uint32(len(body)))
		frames.Write([]byte{0, 0})
		frames.Write(body)
	}
	for _, f := range [][2]string{{"TIT2", title}, {"TPE1", artist}, {"TALB", album}, {"TYER", year}} {
		writeFrame(f[0], append([]byte{0}, f[1]...)) // ISO-8859-1 text
	}
	// Latin-1, MIME type, front cover, empty description, JPEG data.
	writeFrame("APIC", append([]byte("\x00image/jpeg\x00\x03\x00"), cover...))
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

const (
	childMusicEnv = "TEMPO_SCAN_CHILD_MUSIC"
	childDBEnv    = "TEMPO_SCAN_CHILD_DB"
)

func TestMain(m *testing.M) {
	if music := os.Getenv(childMusicEnv); music != "" {
		database, err := db.New(os.Getenv(childDBEnv))
		if err == nil {
			err = Scan(music, database)
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// fakeFFprobe puts an ffprobe on PATH that logs each file it is asked about
// to the returned log and reports a duration of 2.5 s. When asked about the
// file named by $TEMPO_FFPROBE_KILL it kills the scanning process instead,
// the way a container restart interrupts a scan.
func fakeFFprobe(t *testing.T) (logPath string) {
	t.Helper()
	bin := t.TempDir()
	logPath = filepath.Join(bin, "probed.log")
	script := `#!/bin/sh
for f; do :; done
echo "$f" >> "$TEMPO_FFPROBE_LOG"
if [ "$f" = "$TEMPO_FFPROBE_KILL" ]; then kill -KILL "$PPID"; exit 1; fi
echo 2.5
`
	if err := os.WriteFile(filepath.Join(bin, "ffprobe"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("TEMPO_FFPROBE_LOG", logPath)
	return logPath
}

func probed(t *testing.T, logPath string) []string {
	t.Helper()
	b, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}
	return strings.Fields(string(b))
}

func countRows(t *testing.T, conn *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	if err := conn.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// TestInterruptedScanKeepsArtAndPlaylists kills a scan between two files and
// checks that every track it stored already has its cover and auto playlist
// entries, and that the next scan adds the rest without probing the files
// already stored.
func TestInterruptedScanKeepsArtAndPlaylists(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs a POSIX shell and signals")
	}
	logPath := fakeFFprobe(t)
	dir := t.TempDir()
	music := filepath.Join(dir, "music")
	dbPath := filepath.Join(dir, "tempo.db")
	// filepath.Walk visits these in this order.
	early := []string{
		filepath.Join(music, "A", "One", "01.mp3"),
		filepath.Join(music, "A", "One", "02.mp3"),
		filepath.Join(music, "Piranesi", "part1.mp3"),
	}
	late := []string{
		filepath.Join(music, "Zed", "Last", "01.mp3"),
		filepath.Join(music, "Zed", "Last", "02.mp3"),
	}
	writeMP3(t, early[0], "A 2022 1", "A", "One", "2022")
	writeMP3(t, early[1], "A 2022 2", "A", "One", "2022")
	writeMP3(t, early[2], "Piranesi 1", "Susanna Clarke", "Piranesi", "2020")
	writeMP3(t, late[0], "Zed 2024 1", "Zed", "Last", "2024")
	writeMP3(t, late[1], "Zed 2024 2", "Zed", "Last", "2024")

	cmd := exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), childMusicEnv+"="+music, childDBEnv+"="+dbPath, "TEMPO_FFPROBE_KILL="+late[0])
	var stderr strings.Builder
	cmd.Stderr = &stderr
	err := cmd.Run()
	if ws, ok := cmd.ProcessState.Sys().(syscall.WaitStatus); !ok || !ws.Signaled() || ws.Signal() != syscall.SIGKILL {
		t.Fatalf("scan was not killed: %v\n%s", err, stderr.String())
	}

	conn, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	ids := trackIDs(t, conn)
	if len(ids) != len(early) {
		t.Fatalf("interrupted scan stored %v, want the %d files before the kill", ids, len(early))
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM art WHERE data = ?", cover); n != len(early) {
		t.Errorf("interrupted scan stored %d covers for %d tracks", n, len(early))
	}
	if got, want := playlistTitles(t, conn, "2021-2026"), []string{"A 2022 1", "A 2022 2"}; !equal(got, want) {
		t.Errorf("2021-2026 after the interrupted scan = %v, want %v", got, want)
	}
	if got, want := playlistTitles(t, conn, "Audiobooks"), []string{"Piranesi 1"}; !equal(got, want) {
		t.Errorf("Audiobooks after the interrupted scan = %v, want %v", got, want)
	}

	if err := os.Remove(logPath); err != nil {
		t.Fatal(err)
	}
	database, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	if err := Scan(music, database); err != nil {
		t.Fatal(err)
	}

	if got := probed(t, logPath); !equal(got, late) {
		t.Errorf("rescan probed %v, want only the new files %v", got, late)
	}
	after := trackIDs(t, conn)
	if len(after) != len(early)+len(late) {
		t.Errorf("rescan left %d tracks, want %d", len(after), len(early)+len(late))
	}
	for path, id := range ids {
		if after[path] != id {
			t.Errorf("%s changed id from %d to %d", path, id, after[path])
		}
	}
	n := countRows(t, conn, "SELECT COUNT(*) FROM tracks t JOIN art a ON a.track_id = t.id WHERE a.data = ? AND a.thumbnail IS NOT NULL", cover)
	if n != len(after) {
		t.Errorf("%d of %d tracks have their cover after the rescan", n, len(after))
	}
	if got, want := playlistTitles(t, conn, "2021-2026"), []string{"A 2022 1", "A 2022 2", "Zed 2024 1", "Zed 2024 2"}; !equal(got, want) {
		t.Errorf("2021-2026 after the rescan = %v, want %v", got, want)
	}
	if got, want := playlistTitles(t, conn, "Audiobooks"), []string{"Piranesi 1"}; !equal(got, want) {
		t.Errorf("Audiobooks after the rescan = %v, want %v", got, want)
	}
	if n := countRows(t, conn, "SELECT COUNT(*) FROM tracks WHERE duration = 2.5"); n != len(after) {
		t.Errorf("%d of %d tracks have the duration ffprobe reported", n, len(after))
	}
}
