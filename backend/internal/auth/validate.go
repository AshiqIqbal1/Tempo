package auth

import "unicode/utf8"

// InputError is a validation message written for the person who typed the
// bad value, shown to them as it is.
type InputError string

func (e InputError) Error() string { return string(e) }

const errBadUsername = InputError("The username must be 2 to 32 characters long and use only letters, digits, dots, dashes and underscores.")

// ValidateUsername checks a new username. Usernames are ASCII so that
// comparing them without regard to case is exact and no two accounts can look
// alike. The error is an InputError.
func ValidateUsername(s string) error {
	if len(s) < 2 || len(s) > 32 {
		return errBadUsername
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !('a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9' || c == '.' || c == '_' || c == '-') {
			return errBadUsername
		}
	}
	return nil
}

// ValidatePassword checks a new password. The error is an InputError and never
// repeats the password.
func ValidatePassword(s string) error {
	switch {
	case utf8.RuneCountInString(s) < 8:
		return InputError("The password must be at least 8 characters long.")
	case len(s) > 256:
		return InputError("The password must be at most 256 bytes long.")
	}
	return nil
}
