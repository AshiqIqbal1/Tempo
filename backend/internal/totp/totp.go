// Package totp implements time-based one-time passwords as RFC 6238 defines
// them, with HMAC-SHA1, six digits and a 30 second step. Those are the values
// every authenticator app supports (Google Authenticator ignores the others),
// and the standard library is all it takes.
//
// The package does no storage. A caller keeps the last step it accepted for
// each secret and passes it back to Match, which is how a code is refused the
// second time (RFC 6238 section 5.2).
package totp

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"errors"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	// Digits is the length of a code.
	Digits = 6
	// Period is the length of a step in seconds.
	Period = 30
	// SecretBytes is the size of a new secret: 160 bits, the length RFC 4226
	// recommends and the size of the SHA-1 block the key feeds.
	SecretBytes = 20
	// Skew is how many steps either side of the current one a code may come
	// from: about 30 seconds of clock difference between the phone and the
	// server. Each extra step would raise a blind guess's odds by 3 in a million.
	Skew = 1
)

// NewSecret returns a new random secret.
func NewSecret() ([]byte, error) {
	b := make([]byte, SecretBytes)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return b, nil
}

// base32 without padding is what authenticator apps display and accept.
var b32 = base32.StdEncoding.WithPadding(base32.NoPadding)

// EncodeSecret writes a secret the way an authenticator app shows it: upper
// case base32 without padding.
func EncodeSecret(secret []byte) string { return b32.EncodeToString(secret) }

// DecodeSecret reads a secret as a person might have typed or pasted it:
// either case, with spaces, hyphens or "=" padding allowed.
func DecodeSecret(s string) ([]byte, error) {
	s = strings.Map(func(r rune) rune {
		switch r {
		case ' ', '-', '=', '\t', '\r', '\n':
			return -1
		}
		return r
	}, strings.ToUpper(s))
	if s == "" {
		return nil, errors.New("totp: the secret is empty")
	}
	b, err := b32.DecodeString(s)
	if err != nil {
		return nil, errors.New("totp: the secret is not base32")
	}
	return b, nil
}

// Step returns the number of the 30 second step that contains t. A time before
// 1970 is a broken clock, not a real step, and counts as step 0.
func Step(t time.Time) int64 {
	if u := t.Unix(); u > 0 {
		return u / Period
	}
	return 0
}

// Code returns the code of a step: six digits, leading zeros kept.
func Code(secret []byte, step int64) string {
	if step < 0 {
		step = 0
	}
	return hotp(secret, uint64(step), Digits)
}

// CodeAt returns the code for the step that contains t.
func CodeAt(secret []byte, t time.Time) string { return Code(secret, Step(t)) }

// hotp is RFC 4226 section 5 with SHA-1: HMAC the big-endian counter, take
// four bytes at an offset the last nibble chooses (dynamic truncation), clear
// the top bit and keep the last digits decimal digits. The digit count is a
// parameter so that the tests can check the eight-digit vectors of RFC 6238.
func hotp(secret []byte, counter uint64, digits int) string {
	var msg [8]byte
	binary.BigEndian.PutUint64(msg[:], counter)
	mac := hmac.New(sha1.New, secret)
	mac.Write(msg[:])
	sum := mac.Sum(nil)
	off := sum[len(sum)-1] & 0x0f
	bin := binary.BigEndian.Uint32(sum[off:off+4]) & 0x7fffffff
	mod := uint32(1)
	for i := 0; i < digits; i++ {
		mod *= 10
	}
	out := strconv.FormatUint(uint64(bin%mod), 10)
	return strings.Repeat("0", digits-len(out)) + out
}

// Match checks a code against the steps around now and returns the step it
// belongs to. Only a step newer than lastStep matches, so a code already
// accepted (and every older one) is refused, and a clock that jumps backwards
// cannot reopen codes that were used. A backwards jump may refuse a valid code
// until the clock catches up, which fails safe.
//
// code must be exactly six ASCII digits; anything else, including digits of
// other scripts, never matches. The comparison does not stop at the first
// match or mismatch, so how long it takes does not tell an attacker which
// digit was wrong.
func Match(secret []byte, code string, now time.Time, lastStep int64) (step int64, ok bool) {
	if len(secret) == 0 || !sixDigits(code) {
		return 0, false
	}
	cur := Step(now)
	var steps [2*Skew + 1]int64
	var matched [2*Skew + 1]bool
	for i := range steps {
		steps[i] = cur + int64(i) - Skew
		if steps[i] < 0 {
			continue
		}
		want := Code(secret, steps[i])
		matched[i] = subtle.ConstantTimeCompare([]byte(want), []byte(code)) == 1
	}
	return newestUnused(steps, matched, lastStep)
}

// newestUnused picks, among the steps whose code matched, the newest one that
// is newer than lastStep. Two neighbouring steps share a code about once in a
// million secrets; taking the newest then burns both for replay purposes.
func newestUnused(steps [2*Skew + 1]int64, matched [2*Skew + 1]bool, lastStep int64) (int64, bool) {
	var best int64
	found := false
	for i, m := range matched {
		if m && steps[i] > lastStep && (!found || steps[i] > best) {
			best, found = steps[i], true
		}
	}
	return best, found
}

func sixDigits(s string) bool {
	if len(s) != Digits {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// URI is the otpauth:// link that an authenticator app takes to add the
// account (the Key URI Format). The label is "issuer:account" with both parts
// percent-encoded, so no name can break the link.
func URI(issuer, account string, secret []byte) string {
	label := escapeLabel(issuer) + ":" + escapeLabel(account)
	q := "secret=" + EncodeSecret(secret) +
		"&issuer=" + url.QueryEscape(issuer) +
		"&algorithm=SHA1&digits=" + strconv.Itoa(Digits) +
		"&period=" + strconv.Itoa(Period)
	return "otpauth://totp/" + label + "?" + q
}

// escapeLabel encodes one part of the label. url.PathEscape leaves ":" alone,
// but a ":" inside a part would be read as the separator.
func escapeLabel(s string) string {
	return strings.ReplaceAll(url.PathEscape(s), ":", "%3A")
}
