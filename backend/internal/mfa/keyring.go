// Package mfa is the server side of two-step verification that is not storage
// and not HTTP: the key that seals authenticator secrets, where that key comes
// from, backup code generation, parsing what a person typed as a code, and the
// check at startup that refuses to run without the key. The database side (the
// one verifier, the failure counter, the tables) is in package db.
package mfa

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"strings"
)

const (
	// keyBytes is the size of a key: AES-256.
	keyBytes = 32
	// sealVersion is the first byte of every sealed secret, so the format can
	// change later without guessing.
	sealVersion = 1
)

var (
	// ErrNoKey means no encryption key is available: none was supplied and there
	// is no key file.
	ErrNoKey = errors.New("mfa: no encryption key")
	// ErrUnknownKey means a secret was sealed with a key this ring does not hold.
	ErrUnknownKey = errors.New("mfa: the secret was sealed with a key that is not available")
	// ErrCannotOpen means a sealed secret did not open: it was altered, cut
	// short, or belongs to another account. The error never says more than that.
	ErrCannotOpen = errors.New("mfa: the sealed secret cannot be opened")
)

// ParseKey reads a key written as 64 hexadecimal characters or as base64 (any
// of its four spellings) that stands for exactly 32 bytes, for example the
// output of "openssl rand -base64 32". Surrounding whitespace is ignored. An
// error never contains the value.
func ParseKey(s string) ([]byte, error) {
	s = strings.TrimSpace(s)
	var key []byte
	if len(s) == 2*keyBytes {
		if b, err := hex.DecodeString(s); err == nil {
			key = b
		}
	}
	if key == nil {
		for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
			if b, err := enc.DecodeString(s); err == nil && len(b) == keyBytes {
				key = b
				break
			}
		}
	}
	if len(key) != keyBytes {
		return nil, errors.New("a key must be 32 random bytes written as 64 hexadecimal characters or as base64, for example the output of: openssl rand -base64 32")
	}
	if allZero(key) {
		return nil, errors.New("a key of all zeros is not a key: generate one with: openssl rand -base64 32")
	}
	return key, nil
}

func allZero(b []byte) bool {
	for _, c := range b {
		if c != 0 {
			return false
		}
	}
	return true
}

// KeyID names a key without revealing it: the first 8 bytes of a SHA-256 over a
// fixed label and the key, in hex. It is stored beside each sealed secret so
// that the server knows which key to open it with, and so that a key can be
// replaced later.
func KeyID(key []byte) string {
	h := sha256.New()
	h.Write([]byte("tempo-mfa-key-id-v1\x00"))
	h.Write(key)
	return hex.EncodeToString(h.Sum(nil)[:8])
}

// Keyring seals and opens authenticator secrets with AES-256-GCM. It has one
// active key, which seals, and any number of retired ones, which only open what
// they once sealed. A Keyring never changes after it is made, so it is safe for
// concurrent use, and *Keyring implements db.MFAOpener.
type Keyring struct {
	activeID string
	aeads    map[string]cipher.AEAD
}

// NewKeyring makes a keyring that seals with active and can still open secrets
// sealed with any of retired. Every key must be 32 bytes.
func NewKeyring(active []byte, retired ...[]byte) (*Keyring, error) {
	k := &Keyring{activeID: KeyID(active), aeads: map[string]cipher.AEAD{}}
	for _, key := range append([][]byte{active}, retired...) {
		if len(key) != keyBytes {
			return nil, fmt.Errorf("mfa: a key is %d bytes, want %d", len(key), keyBytes)
		}
		block, err := aes.NewCipher(key)
		if err != nil {
			return nil, err
		}
		aead, err := cipher.NewGCM(block)
		if err != nil {
			return nil, err
		}
		k.aeads[KeyID(key)] = aead
	}
	return k, nil
}

// KeyID is the id of the active key.
func (k *Keyring) KeyID() string { return k.activeID }

// Knows reports whether the ring can open secrets sealed under keyID.
func (k *Keyring) Knows(keyID string) bool { _, ok := k.aeads[keyID]; return ok }

// associatedData binds a sealed secret to its account and key id. A sealed
// secret copied into another account's row, or under another key id, does not open.
func associatedData(userID int64, keyID string) []byte {
	return []byte("tempo/mfa/secret/v1|" + strconv.FormatInt(userID, 10) + "|" + keyID)
}

// Seal encrypts a secret for an account with the active key and returns the
// sealed bytes and the id of the key to store beside them. Every call uses a
// fresh random 12-byte nonce. The layout is the version byte, the nonce, then
// the ciphertext with its 16-byte tag.
func (k *Keyring) Seal(userID int64, secret []byte) ([]byte, string, error) {
	aead := k.aeads[k.activeID]
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, "", err
	}
	out := make([]byte, 0, 1+len(nonce)+len(secret)+aead.Overhead())
	out = append(out, sealVersion)
	out = append(out, nonce...)
	out = aead.Seal(out, nonce, secret, associatedData(userID, k.activeID))
	return out, k.activeID, nil
}

// Open decrypts a sealed secret. It returns ErrUnknownKey when keyID is not a
// key of this ring and ErrCannotOpen for everything else that goes wrong.
func (k *Keyring) Open(userID int64, keyID string, sealed []byte) ([]byte, error) {
	aead, ok := k.aeads[keyID]
	if !ok {
		return nil, ErrUnknownKey
	}
	n := aead.NonceSize()
	if len(sealed) < 1+n+aead.Overhead() || sealed[0] != sealVersion {
		return nil, ErrCannotOpen
	}
	secret, err := aead.Open(nil, sealed[1:1+n], sealed[1+n:], associatedData(userID, keyID))
	if err != nil {
		return nil, ErrCannotOpen
	}
	return secret, nil
}
