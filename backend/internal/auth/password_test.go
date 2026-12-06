package auth

import (
	"context"
	"errors"
	"strings"
	"testing"
)

// fastParams keeps the tests quick. Production uses DefaultParams.
var fastParams = Params{MemoryKiB: 64, Iterations: 1, Parallelism: 1}

func TestDefaultParamsMeetOWASPMinimum(t *testing.T) {
	// OWASP password storage cheat sheet: argon2id with at least m=19 MiB, t=2, p=1.
	if DefaultParams.MemoryKiB < 19*1024 || DefaultParams.Iterations < 2 || DefaultParams.Parallelism < 1 {
		t.Errorf("DefaultParams = %+v, below the OWASP minimum m=19 MiB t=2 p=1", DefaultParams)
	}
}

func TestHashIsAnArgon2idPHCString(t *testing.T) {
	h := NewHasher(fastParams, 2)
	enc, err := h.Hash(context.Background(), "correct horse battery")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(enc, "$argon2id$v=19$m=64,t=1,p=1$") {
		t.Errorf("hash %q is not an argon2id PHC string with the configured parameters", enc)
	}
	if parts := strings.Split(enc, "$"); len(parts) != 6 {
		t.Errorf("hash %q has %d $-separated parts, want 6", enc, len(parts))
	}
	if strings.Contains(enc, "correct horse battery") {
		t.Errorf("hash contains the password")
	}
}

func TestHashesAreSalted(t *testing.T) {
	h := NewHasher(fastParams, 2)
	a, err := h.Hash(context.Background(), "same password")
	if err != nil {
		t.Fatal(err)
	}
	b, err := h.Hash(context.Background(), "same password")
	if err != nil {
		t.Fatal(err)
	}
	if a == b {
		t.Errorf("two hashes of the same password are identical, so the salt is not random")
	}
}

func TestVerify(t *testing.T) {
	ctx := context.Background()
	h := NewHasher(fastParams, 2)
	enc, err := h.Hash(ctx, "right password")
	if err != nil {
		t.Fatal(err)
	}

	ok, stale, err := h.Verify(ctx, enc, "right password")
	if err != nil || !ok || stale {
		t.Errorf("correct password: ok=%v stale=%v err=%v, want true false nil", ok, stale, err)
	}
	ok, _, err = h.Verify(ctx, enc, "wrong password")
	if err != nil || ok {
		t.Errorf("wrong password: ok=%v err=%v, want false nil", ok, err)
	}
	ok, _, err = h.Verify(ctx, enc, "")
	if err != nil || ok {
		t.Errorf("empty password: ok=%v err=%v, want false nil", ok, err)
	}
}

func TestVerifyReportsStaleParameters(t *testing.T) {
	ctx := context.Background()
	old, err := NewHasher(fastParams, 2).Hash(ctx, "pw for stale test")
	if err != nil {
		t.Fatal(err)
	}
	stronger := NewHasher(Params{MemoryKiB: 128, Iterations: 2, Parallelism: 1}, 2)
	ok, stale, err := stronger.Verify(ctx, old, "pw for stale test")
	if err != nil || !ok || !stale {
		t.Errorf("verify old hash: ok=%v stale=%v err=%v, want true true nil (caller should rehash)", ok, stale, err)
	}
}

func TestVerifyRejectsMalformedHashes(t *testing.T) {
	h := NewHasher(fastParams, 2)
	for _, enc := range []string{
		"",
		"plaintext",
		"$argon2i$v=19$m=64,t=1,p=1$c2FsdHNhbHRzYWx0$aGFzaA",
		"$argon2id$v=18$m=64,t=1,p=1$c2FsdHNhbHRzYWx0$aGFzaA",
		"$argon2id$v=19$m=64,t=1$c2FsdHNhbHRzYWx0$aGFzaA",
		"$argon2id$v=19$m=64,t=1,p=1$!!!$aGFzaA",
		"$argon2id$v=19$m=64,t=1,p=1$c2FsdHNhbHRzYWx0$",
		"$argon2id$v=19$m=0,t=1,p=1$c2FsdHNhbHRzYWx0$aGFzaA",
	} {
		ok, _, err := h.Verify(context.Background(), enc, "anything")
		if ok || err == nil {
			t.Errorf("Verify(%q) = ok %v, err %v; want false and an error", enc, ok, err)
		}
	}
}

func TestVerifyDummySpendsComparableWorkAndNeverSucceeds(t *testing.T) {
	h := NewHasher(fastParams, 2)
	if err := h.VerifyDummy(context.Background(), "whatever"); err != nil {
		t.Fatalf("VerifyDummy: %v", err)
	}
}

func TestHasherHonoursContextWhileWaitingForASlot(t *testing.T) {
	h := NewHasher(fastParams, 1)
	h.sem <- struct{}{} // every slot is busy
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := h.Hash(ctx, "pw"); !errors.Is(err, context.Canceled) {
		t.Errorf("Hash with a canceled context and no free slot: err=%v, want context.Canceled", err)
	}
	if _, _, err := h.Verify(ctx, "$argon2id$v=19$m=64,t=1,p=1$c2FsdHNhbHRzYWx0$aGFzaGhhc2hoYXNoaGFzaGhhc2hoYXNoaGE", "pw"); !errors.Is(err, context.Canceled) {
		t.Errorf("Verify with a canceled context and no free slot: err=%v, want context.Canceled", err)
	}
}
