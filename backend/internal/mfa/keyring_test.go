package mfa

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"strings"
	"testing"
)

func randomKey(t *testing.T) []byte {
	t.Helper()
	k := make([]byte, 32)
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	return k
}

func ring(t *testing.T, active []byte, retired ...[]byte) *Keyring {
	t.Helper()
	k, err := NewKeyring(active, retired...)
	if err != nil {
		t.Fatal(err)
	}
	return k
}

var testSecret = []byte("12345678901234567890")

// ---- reading a key ----

func TestParseKeyAcceptsHexAndBase64ForThirtyTwoBytes(t *testing.T) {
	key := randomKey(t)
	for name, in := range map[string]string{
		"hex":                hex.EncodeToString(key),
		"hex upper case":     strings.ToUpper(hex.EncodeToString(key)),
		"base64":             base64.StdEncoding.EncodeToString(key),
		"base64 no padding":  base64.RawStdEncoding.EncodeToString(key),
		"base64url":          base64.URLEncoding.EncodeToString(key),
		"base64url no pad":   base64.RawURLEncoding.EncodeToString(key),
		"surrounding spaces": "  " + hex.EncodeToString(key) + "\n",
	} {
		got, err := ParseKey(in)
		if err != nil || !bytes.Equal(got, key) {
			t.Errorf("%s: ParseKey = %x, %v", name, got, err)
		}
	}
}

func TestParseKeyRefusesAnythingElseWithoutEchoingIt(t *testing.T) {
	short := randomKey(t)[:16]
	long := append(randomKey(t), 1)
	for name, in := range map[string]string{
		"empty":               "",
		"16 bytes hex":        hex.EncodeToString(short),
		"16 bytes base64":     base64.StdEncoding.EncodeToString(short),
		"33 bytes base64":     base64.StdEncoding.EncodeToString(long),
		"not encoded":         "SECRETSECRETSECRET-not-a-key-at-all",
		"a passphrase":        "correct horse battery staple correct horse",
		"hex with a typo":     strings.Repeat("0", 63) + "g",
		"a space inside":      hex.EncodeToString(short) + " " + hex.EncodeToString(short),
		"all zero key":        strings.Repeat("0", 64),
		"a control character": hex.EncodeToString(short[:15]) + "\x00",
	} {
		_, err := ParseKey(in)
		if err == nil {
			t.Errorf("%s: ParseKey accepted %q", name, in)
			continue
		}
		if in != "" && strings.Contains(err.Error(), strings.TrimSpace(in)) {
			t.Errorf("%s: the error repeats the value: %v", name, err)
		}
	}
}

// ---- the key id ----

func TestKeyIDIsStableDistinctAndRevealsNothingAboutTheKey(t *testing.T) {
	a, b := randomKey(t), randomKey(t)
	first, second := KeyID(a), KeyID(a)
	if first != second || first == KeyID(b) {
		t.Errorf("key ids are not a function of the key: %q %q %q", first, second, KeyID(b))
	}
	id := KeyID(a)
	if len(id) != 16 || strings.Trim(id, "0123456789abcdef") != "" {
		t.Errorf("key id %q is not 16 hex characters", id)
	}
	if strings.Contains(hex.EncodeToString(a), id) {
		t.Errorf("the key id is a slice of the key")
	}
}

// ---- sealing ----

func TestSealThenOpenReturnsTheSecret(t *testing.T) {
	k := ring(t, randomKey(t))
	sealed, id, err := k.Seal(42, testSecret)
	if err != nil {
		t.Fatal(err)
	}
	if id != k.KeyID() {
		t.Errorf("Seal returned key id %q, want %q", id, k.KeyID())
	}
	got, err := k.Open(42, id, sealed)
	if err != nil || !bytes.Equal(got, testSecret) {
		t.Errorf("Open = %q, %v", got, err)
	}
}

func TestSealedSecretHoldsNoPlaintextAndGrowsByNonceAndTag(t *testing.T) {
	k := ring(t, randomKey(t))
	sealed, _, err := k.Seal(1, testSecret)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(sealed, testSecret) || bytes.Contains(sealed, []byte("GEZDGNBV")) {
		t.Errorf("the sealed secret contains the plain secret")
	}
	// version byte + 12 byte nonce + secret + 16 byte tag
	if want := 1 + 12 + len(testSecret) + 16; len(sealed) != want {
		t.Errorf("sealed length %d, want %d", len(sealed), want)
	}
}

func TestEverySealUsesAFreshNonce(t *testing.T) {
	k := ring(t, randomKey(t))
	seen := map[string]bool{}
	for i := 0; i < 200; i++ {
		sealed, _, err := k.Seal(1, testSecret)
		if err != nil {
			t.Fatal(err)
		}
		n := string(sealed[1:13])
		if seen[n] {
			t.Fatalf("nonce repeated after %d seals", i)
		}
		seen[n] = true
	}
	a, _, _ := k.Seal(1, testSecret)
	b, _, _ := k.Seal(1, testSecret)
	if bytes.Equal(a, b) {
		t.Errorf("sealing the same secret twice gave the same bytes")
	}
}

