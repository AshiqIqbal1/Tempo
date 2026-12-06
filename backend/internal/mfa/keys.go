package mfa

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"sync"
)

// KeyFileName is the key file the server writes in its data folder when no key
// was supplied.
const KeyFileName = "mfa.key"

// maxKeyFileSize stops a wrong path from reading a large file into memory. A
// key is under 100 bytes.
const maxKeyFileSize = 4096

// Source says where the key that seals new secrets comes from.
type Source int

const (
	// SourceNone: there is no key yet.
	SourceNone Source = iota
	// SourceSupplied: TEMPO_MFA_KEY or TEMPO_MFA_KEY_FILE.
	SourceSupplied
	// SourceGenerated: the key file in the data folder.
	SourceGenerated
)

// KeysOptions say where to look for the key.
type KeysOptions struct {
	// Supplied is the key as the operator set it with TEMPO_MFA_KEY or
	// TEMPO_MFA_KEY_FILE (already read from the file), or empty.
	Supplied string
	// Dir is the data folder, where the key file lives and is made.
	Dir string
	// Logger gets the one notice when the key file is made, and a warning for a
	// key file other users can read. It never gets a key. nil means slog.Default().
	Logger *slog.Logger
}

// Keys provides the keyring, following the operator's choice:
//
//   - A key in TEMPO_MFA_KEY or TEMPO_MFA_KEY_FILE is used when there is one.
//   - Otherwise the server uses the key file (KeyFileName in the data folder),
//     and makes it, mode 0600, on the first enrolment (Ensure), with one logged
//     notice. Until then nothing is created, so a server nobody enrols on writes
//     no file.
//   - If both exist, the supplied key seals new secrets and the file's key is
//     kept only to open what it sealed before, so a person who starts with the
//     generated file and later supplies a key keeps their enrolments.
//
// The key protects against someone who gets the database file alone (a backup
// copy, an old .pre-v13.bak, a pasted dump). It does not protect against
// someone who gets the whole data volume while the key file is on it, or the
// memory of the running process.
type Keys struct {
	mu     sync.Mutex
	path   string
	logger *slog.Logger
	ring   *Keyring
	source Source
}

// NewKeys reads the supplied key and the key file, if there are any. It
// creates nothing. It fails if the supplied key or the key file is not a valid
// key, and the error names the setting or the file but never the value.
func NewKeys(o KeysOptions) (*Keys, error) {
	k := &Keys{path: filepath.Join(o.Dir, KeyFileName), logger: o.Logger}
	if k.logger == nil {
		k.logger = slog.Default()
	}
	var supplied []byte
	if o.Supplied != "" {
		var err error
		if supplied, err = ParseKey(o.Supplied); err != nil {
			return nil, fmt.Errorf("TEMPO_MFA_KEY (or the file TEMPO_MFA_KEY_FILE names) is not valid: %w", err)
		}
	}
	fileKey, err := k.loadFile()
	if err != nil {
		return nil, err
	}
	switch {
	case supplied != nil && fileKey != nil:
		k.ring, err = NewKeyring(supplied, fileKey)
		k.source = SourceSupplied
	case supplied != nil:
		k.ring, err = NewKeyring(supplied)
		k.source = SourceSupplied
	case fileKey != nil:
		k.ring, err = NewKeyring(fileKey)
		k.source = SourceGenerated
	}
	if err != nil {
		return nil, err
	}
	return k, nil
}

// Path is where the key file lives, or would be made.
func (k *Keys) Path() string { return k.path }

// Source says where the key that seals new secrets comes from.
func (k *Keys) Source() Source {
	k.mu.Lock()
	defer k.mu.Unlock()
	return k.source
}

// Ring returns the keyring, or ErrNoKey when there is no key yet.
func (k *Keys) Ring() (*Keyring, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.ring == nil {
		return nil, ErrNoKey
	}
	return k.ring, nil
}

