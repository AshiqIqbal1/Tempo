package mfa

import (
	"errors"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// BackupCodeCount is how many backup codes an enrolment (or a regeneration) makes.
const BackupCodeCount = 10

// NewBackupCodes makes a set of backup codes. codes are what the person is
// shown, once; hashes are what is stored (db.ConfirmMFAEnrollment,
// db.RegenerateMFABackupCodes). Each code is 100 random bits (auth.NewCode), so
// a fast hash is enough, as for invites, and a typed code finds its hash again
// whatever case or dashes it was typed with.
func NewBackupCodes() (codes []string, hashes [][]byte, err error) {
	seen := map[string]bool{}
	for len(codes) < BackupCodeCount {
		c, err := auth.NewCode()
		if err != nil {
			return nil, nil, err
		}
		if seen[c] { // 2^-100 per pair, but the table has a unique index
			continue
		}
		seen[c] = true
		codes = append(codes, c)
		hashes = append(hashes, auth.HashCode(c))
	}
	return codes, hashes, nil
}

// MaxCodeBytes is the longest submission ParseCode looks at. The request body
// is capped at 1 MiB elsewhere; this stops a code field from being hashed or
// counted at that size.
const MaxCodeBytes = 64

var (
	// ErrCodeEmpty means there was nothing to check: the field was empty or only
	// separators. The API answers it with a 400, before any counter moves.
	ErrCodeEmpty = errors.New("enter a code")
	// ErrCodeTooLong means the submission is longer than any code can be. Same 400.
	ErrCodeTooLong = errors.New("that is too long to be a code")
)

// ParseCode turns what a person typed or pasted into a candidate for the
// verifier (db.VerifyMFA and friends). Spaces, tabs, line breaks and hyphens
// are ignored, so "123 456" and "123-456" are 123456. Then:
//
//   - exactly six ASCII digits is a TOTP code, with its leading zeros;
//   - twenty Crockford symbols (see auth.IsCode) is a backup code, found by
//     the hash of its normalised form (lower case, no dashes, O for 0, I or L
//     for 1 all work);
//   - anything else, including digits of other scripts, zero-width characters
//     and combining marks, is not an error: it becomes the empty candidate,
//     which matches nothing, so it is counted as a wrong code and answered like
//     one, with no hint of what was wrong with it.
//
// Only an empty or over-long submission is an error, because those are refused
// before anything is counted.
func ParseCode(s string) (db.MFACode, error) {
	if len(s) > MaxCodeBytes {
		return db.MFACode{}, ErrCodeTooLong
	}
	stripped := strings.Map(func(r rune) rune {
		switch r {
		case ' ', '\t', '\r', '\n', '-':
			return -1
		}
		return r
	}, s)
	if stripped == "" {
		return db.MFACode{}, ErrCodeEmpty
	}
	if len(stripped) == 6 && allASCIIDigits(stripped) {
		return db.MFACode{TOTP: stripped}, nil
	}
	if auth.IsCode(stripped) {
		return db.MFACode{BackupHash: auth.HashCode(stripped)}, nil
	}
	return db.MFACode{}, nil
}

func allASCIIDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
