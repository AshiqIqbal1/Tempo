package mfa

import (
	"bytes"
	"errors"
	"regexp"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
)

func TestBackupCodesAreTenDistinctCodesStoredOnlyAsHashes(t *testing.T) {
	codes, hashes, err := NewBackupCodes()
	if err != nil {
		t.Fatal(err)
	}
	if BackupCodeCount != 10 || len(codes) != 10 || len(hashes) != 10 {
		t.Fatalf("%d codes, %d hashes, want 10 of each", len(codes), len(hashes))
	}
	shape := regexp.MustCompile(`^[0-9A-HJKMNP-TV-Z]{5}(-[0-9A-HJKMNP-TV-Z]{5}){3}$`)
	seen := map[string]bool{}
	for i, c := range codes {
		if !shape.MatchString(c) {
			t.Errorf("code %q is not four groups of five Crockford characters", c)
		}
		if seen[c] {
			t.Errorf("code %q appears twice", c)
		}
		seen[c] = true
		if len(hashes[i]) != 32 || !bytes.Equal(hashes[i], auth.HashCode(c)) {
			t.Errorf("hash %d is not auth.HashCode of its code", i)
		}
		if bytes.Contains(hashes[i], []byte(strings.ReplaceAll(c, "-", ""))) {
			t.Errorf("hash %d contains its code", i)
		}
	}
	more, _, _ := NewBackupCodes()
	for _, c := range more {
		if seen[c] {
			t.Errorf("a second set repeated the code %q", c)
		}
	}
}

// AC-B3 / edge case: a backup code typed in lower case, without dashes, with O
// for 0 or I or L for 1 is the same code.
func TestATypedBackupCodeFindsItsHash(t *testing.T) {
	codes, hashes, _ := NewBackupCodes()
	code := codes[0]
	for name, typed := range map[string]string{
		"as shown":        code,
		"lower case":      strings.ToLower(code),
		"no dashes":       strings.ReplaceAll(code, "-", ""),
		"spaces":          strings.ReplaceAll(code, "-", " "),
		"padded":          "  " + code + "\n",
		"O for 0, I/L 1":  strings.NewReplacer("0", "O", "1", "l").Replace(code),
		"lower no dashes": strings.ToLower(strings.ReplaceAll(code, "-", "")),
	} {
		got, err := ParseCode(typed)
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		if got.TOTP != "" || !bytes.Equal(got.BackupHash, hashes[0]) {
			t.Errorf("%s: parsed as %+v, want the backup hash of %s", name, got, code)
		}
	}
}

func TestParseCodeAcceptsASixDigitCodeWithSpacesOrHyphens(t *testing.T) {
	for _, in := range []string{"081804", "081 804", "081-804", " 081804 ", "0 8 1 8 0 4", "081804\n", "08-18-04", "\t081804"} {
		got, err := ParseCode(in)
		if err != nil || got.TOTP != "081804" || got.BackupHash != nil {
			t.Errorf("ParseCode(%q) = %+v, %v, want TOTP 081804", in, got, err)
		}
	}
}

// Edge cases: anything that is not a code still parses, to a candidate that
// matches nothing, so the caller counts it as a wrong code and answers like one.
func TestParseCodeTurnsEverythingElseIntoACandidateThatMatchesNothing(t *testing.T) {
	for name, in := range map[string]string{
		"five digits":                            "12345",
		"seven digits":                           "1234567",
		"six letters":                            "abcdef",
		"digit and letter":                       "12345a",
		"full-width digits":                      "１２３４５６",
		"arabic-indic digits":                    "١٢٣٤٥٦",
		"zero-width space":                       "123\u200b456",
		"zero-width joiner":                      "123\u200d456",
		"combining mark":                         "12345" + "6́",
		"unicode hyphen":                         "123‐456",
		"non-breaking space":                     "123 456",
		"punctuation":                            "123.456",
		"a backup-looking one that is too short": "ABCDE-FGHJK-MNPQR",
		"a backup-looking one that is too long":  "ABCDE-FGHJK-MNPQR-STVWX-Y",
		"a backup code with a U":                 "ABCDE-FGHJK-MNPQR-STVWU",
		"a backup code with a unicode letter":    "ABCDE-FGHJK-MNPQR-STVWé",
		"dotless i folds to I and then 1":        "ıııı-ıııı-ıııı-ıııı-ıııı",
		"long s folds to S":                      "ſſſſſſſſſſſſſſſſſſſſ",
		"a long s in a real-looking code":        "ABCDE-FGHJK-MNPQR-STVWſ",
		"the Kelvin sign":                        "\u212aaaaaaaaaaaaaaaaaaa",
		"nul bytes":                              "12\x0034\x0056",
		"sql":                                    "' OR 1=1 --",
	} {
		got, err := ParseCode(in)
		if err != nil {
			t.Errorf("%s: err = %v, want a candidate that counts as a failure", name, err)
			continue
		}
		if got.TOTP != "" || got.BackupHash != nil {
			t.Errorf("%s (%q): parsed as %+v, want the empty candidate", name, in, got)
		}
	}
}

// Edge cases: empty input and over-long input are refused before anything is
// hashed or counted (the API answers them with a 400).
func TestParseCodeRefusesEmptyAndOverLongInputBeforeDoingAnything(t *testing.T) {
	for _, in := range []string{"", "   ", " - - ", "\n"} {
		if _, err := ParseCode(in); !errors.Is(err, ErrCodeEmpty) {
			t.Errorf("ParseCode(%q) = %v, want ErrCodeEmpty", in, err)
		}
	}
	if MaxCodeBytes != 64 {
		t.Fatalf("MaxCodeBytes = %d, want 64", MaxCodeBytes)
	}
	ok := strings.Repeat(" ", MaxCodeBytes-6) + "081804"
	if got, err := ParseCode(ok); err != nil || got.TOTP != "081804" {
		t.Errorf("a code padded to exactly %d bytes: %+v, %v", MaxCodeBytes, got, err)
	}
	over := strings.Repeat(" ", MaxCodeBytes-5) + "081804"
	if _, err := ParseCode(over); !errors.Is(err, ErrCodeTooLong) {
		t.Errorf("65 bytes: %v, want ErrCodeTooLong", err)
	}
	if _, err := ParseCode(strings.Repeat("9", 5<<20)); !errors.Is(err, ErrCodeTooLong) {
		t.Errorf("5 MiB: %v, want ErrCodeTooLong", err)
	}
	// Multi-byte characters count in bytes, so a short-looking string can be too long.
	if _, err := ParseCode(strings.Repeat("é", 33)); !errors.Is(err, ErrCodeTooLong) {
		t.Errorf("66 bytes of é: %v, want ErrCodeTooLong", err)
	}
}