// Ensure returns the keyring, making the key file first when there is no key at
// all. It is for the first enrolment. The file is written complete and then
// moved into place, so no one sees half a key, and a key file another process
// made in the meantime is adopted, never replaced.
func (k *Keys) Ensure() (*Keyring, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.ring != nil {
		return k.ring, nil
	}
	key, err := k.loadFile() // another process may have made it since NewKeys
	if err != nil {
		return nil, err
	}
	created := false
	if key == nil {
		if key, created, err = k.createFile(); err != nil {
			return nil, err
		}
	}
	ring, err := NewKeyring(key)
	if err != nil {
		return nil, err
	}
	k.ring, k.source = ring, SourceGenerated
	if created {
		k.logger.Info("created the key file that protects two-step verification secrets in the database. "+
			"Back it up together with the database: without it the enrolments cannot be read. "+
			"To keep the key somewhere else, set TEMPO_MFA_KEY or TEMPO_MFA_KEY_FILE",
			"path", k.path)
	}
	return ring, nil
}

// loadFile reads the key file. It returns nil, nil when there is none.
func (k *Keys) loadFile() ([]byte, error) {
	info, err := os.Stat(k.path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return nil, nil
	case err != nil:
		return nil, fmt.Errorf("key file %s: %w", k.path, err)
	case !info.Mode().IsRegular():
		return nil, fmt.Errorf("key file %s is not a regular file: remove it if nobody uses two-step verification, or restore the key", k.path)
	}
	f, err := os.Open(k.path)
	if err != nil {
		return nil, fmt.Errorf("key file %s: %w", k.path, err)
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, maxKeyFileSize+1))
	if err != nil {
		return nil, fmt.Errorf("key file %s: %w", k.path, err)
	}
	if len(b) > maxKeyFileSize {
		return nil, fmt.Errorf("key file %s is larger than %d bytes, so it is not a key file", k.path, maxKeyFileSize)
	}
	key, err := ParseKey(string(b))
	if err != nil {
		return nil, fmt.Errorf("key file %s does not hold a valid key (%w). If nobody uses two-step verification, delete the file and a new one is made; otherwise restore it from a backup", k.path, err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm()&0o077 != 0 {
		k.logger.Warn("the key file of two-step verification can be read by other users on this machine: run chmod 600 on it",
			"path", k.path, "mode", info.Mode().Perm().String())
	}
	return key, nil
}

// createFile makes the key file with a new random key. It returns the key and
// whether this call made the file; when the file appeared in the meantime it
// returns that file's key instead.
func (k *Keys) createFile() (key []byte, created bool, err error) {
	key = make([]byte, keyBytes)
	if _, err := rand.Read(key); err != nil {
		return nil, false, err
	}
	tmp, err := os.CreateTemp(filepath.Dir(k.path), ".mfa.key.tmp-*") // mode 0600
	if err != nil {
		return nil, false, fmt.Errorf("create the key file %s: %w", k.path, err)
	}
	defer os.Remove(tmp.Name())
	_, werr := tmp.WriteString(base64.StdEncoding.EncodeToString(key) + "\n")
	if serr := tmp.Sync(); werr == nil {
		werr = serr
	}
	if cerr := tmp.Close(); werr == nil {
		werr = cerr
	}
	if werr != nil {
		return nil, false, fmt.Errorf("write the key file %s: %w", k.path, werr)
	}
	// Link fails if the file exists, so a file another process made is never
	// replaced. Where hard links are not supported, a rename does the same job
	// (this process holds the lock and has just seen that there is no file).
	if err := os.Link(tmp.Name(), k.path); err != nil {
		if errors.Is(err, fs.ErrExist) {
			existing, lerr := k.loadFile()
			if lerr != nil || existing == nil {
				return nil, false, fmt.Errorf("the key file %s appeared while it was being made: %w", k.path, errors.Join(lerr, ErrNoKey))
			}
			return existing, false, nil
		}
		if rerr := os.Rename(tmp.Name(), k.path); rerr != nil {
			return nil, false, fmt.Errorf("create the key file %s: %w", k.path, rerr)
		}
	}
	syncDir(filepath.Dir(k.path))
	return key, true, nil
}

// syncDir makes the new directory entry durable where the platform allows it.
func syncDir(dir string) {
	if d, err := os.Open(dir); err == nil {
		_ = d.Sync()
		_ = d.Close()
	}
}
