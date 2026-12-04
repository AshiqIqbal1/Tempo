package db

import (
	"fmt"
	"path/filepath"
	"strings"
)

// isNetworkFS reports whether fstype names a network filesystem. WAL mode
// relies on shared memory and POSIX locks that NFS and SMB do not provide
// reliably, so the database must live on a local disk.
func isNetworkFS(fstype string) bool {
	switch strings.ToLower(fstype) {
	case "nfs", "nfs4", "cifs", "smb", "smb2", "smb3", "smbfs":
		return true
	}
	return false
}

func networkFSWarning(dbPath, fstype string) string {
	return fmt.Sprintf("WARNING: database %s is on a network filesystem (%s). SQLite in WAL mode can corrupt data there; keep the data directory %s on a local disk.",
		dbPath, fstype, filepath.Dir(dbPath))
}
