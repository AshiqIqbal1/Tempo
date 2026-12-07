// Package auth holds the security primitives of accounts and sessions:
// password hashing, tokens and one-time codes, the login rate limiter, input
// validation, and the startup and recovery routines for the admin account. It
// knows nothing about HTTP.
package auth

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"runtime"
	"strings"

	"golang.org/x/crypto/argon2"
)

// Params are the argon2id cost parameters.
type Params struct {
	MemoryKiB   uint32
	Iterations  uint32
	Parallelism uint8
}

// DefaultParams is the OWASP minimum for argon2id: 19 MiB, 2 passes, 1 lane.
var DefaultParams = Params{MemoryKiB: 19 * 1024, Iterations: 2, Parallelism: 1}

const (
	saltLen = 16
	keyLen  = 32

	// Limits on what a stored hash may ask of Verify, so that a damaged or
	// hostile database row cannot make the server allocate gigabytes.
	maxMemoryKiB   = 1 << 20
	maxIterations  = 64
	maxParallelism = 32
)

// Hasher hashes and verifies passwords with argon2id. Each operation needs
// the memory of one hash, so Hasher runs only maxConcurrent at a time: a burst
// of logins queues instead of exhausting memory.
type Hasher struct {
	params Params
	sem    chan struct{}
	dummy  string
}

// NewHasher returns a Hasher that creates hashes with p and runs at most
// maxConcurrent hash computations at once (at least 1).
func NewHasher(p Params, maxConcurrent int) *Hasher {
	h := &Hasher{params: p, sem: make(chan struct{}, max(1, maxConcurrent))}
	// A real hash of a password nobody knows, for VerifyDummy.
	secret := make([]byte, 32)
	salt := make([]byte, saltLen)
	_, _ = rand.Read(secret) // crypto/rand.Read never fails
	_, _ = rand.Read(salt)
	h.dummy = encode(p, salt, argon2.IDKey(secret, salt, p.Iterations, p.MemoryKiB, p.Parallelism, keyLen))
	return h
}

// NewDefaultHasher returns the Hasher the server uses: DefaultParams, and as
// many hashes at once as the machine can spare memory for (between 2 and 4,
// each takes about 19 MiB).
func NewDefaultHasher() *Hasher {
	return NewHasher(DefaultParams, max(2, min(4, runtime.NumCPU())))
}

func (h *Hasher) acquire(ctx context.Context) error {
	select {
	case h.sem <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (h *Hasher) release() { <-h.sem }

// Hash returns the encoded argon2id hash of password with a fresh random salt.
func (h *Hasher) Hash(ctx context.Context, password string) (string, error) {
	salt := make([]byte, saltLen)
	_, _ = rand.Read(salt) // crypto/rand.Read never fails
	if err := h.acquire(ctx); err != nil {
		return "", err
	}
	defer h.release()
	p := h.params
	return encode(p, salt, argon2.IDKey([]byte(password), salt, p.Iterations, p.MemoryKiB, p.Parallelism, keyLen)), nil
}

// Verify reports whether password matches the encoded hash, comparing in
// constant time. stale is true when the hash was made with parameters other
// than the Hasher's, so the caller can store a fresh one. An error means the
// hash is malformed or the context ended; it never means a wrong password.
func (h *Hasher) Verify(ctx context.Context, encoded, password string) (ok, stale bool, err error) {
	p, salt, key, err := decode(encoded)
	if err != nil {
		return false, false, err
	}
	if err := h.acquire(ctx); err != nil {
		return false, false, err
	}
	defer h.release()
	got := argon2.IDKey([]byte(password), salt, p.Iterations, p.MemoryKiB, p.Parallelism, uint32(len(key)))
	return subtle.ConstantTimeCompare(got, key) == 1, p != h.params || len(key) != keyLen, nil
}

// VerifyDummy does the work of a failed Verify against a hash that no
// password matches, so that a login for a name that does not exist takes as
// long as one with a wrong password.
func (h *Hasher) VerifyDummy(ctx context.Context, password string) error {
	_, _, err := h.Verify(ctx, h.dummy, password)
	return err
}

// encode writes the PHC string format: $argon2id$v=19$m=...,t=...,p=...$salt$hash.
func encode(p Params, salt, key []byte) string {
	b64 := base64.RawStdEncoding
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s",
		argon2.Version, p.MemoryKiB, p.Iterations, p.Parallelism, b64.EncodeToString(salt), b64.EncodeToString(key))
}

var errBadHash = errors.New("stored password hash is not a valid argon2id hash")

func decode(encoded string) (p Params, salt, key []byte, err error) {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[0] != "" || parts[1] != "argon2id" || parts[2] != fmt.Sprintf("v=%d", argon2.Version) {
		return Params{}, nil, nil, errBadHash
	}
	var m, t, par uint64
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &m, &t, &par); err != nil ||
		parts[3] != fmt.Sprintf("m=%d,t=%d,p=%d", m, t, par) {
		return Params{}, nil, nil, errBadHash
	}
	if par < 1 || par > maxParallelism || t < 1 || t > maxIterations || m < 8*par || m > maxMemoryKiB {
		return Params{}, nil, nil, errBadHash
	}
	b64 := base64.RawStdEncoding
	if salt, err = b64.DecodeString(parts[4]); err != nil || len(salt) < 8 {
		return Params{}, nil, nil, errBadHash
	}
	if key, err = b64.DecodeString(parts[5]); err != nil || len(key) < 16 || len(key) > 64 {
		return Params{}, nil, nil, errBadHash
	}
	return Params{MemoryKiB: uint32(m), Iterations: uint32(t), Parallelism: uint8(par)}, salt, key, nil
}
