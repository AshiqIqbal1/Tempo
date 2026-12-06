package auth

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"regexp"
	"testing"
)

func TestNewTokenIs256BitsAndOnlyItsSHA256IsReturnedForStorage(t *testing.T) {
	token, hash, err := NewToken()
	if err != nil {
		t.Fatal(err)
	}
	raw, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil || len(raw) != 32 {
		t.Fatalf("token %q decodes to %d bytes (err %v), want 32 random bytes", token, len(raw), err)
	}
	want := sha256.Sum256([]byte(token))
	if !bytes.Equal(hash, want[:]) {
		t.Errorf("returned hash is not the SHA-256 of the token")
	}
	if !bytes.Equal(HashToken(token), want[:]) {
		t.Errorf("HashToken does not return the SHA-256 of the token")
	}
	other, _, err := NewToken()
	if err != nil || other == token {
		t.Errorf("two tokens are equal (err %v)", err)
	}
}

var codePattern = regexp.MustCompile(`^[0-9A-HJKMNP-TV-Z]{5}(-[0-9A-HJKMNP-TV-Z]{5}){3}$`)

func TestNewCodeFormat(t *testing.T) {
	seen := map[string]bool{}
	for range 50 {
		code, err := NewCode()
		if err != nil {
			t.Fatal(err)
		}
		if !codePattern.MatchString(code) {
			t.Fatalf("code %q does not match 4 groups of 5 Crockford base32 characters", code)
		}
		if seen[code] {
			t.Fatalf("code %q was generated twice", code)
		}
		seen[code] = true
	}
}

func TestCodesCompareIgnoringFormatting(t *testing.T) {
	const code = "ABCDE-FGHJK-MNPQR-STVWX"
	for _, typed := range []string{
		"ABCDE-FGHJK-MNPQR-STVWX",
		"abcde-fghjk-mnpqr-stvwx",
		"ABCDEFGHJKMNPQRSTVWX",
		" abcde fghjk mnpqr stvwx ",
	} {
		if !CodesEqual(code, typed) {
			t.Errorf("CodesEqual(%q, %q) = false, want true", code, typed)
		}
		if !bytes.Equal(HashCode(code), HashCode(typed)) {
			t.Errorf("HashCode differs for %q", typed)
		}
	}
	// Crockford maps look-alike characters: O to 0, I and L to 1.
	if !CodesEqual("0113-4567", "O1l3-4567") {
		t.Errorf("look-alike characters are not mapped")
	}
	for _, typed := range []string{"", "ABCDE-FGHJK-MNPQR-STVWY", "ABCDE-FGHJK-MNPQR", "ABCDE-FGHJK-MNPQR-STVWXX"} {
		if CodesEqual(code, typed) {
			t.Errorf("CodesEqual(%q, %q) = true, want false", code, typed)
		}
	}
	if CodesEqual("", "") {
		t.Errorf("two empty codes must not match: an unset setup code would accept an empty guess")
	}
}

// IsCode is how a caller tells a typed code that could be one of ours (20
// Crockford characters, however it was written) from anything else, before it
// is hashed.
func TestIsCodeRecognisesTheShapeOfACode(t *testing.T) {
	for _, ok := range []string{
		"ABCDE-FGHJK-MNPQR-STVWX",
		"abcde-fghjk-mnpqr-stvwx",
		"ABCDEFGHJKMNPQRSTVWX",
		" abcde fghjk mnpqr stvwx\n",
		"0123456789-ABCDEFGHJK",   // digits and letters, any grouping
		"OIL01-OIL01-OIL01-OIL01", // look-alikes are mapped, so they are valid
	} {
		if !IsCode(ok) {
			t.Errorf("IsCode(%q) = false, want true", ok)
		}
	}
	for _, bad := range []string{
		"", "ABCDE-FGHJK-MNPQR", "ABCDE-FGHJK-MNPQR-STVWXY", // too short, too long
		"ABCDE-FGHJK-MNPQR-STVWU", // U is not in the alphabet
		"ABCDE-FGHJK-MNPQR-STVW!", // punctuation
		"ABCDE-FGHJK-MNPQR-STVWé", // a letter outside ASCII
		"１２３４５-FGHJK-MNPQR-STVWX", // full-width digits
		"ABCDE-FGHJK-MNPQR-STV\x00X",
	} {
		if IsCode(bad) {
			t.Errorf("IsCode(%q) = true, want false", bad)
		}
	}
	code, _ := NewCode()
	if !IsCode(code) {
		t.Errorf("IsCode rejects a code NewCode made: %q", code)
	}
}

// N1: upper-casing folds a few letters outside ASCII into the alphabet (the
// dotless i becomes I, which Crockford reads as 1; the long s becomes S). A
// typed code is ASCII, so anything else must never match, whatever it folds to.
func TestNonASCIILettersAreNeverFoldedIntoACode(t *testing.T) {
	for name, typed := range map[string]string{
		"dotless i, grouped":    "ıııı-ıııı-ıııı-ıııı-ıııı",
		"dotless i, ungrouped":  "ıııııııııııııııııııı",
		"long s":                "ſſſſſſſſſſſſſſſſſſſſ",
		"long s, grouped":       "ſſſſſ-ſſſſſ-ſſſſſ-ſſſſſ",
		"one long s among many": "ABCDE-FGHJK-MNPQR-STVWſ",
		"one dotless i":         "ABCDE-FGHJK-MNPQR-STVWı",
		"kelvin sign":           "ABCDE-FGHJK-MNPQR-STVW\u212a",
		"full-width letters":    "ＡＢＣＤＥ-FGHJK-MNPQR-STVWX",
		"a nul byte":            "ABCDE-FGHJK-MNPQR-STV\x00X",
	} {
		if IsCode(typed) {
			t.Errorf("%s: IsCode(%q) = true, want false", name, typed)
		}
	}
	// What they would fold to must not be what they hash or compare as.
	for typed, folded := range map[string]string{
		"ıııı-ıııı-ıııı-ıııı-ıııı": "1111-1111-1111-1111-1111",
		"ſſſſſſſſſſſſſſſſſſſſ":     "SSSS-SSSS-SSSS-SSSS-SSSS",
	} {
		if bytes.Equal(HashCode(typed), HashCode(folded)) {
			t.Errorf("HashCode(%q) equals HashCode(%q): a non-ASCII letter was folded into the code", typed, folded)
		}
		if CodesEqual(folded, typed) {
			t.Errorf("CodesEqual(%q, %q) = true: a non-ASCII letter was folded into the code", folded, typed)
		}
		if !IsCode(folded) {
			t.Errorf("IsCode(%q) = false, the plain ASCII form must still be a code", folded)
		}
	}
	// ASCII in any case, with dashes, spaces and the look-alikes, still works.
	for _, typed := range []string{"abcde-fghjk-mnpqr-stvwx", "ABCDEFGHJKMNPQRSTVWX", "oil01-oil01 OIL01\tOIL01"} {
		if !IsCode(typed) {
			t.Errorf("IsCode(%q) = false, want true", typed)
		}
	}
}
