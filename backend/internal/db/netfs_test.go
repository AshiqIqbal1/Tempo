package db

import (
	"strings"
	"testing"
)

func TestIsNetworkFS(t *testing.T) {
	for name, want := range map[string]bool{
		"nfs":      true,
		"nfs4":     true,
		"cifs":     true,
		"smb":      true,
		"smb2":     true,
		"smbfs":    true,
		"NFS":      true,
		"ext4":     false,
		"apfs":     false,
		"overlay":  false,
		"tmpfs":    false,
		"virtiofs": false,
		"":         false,
	} {
		if got := isNetworkFS(name); got != want {
			t.Errorf("isNetworkFS(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestLocalTempDirIsNotNetworkFS(t *testing.T) {
	name, err := filesystemType(t.TempDir())
	if err != nil {
		t.Fatalf("filesystemType: %v", err)
	}
	if isNetworkFS(name) {
		t.Errorf("temporary directory reported as network filesystem %q", name)
	}
}

func TestNetworkFSWarning(t *testing.T) {
	msg := networkFSWarning("/data/tempo.db", "nfs")
	for _, want := range []string{"/data", "nfs", "local"} {
		if !strings.Contains(msg, want) {
			t.Errorf("warning %q does not mention %q", msg, want)
		}
	}
}
