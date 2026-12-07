package totp

import (
	"net/url"
	"strings"
	"testing"
	"time"
)

// rfcSecret is the ASCII key "12345678901234567890" that RFC 4226 and RFC 6238
// use for their SHA-1 test vectors.
var rfcSecret = []byte("12345678901234567890")

func at(unix int64) time.Time { return time.Unix(unix, 0).UTC() }

// RFC 6238 Appendix B, SHA-1 rows. The RFC prints eight digits; the server uses
// six, which are the last six of the same number.
var rfc6238 = []struct {
	unix  int64
	eight string
}{
	{59, "94287082"},
	{1111111109, "07081804"},
	{1111111111, "14050471"},
	{1234567890, "89005924"},
	{2000000000, "69279037"},
	{20000000000, "65353130"},
}

func TestRFC6238VectorsWithEightDigits(t *testing.T) {
	for _, v := range rfc6238 {
		step := Step(at(v.unix))
		if got := hotp(rfcSecret, uint64(step), 8); got != v.eight {
			t.Errorf("T=%d: eight-digit code = %s, want %s", v.unix, got, v.eight)
		}
	}
}

func TestSixDigitCodesAreTheLastSixDigitsOfTheRFCVectors(t *testing.T) {
	for _, v := range rfc6238 {
		want := v.eight[2:]
		if got := Code(rfcSecret, Step(at(v.unix))); got != want {
			t.Errorf("T=%d: Code = %s, want %s", v.unix, got, want)
		}
		if got := CodeAt(rfcSecret, at(v.unix)); got != want {
			t.Errorf("T=%d: CodeAt = %s, want %s", v.unix, got, want)
		}
	}
}

// RFC 4226 Appendix D: the HOTP values for counters 0 to 9 pin down the
// truncation, which the TOTP vectors only sample.
func TestRFC4226HOTPVectors(t *testing.T) {
	want := []string{"755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871", "520489"}
	for counter, code := range want {
		if got := hotp(rfcSecret, uint64(counter), 6); got != code {
			t.Errorf("counter %d: %s, want %s", counter, got, code)
		}
	}
}

// Edge case: a code that starts with zeros keeps them. T=1111111109 gives 081804.
func TestLeadingZerosAreKept(t *testing.T) {
	got := Code(rfcSecret, Step(at(1111111109)))
	if got != "081804" || len(got) != 6 {
		t.Errorf("code = %q, want %q", got, "081804")
	}
}

func TestStepBoundaries(t *testing.T) {
	for _, c := range []struct {
		unix int64
		step int64
	}{{0, 0}, {29, 0}, {30, 1}, {59, 1}, {60, 2}, {1111111109, 37037036}, {1111111111, 37037037}} {
		if got := Step(at(c.unix)); got != c.step {
			t.Errorf("Step(%d) = %d, want %d", c.unix, got, c.step)
		}
	}
	// A time before 1970 is not a real clock; it must not wrap into a huge step.
	if got := Step(at(-1)); got != 0 {
		t.Errorf("Step(-1) = %d, want 0", got)
	}
}

// Edge case: clock skew. The server accepts the step before, the current one
// and the step after, which is about 30 seconds of skew either way, and no more.
func TestMatchToleratesOneStepEitherSideAndNoMore(t *testing.T) {
	now := at(1111111111)
	cur := Step(now)
	for _, c := range []struct {
		name string
		step int64
		ok   bool
	}{
		{"two steps ago", cur - 2, false},
		{"one step ago", cur - 1, true},
		{"this step", cur, true},
		{"next step", cur + 1, true},
		{"two steps ahead", cur + 2, false},
	} {
		step, ok := Match(rfcSecret, Code(rfcSecret, c.step), now, 0)
		if ok != c.ok {
			t.Errorf("%s: ok = %v, want %v", c.name, ok, c.ok)
		}
		if ok && step != c.step {
			t.Errorf("%s: matched step %d, want %d", c.name, step, c.step)
		}
	}
}

// Edge case: replay. RFC 6238 section 5.2: a verifier must not accept a second
// use of a code, so a step at or below the last accepted one never matches.
func TestMatchRefusesAStepAtOrBelowTheLastAccepted(t *testing.T) {
	now := at(1111111111)
	cur := Step(now)
	code := Code(rfcSecret, cur)
	if _, ok := Match(rfcSecret, code, now, cur); ok {
		t.Errorf("a code for the last accepted step was accepted again")
	}
	if _, ok := Match(rfcSecret, code, now, cur+1); ok {
		t.Errorf("a code for a step before the last accepted one was accepted")
	}
	if step, ok := Match(rfcSecret, code, now, cur-1); !ok || step != cur {
		t.Errorf("a code for a step after the last accepted one: step %d ok %v, want %d true", step, ok, cur)
	}
}

// Edge case: a clock that jumps backwards must not reopen replay. The last
// accepted step is ahead of "now", and the old codes stay refused.
func TestMatchAfterTheClockJumpsBackwards(t *testing.T) {
	later := at(2000000000)
	used := Step(later)
	earlier := at(2000000000 - 600) // ten minutes back
	if _, ok := Match(rfcSecret, Code(rfcSecret, Step(earlier)), earlier, used); ok {
		t.Errorf("a code from before the last accepted step was accepted after a backwards jump")
	}
}

