package auth

import (
	"strings"
	"testing"
)

func TestValidateUsername(t *testing.T) {
	for _, ok := range []string{"al", "alice", "Alice", "a.b-c_d", "user123", strings.Repeat("a", 32)} {
		if err := ValidateUsername(ok); err != nil {
			t.Errorf("ValidateUsername(%q) = %v, want nil", ok, err)
		}
	}
	for _, bad := range []string{
		"", "a", strings.Repeat("a", 33), " alice", "alice ", "al ice", "alice!", "ali/ce",
		"émile", "名前", "a\x00b", "alice\n",
	} {
		err := ValidateUsername(bad)
		if err == nil {
			t.Errorf("ValidateUsername(%q) = nil, want an error", bad)
		} else if len(err.Error()) < 10 {
			t.Errorf("ValidateUsername(%q) error %q is not a readable sentence", bad, err)
		}
	}
}

func TestValidatePassword(t *testing.T) {
	for _, ok := range []string{"12345678", "correct horse battery staple", "pässwörd-ünïcode", strings.Repeat("x", 256)} {
		if err := ValidatePassword(ok); err != nil {
			t.Errorf("ValidatePassword(%q) = %v, want nil", ok, err)
		}
	}
	for _, bad := range []string{"", "p4ss!", "1234567", strings.Repeat("x", 257)} {
		err := ValidatePassword(bad)
		if err == nil {
			t.Errorf("ValidatePassword(%q) = nil, want an error", bad)
		} else if strings.Contains(err.Error(), bad) && bad != "" {
			t.Errorf("error %q repeats the password", err)
		}
	}
}
