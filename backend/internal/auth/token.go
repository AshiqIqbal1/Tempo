package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"strings"
)

// NewToken returns a new session token (256 random bits, base64url) and the
// SHA-256 of it. Only the hash is stored; the token goes to the client once.
func NewToken() (token string, hash []byte, err error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", nil, err
	}
	token = base64.RawURLEncoding.EncodeToString(b)
	return token, HashToken(token), nil
}

// HashToken returns the SHA-256 of a token. A token is 256 random bits, so a
// fast unsalted hash is enough: there is nothing to guess, and the lookup by
// hash cannot be turned into a way to recover a token.
func HashToken(token string) []byte {
	h := sha256.Sum256([]byte(token))
	return h[:]
}

// codeAlphabet is Crockford base32: no I, L, O or U, so a code read from a
// log or a message is hard to mistype.
const codeAlphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// NewCode returns a one-time code of 100 random bits, written as four groups
// of five characters, for the setup code and for invites.
func NewCode() (string, error) {
	b := make([]byte, 20)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	var sb strings.Builder
	for i, c := range b {
		if i > 0 && i%5 == 0 {
			sb.WriteByte('-')
		}
		sb.WriteByte(codeAlphabet[c&31]) // 32 symbols, so every value is equally likely
	}
	return sb.String(), nil
}

// normalizeCode makes what a person typed comparable: upper case, without
// separators, with Crockford's look-alike characters mapped (O to 0, I and L to 1).
//
// A code is ASCII. Anything with a byte outside ASCII normalizes to the empty
// string, which is no code, instead of being upper-cased first: that would fold
// a few letters into the alphabet (the dotless i becomes I and then 1, the long
// s becomes S), and a code typed with them would match one it does not spell.
func normalizeCode(s string) string {
	for i := 0; i < len(s); i++ {
		if s[i] >= 0x80 {
			return ""
		}
	}
	var sb strings.Builder
	for _, r := range strings.ToUpper(s) {
		switch r {
		case '-', ' ', '\t', '\r', '\n':
		case 'O':
			sb.WriteByte('0')
		case 'I', 'L':
			sb.WriteByte('1')
		default:
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

// codeLength is the number of symbols in a code, without its dashes.
const codeLength = 20

// IsCode reports whether s, however it was typed (any case, with or without
// dashes and spaces, with look-alike characters), has the shape of a code that
// NewCode makes: 20 symbols of the Crockford alphabet. It says nothing about
// whether the code is a real one.
func IsCode(s string) bool {
	n := normalizeCode(s)
	if len(n) != codeLength {
		return false
	}
	for i := 0; i < len(n); i++ {
		if strings.IndexByte(codeAlphabet, n[i]) < 0 {
			return false
		}
	}
	return true
}

// CodesEqual compares two codes in constant time, ignoring case and
// separators. An empty code never matches, so an unset code cannot be
// opened with an empty guess.
func CodesEqual(a, b string) bool {
	na, nb := normalizeCode(a), normalizeCode(b)
	if na == "" || nb == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(na), []byte(nb)) == 1
}

// HashCode returns the SHA-256 of a code as typed or printed, so that an
// invite is stored as a hash and found again by the code a person enters.
func HashCode(code string) []byte {
	h := sha256.Sum256([]byte(normalizeCode(code)))
	return h[:]
}
