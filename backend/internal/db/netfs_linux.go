package db

import (
	"fmt"
	"syscall"
)

// filesystemType returns the type of the filesystem holding dir, by its
// statfs magic number (see statfs(2)).
func filesystemType(dir string) (string, error) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(dir, &st); err != nil {
		return "", err
	}
	switch uint32(st.Type) {
	case 0x6969:
		return "nfs", nil
	case 0xFF534D42:
		return "cifs", nil
	case 0x517B:
		return "smb", nil
	case 0xFE534D42:
		return "smb2", nil
	}
	return fmt.Sprintf("0x%x", uint32(st.Type)), nil
}
