package config

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log/slog"
	"path/filepath"
	"strings"
	"testing"
)

// A real key is 32 bytes. These are the same bytes in the two spellings the
// server accepts.
var (
	mfaKeyBytes  = []byte("0123456789abcdef0123456789ABCDEF")
	mfaKeyHex    = hex.EncodeToString(mfaKeyBytes)
	mfaKeyBase64 = base64.StdEncoding.EncodeToString(mfaKeyBytes)
)

// Two-step verification is optional per user, and so is its key: with nothing set
// the server starts as it always did, and (see package mfa) makes its own key
// file only when someone enrols.
func TestMFAKeyIsUnsetByDefault(t *testing.T) {
	cfg, err := Load(assistantEnv(t, nil))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MFAKey.IsSet() {
		t.Errorf("MFAKey is set with nothing in the environment")
	}
}

func TestMFAKeyIsReadFromTheEnvironmentInHexOrBase64(t *testing.T) {
	for name, value := range map[string]string{"hex": mfaKeyHex, "base64": mfaKeyBase64, "padded with spaces": "  " + mfaKeyHex + " "} {
		cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_KEY": value}))
		if err != nil || cfg.MFAKey.Reveal() != strings.TrimSpace(value) {
			t.Errorf("%s: key %q, err %v", name, cfg.MFAKey.Reveal(), err)
		}
	}
}

func TestMFAKeyIsReadFromAFile(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_KEY_FILE": writeSecretFile(t, mfaKeyBase64+"\n")}))
	if err != nil || cfg.MFAKey.Reveal() != mfaKeyBase64 {
		t.Fatalf("key %q, err %v", cfg.MFAKey.Reveal(), err)
	}
}

func TestMFAKeyGivenTwiceIsRefused(t *testing.T) {
	_, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_KEY": mfaKeyHex, "TEMPO_MFA_KEY_FILE": writeSecretFile(t, mfaKeyHex)}))
	mustContain(t, err, "TEMPO_MFA_KEY", "TEMPO_MFA_KEY_FILE", "not both")
	if strings.Contains(err.Error(), mfaKeyHex) {
		t.Errorf("error %q reveals the key", err)
	}
}

func TestABlankMFAKeyVariableCountsAsUnset(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_KEY": "  ", "TEMPO_MFA_KEY_FILE": ""}))
	if err != nil || cfg.MFAKey.IsSet() {
		t.Errorf("key set %v, err %v", cfg.MFAKey.IsSet(), err)
	}
}

// An invalid key stops the server at startup, with a message that names the
// setting and says what a key is, and never repeats the value.
func TestAnInvalidMFAKeyIsRefusedWithoutEchoingIt(t *testing.T) {
	dir := t.TempDir()
	short := "SHORT-but-secret-looking-0123456789"
	cases := []struct {
		name string
		env  map[string]string
		want []string
	}{
		{"not a key", map[string]string{"TEMPO_MFA_KEY": short}, []string{"TEMPO_MFA_KEY", "32 random bytes", "openssl rand"}},
		{"16 bytes in hex", map[string]string{"TEMPO_MFA_KEY": hex.EncodeToString(mfaKeyBytes[:16])}, []string{"TEMPO_MFA_KEY", "32"}},
		{"all zeros", map[string]string{"TEMPO_MFA_KEY": strings.Repeat("0", 64)}, []string{"TEMPO_MFA_KEY", "zeros"}},
		{"words", map[string]string{"TEMPO_MFA_KEY": mfaKeyHex + " " + mfaKeyHex}, []string{"TEMPO_MFA_KEY", "space"}},
		{"file with a short key", map[string]string{"TEMPO_MFA_KEY_FILE": writeSecretFile(t, short)}, []string{"TEMPO_MFA_KEY_FILE", "32 random bytes"}},
		{"missing file", map[string]string{"TEMPO_MFA_KEY_FILE": filepath.Join(dir, "no-such-file")}, []string{"TEMPO_MFA_KEY_FILE", "no-such-file"}},
		{"empty file", map[string]string{"TEMPO_MFA_KEY_FILE": writeSecretFile(t, "\n")}, []string{"TEMPO_MFA_KEY_FILE", "empty"}},
		{"two lines in the file", map[string]string{"TEMPO_MFA_KEY_FILE": writeSecretFile(t, mfaKeyHex+"\n"+mfaKeyHex+"\n")}, []string{"TEMPO_MFA_KEY_FILE", "space"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := Load(assistantEnv(t, c.env))
			mustContain(t, err, c.want...)
			for _, leak := range []string{short, mfaKeyHex, mfaKeyBase64, hex.EncodeToString(mfaKeyBytes[:16])} {
				if strings.Contains(err.Error(), leak) {
					t.Errorf("error %q reveals the key", err)
				}
			}
		})
	}
}

// The check runs whatever else is wrong, so one start shows every problem.
func TestMFAKeyErrorsAreReportedWithTheOtherProblems(t *testing.T) {
	_, err := Load(env(map[string]string{"TEMPO_MFA_KEY": "nope", "TEMPO_PORT": "http"}))
	mustContain(t, err, "MUSIC_DIR", "TEMPO_PORT", "TEMPO_MFA_KEY")
}

// Like every secret, the key never prints: not with fmt, not through slog, not as JSON.
func TestTheMFAKeyNeverPrints(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_KEY": mfaKeyHex}))
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, v := range []any{cfg.MFAKey, &cfg.MFAKey, cfg, &cfg} {
		for _, verb := range []string{"%v", "%+v", "%#v", "%s", "%q", "%x"} {
			out = append(out, fmt.Sprintf(verb, v))
		}
	}
	for _, mk := range []func(*bytes.Buffer) *slog.Logger{
		func(b *bytes.Buffer) *slog.Logger { return slog.New(slog.NewTextHandler(b, nil)) },
		func(b *bytes.Buffer) *slog.Logger { return slog.New(slog.NewJSONHandler(b, nil)) },
	} {
		var b bytes.Buffer
		mk(&b).Info("settings", "key", cfg.MFAKey, "config", cfg)
		out = append(out, b.String())
	}
	j, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	out = append(out, string(j))
	for i, s := range out {
		for _, leak := range []string{mfaKeyHex, string(mfaKeyBytes), fmt.Sprintf("%x", mfaKeyHex), mfaKeyBase64} {
			if strings.Contains(s, leak) {
				t.Errorf("output %d reveals the key: %s", i, s)
			}
		}
	}
}
