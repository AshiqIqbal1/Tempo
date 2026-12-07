package mfa

import (
	"encoding/hex"
	"errors"
	"strings"
	"testing"
)

type fakeUsage struct {
	usage map[string]int
	err   error
}

func (f fakeUsage) MFAKeyUsage() (map[string]int, error) { return f.usage, f.err }

// AC-O2: with any account enrolled and the key unavailable, the server must
// refuse to start. It must never run with the second step skipped.
func TestStartupRefusesWhenAnAccountIsEnrolledAndThereIsNoKey(t *testing.T) {
	dir := t.TempDir()
	keys, _ := openKeys(t, "", dir)
	err := CheckStartup(fakeUsage{usage: map[string]int{"abcd": 2}}, keys)
	if err == nil {
		t.Fatal("CheckStartup passed with enrolled accounts and no key")
	}
	msg := err.Error()
	for _, want := range []string{"TEMPO_MFA_KEY", "TEMPO_MFA_KEY_FILE", keyFile(dir), "reset-mfa --all", "2 accounts"} {
		if !strings.Contains(msg, want) {
			t.Errorf("the message does not mention %q:\n%s", want, msg)
		}
	}
	if !errors.Is(err, ErrNoKey) {
		t.Errorf("the error does not wrap ErrNoKey")
	}
}

func TestStartupSaysAccountInTheSingular(t *testing.T) {
	keys, _ := openKeys(t, "", t.TempDir())
	err := CheckStartup(fakeUsage{usage: map[string]int{"abcd": 1}}, keys)
	if err == nil || !strings.Contains(err.Error(), "1 account ") {
		t.Errorf("err = %v", err)
	}
}

func TestStartupPassesWhenNobodyIsEnrolledWhateverTheKey(t *testing.T) {
	keys, _ := openKeys(t, "", t.TempDir())
	for name, u := range map[string]fakeUsage{"nil usage": {}, "empty usage": {usage: map[string]int{}}} {
		if err := CheckStartup(u, keys); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestStartupPassesWhenTheKeyCanOpenEveryEnrolment(t *testing.T) {
	key := randomKey(t)
	keys, _ := openKeys(t, hex.EncodeToString(key), t.TempDir())
	if err := CheckStartup(fakeUsage{usage: map[string]int{KeyID(key): 3}}, keys); err != nil {
		t.Errorf("err = %v", err)
	}
}

func TestStartupRefusesWhenSomeEnrolmentWasSealedWithADifferentKey(t *testing.T) {
	key, other := randomKey(t), randomKey(t)
	keys, _ := openKeys(t, hex.EncodeToString(key), t.TempDir())
	err := CheckStartup(fakeUsage{usage: map[string]int{KeyID(key): 3, KeyID(other): 1}}, keys)
	if err == nil {
		t.Fatal("CheckStartup passed although one enrolment cannot be opened")
	}
	for _, want := range []string{"1 account", "reset-mfa --all", "TEMPO_MFA_KEY"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("the message does not mention %q:\n%s", want, err)
		}
	}
	for _, leak := range []string{KeyID(other), KeyID(key), hex.EncodeToString(key)} {
		if strings.Contains(err.Error(), leak) {
			t.Errorf("the message contains a key id or key")
		}
	}
}

func TestStartupFailsClosedWhenTheDatabaseCannotBeRead(t *testing.T) {
	keys, _ := openKeys(t, "", t.TempDir())
	boom := errors.New("disk on fire")
	if err := CheckStartup(fakeUsage{err: boom}, keys); !errors.Is(err, boom) {
		t.Errorf("err = %v, want the database error: an unreadable table must not read as 'nobody enrolled'", err)
	}
}

// A retired file key counts: enrolments made with the generated file keep
// working after a supplied key is added.
func TestStartupPassesForEnrolmentsOfTheGeneratedKeyAfterASuppliedOneIsAdded(t *testing.T) {
	dir := t.TempDir()
	gen, _ := openKeys(t, "", dir)
	genRing, err := gen.Ensure()
	if err != nil {
		t.Fatal(err)
	}
	keys, _ := openKeys(t, hex.EncodeToString(randomKey(t)), dir)
	if err := CheckStartup(fakeUsage{usage: map[string]int{genRing.KeyID(): 4}}, keys); err != nil {
		t.Errorf("err = %v", err)
	}
}
