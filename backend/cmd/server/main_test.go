package main

import (
	"context"
	"database/sql"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/scanner"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

const serverChildEnv = "TEMPO_TEST_RUN_SERVER"

// TestMain lets the tests start the real server as a child process: the test
// binary runs main when the variable is set.
func TestMain(m *testing.M) {
	if os.Getenv(serverChildEnv) != "" {
		main()
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port
}

// A2: SIGTERM during a scan makes the server exit within 10 s with the database
// intact, and the next scan completes the remaining files and covers.
func TestSIGTERMDuringAScanExitsCleanlyAndTheNextScanCompletesIt(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	dir := t.TempDir()
	music := filepath.Join(dir, "music")
	dbPath := filepath.Join(dir, "tempo.db")
	const files = 1500
	for i := 0; i < files; i++ {
		testmedia.Write(t, filepath.Join(music, fmt.Sprintf("Artist %02d", i/50), fmt.Sprintf("Album %03d", i/10), fmt.Sprintf("%02d.mp3", i%10)),
			testmedia.MP3{Title: fmt.Sprintf("Song %d", i), Artist: "A", Album: "B", Year: "2021", Cover: testmedia.Cover(i % 50), Frames: 4})
	}

	cmd := exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), serverChildEnv+"=1", "MUSIC_DIR="+music, "DB_PATH="+dbPath,
		fmt.Sprintf("TEMPO_PORT=%d", freePort(t)), "TEMPO_LOG_FORMAT=json")
	var logs strings.Builder
	cmd.Stderr = &logs
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	t.Cleanup(func() { cmd.Process.Kill() })

	// Wait until the scan has committed some tracks, then stop the server.
	reader, err := sql.Open("sqlite", "file:"+dbPath+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	deadline := time.Now().Add(60 * time.Second)
	var stored int
	for stored == 0 {
		select {
		case err := <-exited:
			t.Fatalf("the server exited before it stored a track: %v\n%s", err, logs.String())
		default:
		}
		if time.Now().After(deadline) {
			t.Fatalf("the scan stored nothing in 60 s\n%s", logs.String())
		}
		_ = reader.QueryRow("SELECT COUNT(*) FROM tracks").Scan(&stored)
		time.Sleep(5 * time.Millisecond)
	}
	begin := time.Now()
	if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-exited:
		if err != nil {
			t.Errorf("the server exited with %v after SIGTERM\n%s", err, logs.String())
		}
	case <-time.After(10 * time.Second):
		t.Fatalf("the server was still running 10 s after SIGTERM\n%s", logs.String())
	}
	if took := time.Since(begin); took > 10*time.Second {
		t.Errorf("shutdown took %v, want at most 10s", took)
	}

	conn, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	var integrity string
	if err := conn.QueryRow("PRAGMA integrity_check").Scan(&integrity); err != nil || integrity != "ok" {
		t.Errorf("integrity_check = %q (err %v)", integrity, err)
	}
	var tracks, covers int
	conn.QueryRow("SELECT COUNT(*) FROM tracks").Scan(&tracks)
	conn.QueryRow("SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL").Scan(&covers)
	if covers != tracks {
		t.Errorf("%d tracks but %d covers after SIGTERM: a track must never be stored without its cover", tracks, covers)
	}
	if tracks >= files {
		t.Fatalf("the scan stored all %d tracks before SIGTERM arrived, so the shutdown did not interrupt it", tracks)
	}

	// The next scan completes the rest.
	database, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	sum, err := scanner.Scan(context.Background(), music, database, scanner.Options{})
	if err != nil {
		t.Fatalf("next scan: %v", err)
	}
	if sum.Added != files-tracks || sum.Unchanged != tracks {
		t.Errorf("next scan summary = %+v, want %d added and %d unchanged", sum, files-tracks, tracks)
	}
	conn.QueryRow("SELECT COUNT(*) FROM tracks").Scan(&tracks)
	conn.QueryRow("SELECT COUNT(*) FROM tracks WHERE art_hash IS NOT NULL").Scan(&covers)
	if tracks != files || covers != files {
		t.Errorf("%d tracks and %d covers after the next scan, want %d of each", tracks, covers, files)
	}
}
