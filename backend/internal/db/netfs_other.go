//go:build !linux && !darwin

package db

// filesystemType is not implemented on this platform.
func filesystemType(string) (string, error) { return "", nil }
