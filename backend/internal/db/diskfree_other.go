//go:build !(linux || darwin || freebsd)

package db

import "errors"

// freeDiskBytes is not implemented on this platform, so a migration that
// would need a VACUUM skips it.
func freeDiskBytes(string) (uint64, error) {
	return 0, errors.ErrUnsupported
}
