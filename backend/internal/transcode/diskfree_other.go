//go:build !(linux || darwin || freebsd)

package transcode

import "errors"

// diskFree is not implemented on this platform; the cache then relies on its
// byte cap alone.
func diskFree(string) (uint64, error) {
	return 0, errors.ErrUnsupported
}