func TestOpenRefusesTheWrongKeyUserIdKeyIdAndTampering(t *testing.T) {
	k := ring(t, randomKey(t))
	sealed, id, _ := k.Seal(7, testSecret)

	other := ring(t, randomKey(t))
	if _, err := other.Open(7, id, sealed); !errors.Is(err, ErrUnknownKey) {
		t.Errorf("another key (same id claimed): %v, want ErrUnknownKey", err)
	}
	if _, err := k.Open(8, id, sealed); !errors.Is(err, ErrCannotOpen) {
		t.Errorf("another user id: %v, want ErrCannotOpen (the id is bound into the seal)", err)
	}
	if _, err := k.Open(7, "0000000000000000", sealed); !errors.Is(err, ErrUnknownKey) {
		t.Errorf("an unknown key id: %v, want ErrUnknownKey", err)
	}
	// Flip every byte in turn: nothing opens.
	for i := range sealed {
		bad := bytes.Clone(sealed)
		bad[i] ^= 0x01
		if got, err := k.Open(7, id, bad); err == nil {
			t.Fatalf("flipping byte %d still opened: %q", i, got)
		}
	}
	// Truncated and empty blobs, and an unknown format version, fail without panicking.
	for name, blob := range map[string][]byte{
		"nil":       nil,
		"empty":     {},
		"one byte":  {1},
		"no tag":    sealed[:13],
		"truncated": sealed[:len(sealed)-1],
		"extended":  append(bytes.Clone(sealed), 0),
		"version 2": append([]byte{2}, sealed[1:]...),
		"version 0": append([]byte{0}, sealed[1:]...),
	} {
		if _, err := k.Open(7, id, blob); !errors.Is(err, ErrCannotOpen) {
			t.Errorf("%s: %v, want ErrCannotOpen", name, err)
		}
	}
}

func TestOpenErrorsNeverContainTheSecretOrTheKey(t *testing.T) {
	key := randomKey(t)
	k := ring(t, key)
	sealed, id, _ := k.Seal(7, testSecret)
	sealed[len(sealed)-1] ^= 1
	_, err := k.Open(7, id, sealed)
	if err == nil {
		t.Fatal("tampered blob opened")
	}
	for _, leak := range []string{string(testSecret), hex.EncodeToString(key), base64.StdEncoding.EncodeToString(key)} {
		if strings.Contains(err.Error(), leak) {
			t.Errorf("the error contains %q", leak)
		}
	}
}

// Rotation: a key that is no longer the active one still opens what it sealed,
// and new secrets are sealed with the active one.
func TestAKeyringWithARetiredKeyStillOpensOldSecrets(t *testing.T) {
	oldKey, newKey := randomKey(t), randomKey(t)
	oldRing := ring(t, oldKey)
	sealedOld, oldID, _ := oldRing.Seal(5, testSecret)

	rotated := ring(t, newKey, oldKey)
	if rotated.KeyID() != KeyID(newKey) {
		t.Fatalf("active key id = %q, want the new key's", rotated.KeyID())
	}
	if got, err := rotated.Open(5, oldID, sealedOld); err != nil || !bytes.Equal(got, testSecret) {
		t.Errorf("opening an old secret: %q, %v", got, err)
	}
	sealedNew, newID, _ := rotated.Seal(5, testSecret)
	if newID != KeyID(newKey) {
		t.Errorf("new seals use key id %q, want the active key's %q", newID, KeyID(newKey))
	}
	if _, err := oldRing.Open(5, newID, sealedNew); !errors.Is(err, ErrUnknownKey) {
		t.Errorf("the old ring opened a secret of the new key: %v", err)
	}
	if !rotated.Knows(oldID) || !rotated.Knows(newID) || rotated.Knows("ffffffffffffffff") {
		t.Errorf("Knows is wrong")
	}
}

func TestNewKeyringNeedsThirtyTwoByteKeys(t *testing.T) {
	good := randomKey(t)
	for name, build := range map[string]func() error{
		"no key":        func() error { _, err := NewKeyring(nil); return err },
		"short active":  func() error { _, err := NewKeyring(make([]byte, 31)); return err },
		"long active":   func() error { _, err := NewKeyring(make([]byte, 33)); return err },
		"short retired": func() error { _, err := NewKeyring(good, make([]byte, 16)); return err },
		"nil retired":   func() error { _, err := NewKeyring(good, nil); return err },
	} {
		if err := build(); err == nil {
			t.Errorf("%s: NewKeyring accepted it", name)
		}
	}
	// The same key as active and retired is harmless and not an error.
	if _, err := NewKeyring(good, good); err != nil {
		t.Errorf("the same key twice: %v", err)
	}
}