// Two neighbouring steps give the same code about once in a million secrets.
// The choice between them is made by newestUnused, tested here directly because
// finding a real colliding secret would take millions of HMACs.
func TestNewestUnusedPicksTheNewestMatchingStepAfterTheLastAccepted(t *testing.T) {
	steps := [3]int64{99, 100, 101}
	for _, c := range []struct {
		name    string
		matched [3]bool
		last    int64
		want    int64
		ok      bool
	}{
		{"none", [3]bool{}, 0, 0, false},
		{"one", [3]bool{false, true, false}, 0, 100, true},
		{"two, both unused: the newer", [3]bool{true, true, false}, 0, 100, true},
		{"all three", [3]bool{true, true, true}, 0, 101, true},
		{"newer one already used, older one is too", [3]bool{true, true, false}, 100, 0, false},
		{"older used, newer free", [3]bool{true, false, true}, 99, 101, true},
		{"used equals the match", [3]bool{false, false, true}, 101, 0, false},
		{"used is ahead of every step", [3]bool{true, true, true}, 500, 0, false},
	} {
		got, ok := newestUnused(steps, c.matched, c.last)
		if ok != c.ok || (ok && got != c.want) {
			t.Errorf("%s: step %d ok %v, want %d %v", c.name, got, ok, c.want, c.ok)
		}
	}
}

// Edge case: only exactly six ASCII digits can match. Nothing else panics or matches.
func TestMatchOnlyAcceptsSixASCIIDigits(t *testing.T) {
	now := at(1111111109) // the code here is 081804
	good := Code(rfcSecret, Step(now))
	cases := map[string]string{
		"five digits":          good[:5],
		"seven digits":         good + "0",
		"empty":                "",
		"six letters":          "abcdef",
		"digits and a letter":  "08180a",
		"leading space":        " " + good[1:],
		"trailing space":       good[:5] + " ",
		"hyphen inside":        good[:3] + "-" + good[4:],
		"full-width digits":    "０８１８０４",
		"arabic-indic digits":  "٠٨١٨٠٤",
		"zero-width joiner":    good[:3] + "\u200d" + good[3:],
		"combining mark":       good[:5] + "́",
		"plus sign":            "+81804",
		"hex looking":          "0x1804",
		"nul bytes":            "08\x00804",
		"a very long string":   strings.Repeat("0", 1<<20),
		"newline at the end":   good + "\n",
		"unicode minus":        "−81804",
		"six non-digit symbol": "!!!!!!",
	}
	for name, code := range cases {
		if _, ok := Match(rfcSecret, code, now, 0); ok {
			t.Errorf("%s (%q) matched", name, code)
		}
	}
	if _, ok := Match(rfcSecret, good, now, 0); !ok {
		t.Fatalf("the real code %q did not match", good)
	}
}

func TestMatchWithAnEmptySecretNeverMatches(t *testing.T) {
	now := at(1111111109)
	if _, ok := Match(nil, Code(nil, Step(now)), now, 0); ok {
		t.Errorf("an empty secret matched")
	}
}

func TestNewSecretIsTwentyRandomBytes(t *testing.T) {
	a, err := NewSecret()
	if err != nil {
		t.Fatal(err)
	}
	b, _ := NewSecret()
	if len(a) != SecretBytes || SecretBytes != 20 {
		t.Errorf("secret is %d bytes, want 20 (RFC 4226 recommends 160 bits)", len(a))
	}
	if string(a) == string(b) {
		t.Errorf("two secrets are equal")
	}
}

func TestSecretEncodingIsBase32WithoutPadding(t *testing.T) {
	got := EncodeSecret(rfcSecret)
	if got != "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" {
		t.Errorf("EncodeSecret = %q", got)
	}
	if strings.Contains(got, "=") {
		t.Errorf("padding in %q", got)
	}
	for _, in := range []string{got, strings.ToLower(got), "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ", got + "====", strings.ToLower(got[:8]) + "-" + got[8:]} {
		back, err := DecodeSecret(in)
		if err != nil || string(back) != string(rfcSecret) {
			t.Errorf("DecodeSecret(%q) = %q, %v", in, back, err)
		}
	}
	for _, bad := range []string{"", "not base32 !", "GEZDGNBV1"} {
		if _, err := DecodeSecret(bad); err == nil {
			t.Errorf("DecodeSecret(%q) succeeded", bad)
		}
	}
}

func TestURI(t *testing.T) {
	got := URI("Tempo", "alice", rfcSecret)
	want := "otpauth://totp/Tempo:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Tempo&algorithm=SHA1&digits=6&period=30"
	if got != want {
		t.Errorf("URI =\n  %s\nwant\n  %s", got, want)
	}
}

// Edge case: the account name goes into the label of the URI. Real usernames are
// plain ASCII, but the label is encoded anyway so that no name can break it.
func TestURIEncodesTheLabel(t *testing.T) {
	for _, account := range []string{"a.b-c_d", "we:ird name", "a/b?c=d&e#f", "ünï", "Ann+Bob@host", "100%"} {
		raw := URI("Tempo", account, rfcSecret)
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatalf("%q: not a URI: %v", account, err)
		}
		if u.Scheme != "otpauth" || u.Host != "totp" {
			t.Errorf("%q: scheme %q host %q", account, u.Scheme, u.Host)
		}
		issuer, name, ok := strings.Cut(strings.TrimPrefix(u.Path, "/"), ":")
		if !ok || issuer != "Tempo" || name != account {
			t.Errorf("%q: label decodes to issuer %q account %q", account, issuer, name)
		}
		q := u.Query()
		if q.Get("secret") != EncodeSecret(rfcSecret) || q.Get("issuer") != "Tempo" || q.Get("algorithm") != "SHA1" ||
			q.Get("digits") != "6" || q.Get("period") != "30" || len(q) != 5 {
			t.Errorf("%q: query = %v", account, q)
		}
	}
	if raw := URI("My Server", "alice", rfcSecret); !strings.HasPrefix(raw, "otpauth://totp/My%20Server:alice?") || !strings.Contains(raw, "issuer=My+Server") && !strings.Contains(raw, "issuer=My%20Server") {
		t.Errorf("issuer with a space = %s", raw)
	}
}
