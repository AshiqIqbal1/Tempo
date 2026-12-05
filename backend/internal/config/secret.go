package config

import (
	"bytes"
	"fmt"
	"io"
	"log/slog"
	"os"
	"strconv"
	"strings"
	"unicode"
)

// Secret is a value that must never be printed, such as an API key. Printing
// it with fmt, logging it with slog or encoding it as JSON all give
// "[redacted]" (or nothing when it is unset). The only way to get the value is
// Reveal, so a leak needs a deliberate call that shows up in review.
type Secret string

const redacted = "[redacted]"

// String is "[redacted]" for a secret that is set and empty for one that is not.
func (s Secret) String() string {
	if s == "" {
		return ""
	}
	return redacted
}

// GoString keeps %#v from printing the value.
func (s Secret) GoString() string { return strconv.Quote(s.String()) }

// LogValue keeps slog from printing the value.
func (s Secret) LogValue() slog.Value { return slog.StringValue(s.String()) }

// MarshalText keeps encoding/json and other encoders from writing the value.
func (s Secret) MarshalText() ([]byte, error) { return []byte(s.String()), nil }

// Reveal returns the value. Use it only to hand the secret to the service it
// belongs to, never to a log line or an error message.
func (s Secret) Reveal() string { return string(s) }

// IsSet reports whether there is a value.
func (s Secret) IsSet() bool { return s != "" }

// maxSecretFileSize is the most a secret file may hold. A real key is a few
// dozen bytes; the cap stops a wrong path from reading a large file into memory.
const maxSecretFileSize = 4096

// readSecret returns the secret called name. It is the value of the variable
// name, or the contents of the file that the variable name_FILE points to, the
// same pattern as TEMPO_ADMIN_PASSWORD_FILE. It returns an empty Secret when
// neither is set, and an error when both are, so there is never a question of
// which one wins.
//
// The value is a single token: whitespace around it (the line break a secret
// file usually ends with) is removed, and whitespace or a control character
// inside it is an error. Errors name the variable and the file, and never
// contain the value.
func readSecret(getenv func(string) string, name string) (Secret, error) {
	fileVar := name + "_FILE"
	value := strings.TrimSpace(getenv(name))
	path := strings.TrimSpace(getenv(fileVar))

	switch {
	case value != "" && path != "":
		return "", fmt.Errorf("%s and %s are both set: set one of them, not both", name, fileVar)
	case value != "":
		if err := checkToken(value); err != nil {
			return "", fmt.Errorf("%s %w", name, err)
		}
		return Secret(value), nil
	case path == "":
		return "", nil
	}

	f, err := os.Open(path)
	if err != nil {
		return "", fmt.Errorf("%s: %w", fileVar, err)
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, maxSecretFileSize+1))
	if err != nil {
		return "", fmt.Errorf("%s: %w", fileVar, err)
	}
	if len(b) > maxSecretFileSize {
		return "", fmt.Errorf("%s %q is larger than %d bytes, so it is not a key file: check the path", fileVar, path, maxSecretFileSize)
	}
	b = bytes.TrimSpace(b)
	if len(b) == 0 {
		return "", fmt.Errorf("%s %q is empty", fileVar, path)
	}
	if err := checkToken(string(b)); err != nil {
		return "", fmt.Errorf("%s %q %w", fileVar, path, err)
	}
	return Secret(b), nil
}

// checkToken accepts a value with no whitespace and no control characters. Its
// error never contains the value.
func checkToken(v string) error {
	for _, r := range v {
		switch {
		case unicode.IsSpace(r):
			return fmt.Errorf("is not valid: it holds a space or a line break, but a key is a single token (a second line in the file is the usual cause)")
		case unicode.IsControl(r):
			return fmt.Errorf("is not valid: it holds a control character")
		}
	}
	return nil
}
