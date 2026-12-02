//go:build linux || darwin

package db

import (
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// TestBackupOnFullFilesystem needs a small, real filesystem, so it runs only
// when TEMPO_TEST_SMALL_FS names a directory on one (for example a 2 MB tmpfs
// in Docker, or a 2 MB RAM disk on macOS).
func TestBackupOnFullFilesystem(t *testing.T) {
	small := os.Getenv("TEMPO_TEST_SMALL_FS")
	if small == "" {
		t.Skip("TEMPO_TEST_SMALL_FS not set")
	}
	dir, err := os.MkdirTemp(small, "fullfs")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := buildV0Fixture(t, dir)

	// Grow the database until the filesystem cannot hold a second copy of it.
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	blob := make([]byte, 64<<10)
	for i := 100; ; i++ {
		_, err := conn.Exec("INSERT INTO art (track_id, data) VALUES (?, ?)", i, blob)
		if err != nil {
			t.Fatalf("filling database: %v", err)
		}
		var st syscall.Statfs_t
		if err := syscall.Statfs(dir, &st); err != nil {
			t.Fatal(err)
		}
		dbInfo, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if free := int64(st.Bavail) * int64(st.Bsize); free < dbInfo.Size()/2 {
			break
		}
	}
	conn.Close()
	sum := fileSHA256(t, path)

	database, err := New(path)
	if err == nil {
		database.Close()
		t.Fatal("New succeeded although the backup cannot fit")
	}
	t.Logf("error: %v", err)
	if !strings.Contains(err.Error(), "backup") {
		t.Errorf("error does not mention the backup: %v", err)
	}
	if got := fileSHA256(t, path); got != sum {
		t.Errorf("database file changed")
	}
	leftovers, _ := filepath.Glob(path + ".pre-v1.bak*")
	if len(leftovers) > 0 {
		t.Errorf("partial backup left behind: %v", leftovers)
	}
}
