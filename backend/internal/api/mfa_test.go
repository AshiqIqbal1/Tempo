package api

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// Two-step verification over HTTP. The rules of the code check itself (one
// verifier, one persisted counter, replay, single-use backup codes) are tested
// in package db; these tests prove that every route goes through it, and that
// the replies are the contract in docs/api.md. Criteria are named AC-... after
// the spec.

const (
	mfaPW  = "mfa-password-123"
	mfaAPI = apiV1
)

type enrollReply struct {
	Secret    string    `json:"secret"`
	URI       string    `json:"uri"`
	ExpiresAt time.Time `json:"expires_at"`
}

type backupReply struct {
	BackupCodes []string `json:"backup_codes"`
}

type mfaStatusReply struct {
	Enabled              bool       `json:"enabled"`
	EnabledAt            *time.Time `json:"enabled_at"`
	BackupCodesRemaining int        `json:"backup_codes_remaining"`
}

type challengeReply struct {
	Error struct {
		Code    string `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
	MFAToken     string    `json:"mfa_token"`
	MFAExpiresAt time.Time `json:"mfa_expires_at"`
}

// mfaAccount is a person who may enrol: an account with a password and one
// session, and, once enrolled, the secret and backup codes the server gave.
type mfaAccount struct {
	t        *testing.T
	e        *testEnv
	user     models.User
	password string
	token    string
	secret   []byte
	backups  []string
}

func (e *testEnv) newMFAAccount(name string) *mfaAccount {
	e.t.Helper()
	u, token := e.newAccount(name, mfaPW, models.RoleUser)
	return &mfaAccount{t: e.t, e: e, user: u, password: mfaPW, token: token}
}

func jsonBody(kv ...any) string {
	m := map[string]any{}
	for i := 0; i+1 < len(kv); i += 2 {
		m[kv[i].(string)] = kv[i+1]
	}
	b, _ := json.Marshal(m)
	return string(b)
}

// as posts as this account's session.
func (a *mfaAccount) post(path, body string) *httptest.ResponseRecorder {
	a.t.Helper()
	return a.e.postJSON(mfaAPI+path, body, bearer(a.token)...)
}

func (a *mfaAccount) status() mfaStatusReply {
	a.t.Helper()
	rec := a.e.get(mfaAPI+"/me/mfa", bearer(a.token)...)
	if rec.Code != http.StatusOK {
		a.t.Fatalf("GET /me/mfa: %d %s", rec.Code, rec.Body.String())
	}
	var s mfaStatusReply
	if err := json.Unmarshal(rec.Body.Bytes(), &s); err != nil {
		a.t.Fatal(err)
	}
	return s
}

func (a *mfaAccount) start() enrollReply {
	a.t.Helper()
	rec := a.post("/me/mfa/enroll", jsonBody("password", a.password))
	if rec.Code != http.StatusOK {
		a.t.Fatalf("enroll start: %d %s", rec.Code, rec.Body.String())
	}
	var r enrollReply
	if err := json.Unmarshal(rec.Body.Bytes(), &r); err != nil {
		a.t.Fatal(err)
	}
	secret, err := totp.DecodeSecret(r.Secret)
	if err != nil {
		a.t.Fatalf("the secret %q: %v", r.Secret, err)
	}
	a.secret = secret
	return r
}

// code is the right code for the current moment.
func (a *mfaAccount) code() string { return totp.CodeAt(a.secret, a.e.clock.Now()) }

// fresh moves the clock on one step, so that the code is not one already used.
func (a *mfaAccount) fresh() string {
	a.e.clock.Advance(totp.Period * time.Second)
	return a.code()
}

// wrong is six digits that are not valid within two steps either way.
func (a *mfaAccount) wrong() string {
	a.t.Helper()
	cur := totp.Step(a.e.clock.Now())
	valid := map[string]bool{}
	for s := cur - 2; s <= cur+2; s++ {
		valid[totp.Code(a.secret, s)] = true
	}
	for i := 0; i < 1000; i++ {
		if c := fmt.Sprintf("%06d", i); !valid[c] {
			return c
		}
	}
	a.t.Fatal("no wrong code")
	return ""
}

// enroll starts and confirms with the current code, and leaves the clock one
// step later because the confirming code is used up.
func (a *mfaAccount) enroll() {
	a.t.Helper()
	a.start()
	rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code()))
	if rec.Code != http.StatusOK {
		a.t.Fatalf("confirm: %d %s", rec.Code, rec.Body.String())
	}
	var b backupReply
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil || len(b.BackupCodes) != mfa.BackupCodeCount {
		a.t.Fatalf("confirm reply %s: %v", rec.Body.String(), err)
	}
	a.backups = b.BackupCodes
	a.e.clock.Advance(totp.Period * time.Second)
}

// password step of a sign-in: the challenge token for this account.
func (a *mfaAccount) challenge() string {
	a.t.Helper()
	rec := a.e.postJSON(mfaAPI+"/login", loginBody(a.user.Username, a.password), anonymous...)
	var c challengeReply
	if err := json.Unmarshal(rec.Body.Bytes(), &c); err != nil || rec.Code != http.StatusUnauthorized || c.Error.Code != "mfa_required" || c.MFAToken == "" {
		a.t.Fatalf("login: %d %s, want an mfa_required challenge", rec.Code, rec.Body.String())
	}
	return c.MFAToken
}

// step2 posts the code step of a sign-in with one field set.
func (a *mfaAccount) step2(token, field, code string) *httptest.ResponseRecorder {
	a.t.Helper()
	return a.e.postJSON(mfaAPI+"/login/mfa", jsonBody("mfa_token", token, field, code, "device_name", "Pixel 8"), anonymous...)
}

// signIn runs both steps with a code and expects a session.
func (a *mfaAccount) signIn(code string) sessionReply {
	a.t.Helper()
	return decodeSession(a.t, a.step2(a.challenge(), "code", code), http.StatusOK)
}

// failCodes sends n wrong codes at the sign-in code step, one challenge for
// every four, expects each to be answered as a wrong code, and returns them.
func (a *mfaAccount) failCodes(n int) []string {
	a.t.Helper()
	token := ""
	var sent []string
	for i := 0; i < n; i++ {
		if i%4 == 0 {
			token = a.challenge()
		}
		g := a.wrong()
		sent = append(sent, g)
		assertError(a.t, a.step2(token, "code", g), http.StatusUnauthorized, "invalid_code")
	}
	return sent
}

func dec[T any](t *testing.T, rec *httptest.ResponseRecorder) T {
	t.Helper()
	var v T
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return v
}

func noStore(t *testing.T, rec *httptest.ResponseRecorder, what string) {
	t.Helper()
	if cc := rec.Header().Get("Cache-Control"); cc != "no-store" {
		t.Errorf("%s: Cache-Control = %q, want no-store", what, cc)
	}
}

func retryAfter(t *testing.T, rec *httptest.ResponseRecorder) int {
	t.Helper()
	n, err := strconv.Atoi(rec.Header().Get("Retry-After"))
	if err != nil || n < 1 {
		t.Fatalf("Retry-After = %q, want whole seconds", rec.Header().Get("Retry-After"))
	}
	return n
}

// restart closes the database and opens the file again behind a new router, as
// a server restart does: the limiters start empty, the database keeps its state.
func (e *testEnv) restart() {
	e.t.Helper()
	if err := e.store.Close(); err != nil {
		e.t.Fatal(err)
	}
	store, err := db.New(e.dbPath)
	if err != nil {
		e.t.Fatal(err)
	}
	e.t.Cleanup(func() { _ = store.Close() })
	e.store = store
	e.opts.Store = store
	e.handler = NewRouter(e.opts)
}

// ---- enrollment ----

// AC-E1: starting returns a secret and an otpauth link, once, and turns nothing on.
func TestEnrollStartIssuesASecretAndALinkAndTurnsNothingOn(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	rec := a.post("/me/mfa/enroll", jsonBody("password", a.password))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
	}
	noStore(t, rec, "enroll start")
	r := dec[enrollReply](t, rec)
	secret, err := totp.DecodeSecret(r.Secret)
	if err != nil || len(secret) != totp.SecretBytes {
		t.Fatalf("secret %q: %d bytes, %v, want %d", r.Secret, len(secret), err, totp.SecretBytes)
	}
	if r.Secret != strings.ToUpper(r.Secret) || strings.ContainsAny(r.Secret, "= ") {
		t.Errorf("secret %q should be upper case base32 without padding, as authenticator apps show it", r.Secret)
	}
	if want := totp.URI("Tempo", aliceName, secret); r.URI != want {
		t.Errorf("uri = %q, want %q", r.URI, want)
	}
	for _, part := range []string{"otpauth://totp/Tempo:alice?", "secret=" + r.Secret, "issuer=Tempo", "algorithm=SHA1", "digits=6", "period=30"} {
		if !strings.Contains(r.URI, part) {
			t.Errorf("uri %q lacks %q", r.URI, part)
		}
	}
	if want := e.clock.Now().Add(db.MFAEnrollmentTTL); !r.ExpiresAt.Equal(want) {
		t.Errorf("expires_at = %v, want %v (15 minutes)", r.ExpiresAt, want)
	}
	// Nothing is on: status, the user and sign-in are as they were.
	if st := a.status(); st.Enabled || st.EnabledAt != nil || st.BackupCodesRemaining != 0 {
		t.Errorf("status after start = %+v, want off", st)
	}
	s := e.login(aliceName, mfaPW)
	if s.User.MFAEnabled {
		t.Errorf("mfa_enabled is true after start")
	}
	// The secret is stored encrypted: neither its bytes nor its text are in the file.
	assertNotInDatabase(t, e, string(secret), r.Secret)
}

func TestEnrollStartNeedsThePassword(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", "not my password")), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, a.post("/me/mfa/enroll", `{}`), http.StatusBadRequest, "bad_request")
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", strings.Repeat("p", 2000))), http.StatusBadRequest, "bad_request")
	assertError(t, a.post("/me/mfa/enroll", `not json`), http.StatusBadRequest, "bad_request")
	// Nothing was started by any of those.
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", "123456")), http.StatusConflict, "mfa_no_pending_enrollment")
	if _, err := os.Stat(e.opts.MFAKeys.Path()); err == nil {
		t.Errorf("the key file was made although nobody got as far as a secret")
	}
}

// A stolen session guesses the password through enrolment as through a password change.
func TestEnrollStartPasswordGuessesAreRateLimited(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	for range 10 {
		assertError(t, a.post("/me/mfa/enroll", jsonBody("password", "wrong")), http.StatusUnauthorized, "invalid_credentials")
	}
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", a.password)), http.StatusTooManyRequests, "rate_limited")
}

// The key file is made the first time someone enrols, not before, and only the owner reads it.
func TestTheKeyFileIsMadeAtTheFirstEnrolment(t *testing.T) {
	e := newEnv(t)
	path := e.opts.MFAKeys.Path()
	if _, err := os.Stat(path); err == nil {
		t.Fatalf("%s exists before anyone enrolled", path)
	}
	e.newMFAAccount(aliceName).enroll()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("no key file after the first enrolment: %v", err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Errorf("key file mode %v, want 0600", info.Mode().Perm())
	}
}

// R4, fail closed: with no key provider the server cannot enrol anyone.
func TestEnrollWithoutAKeyProviderIsUnavailable(t *testing.T) {
	e := newEnv(t, withoutMFAKeys())
	a := e.newMFAAccount(aliceName)
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", a.password)), http.StatusServiceUnavailable, "mfa_unavailable")
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", "123456")), http.StatusConflict, "mfa_no_pending_enrollment")
}

// AC-E2: confirming turns it on, returns ten backup codes once, ends the other
// sessions and keeps this one.
func TestConfirmTurnsTwoStepOnReturnsBackupCodesAndEndsOtherSessions(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	tablet := e.login(aliceName, mfaPW)
	a.start()
	rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code()))
	if rec.Code != http.StatusOK {
		t.Fatalf("confirm: %d %s", rec.Code, rec.Body.String())
	}
	noStore(t, rec, "confirm")
	codes := dec[backupReply](t, rec).BackupCodes
	if len(codes) != 10 {
		t.Fatalf("%d backup codes, want 10", len(codes))
	}
	seen := map[string]bool{}
	for _, c := range codes {
		if !auth.IsCode(c) || seen[c] {
			t.Errorf("backup code %q is not a fresh code of the usual shape", c)
		}
		seen[c] = true
	}
	// This session stays, the other is gone.
	if rec := e.get(mfaAPI+"/me", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Errorf("the session that confirmed was ended: %d", rec.Code)
	}
	assertError(t, e.get(mfaAPI+"/me", bearer(tablet.Token)...), http.StatusUnauthorized, "session_expired")
	// The user says so everywhere it is shown.
	me := dec[models.User](t, e.get(mfaAPI+"/me", bearer(a.token)...))
	if !me.MFAEnabled {
		t.Errorf("/me mfa_enabled = false after confirming")
	}
	st := a.status()
	if !st.Enabled || st.EnabledAt == nil || !st.EnabledAt.Equal(e.clock.Now()) || st.BackupCodesRemaining != 10 {
		t.Errorf("status = %+v, want enabled now with 10 backup codes", st)
	}
}

// AC-E3: a wrong code is a 401, keeps it off, counts, and leaves the secret usable.
func TestConfirmWithAWrongCodeKeepsItOffAndTheSecretUsable(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	env := assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	if !strings.Contains(env.Error.Message, "clock") {
		t.Errorf("message %q should hint at the phone's clock", env.Error.Message)
	}
	if a.status().Enabled {
		t.Errorf("a wrong code turned it on")
	}
	if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())); rec.Code != http.StatusOK {
		t.Errorf("the right code after a wrong one: %d %s", rec.Code, rec.Body.String())
	}
}

// AC-E4: an enrolment waits 15 minutes.
func TestConfirmAfterFifteenMinutesIsExpiredAndStartingAgainWorks(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	e.clock.Advance(db.MFAEnrollmentTTL - time.Second)
	// One second short of the limit still works for a code of the moment.
	if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())); rec.Code != http.StatusOK {
		t.Fatalf("confirm one second before the limit: %d %s", rec.Code, rec.Body.String())
	}
	b := e.newMFAAccount(bobName)
	b.start()
	e.clock.Advance(db.MFAEnrollmentTTL)
	assertError(t, b.post("/me/mfa/enroll/confirm", jsonBody("code", b.code())), http.StatusConflict, "mfa_enrollment_expired")
	b.enroll() // start again, confirm
	if !b.status().Enabled {
		t.Errorf("starting again after the expiry did not work")
	}
}

// AC-E5: an enrolled account cannot start again, and nothing changes.
func TestStartWhenAlreadyEnrolledIsAConflictAndChangesNothing(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	assertError(t, a.post("/me/mfa/enroll", jsonBody("password", a.password)), http.StatusConflict, "mfa_already_enabled")
	// The original secret is untouched: it still signs in.
	a.signIn(a.fresh())
}

// AC-E6: of two starts only the latest secret counts.
func TestOnlyTheLatestStartCanBeConfirmed(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	first := a.secret
	a.start()
	oldCode := totp.CodeAt(first, e.clock.Now())
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", oldCode)), http.StatusUnauthorized, "invalid_code")
	if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())); rec.Code != http.StatusOK {
		t.Errorf("the latest secret's code: %d %s", rec.Code, rec.Body.String())
	}
}

func TestConfirmStatesAreClearErrors(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", "123456")), http.StatusConflict, "mfa_no_pending_enrollment")
	a.enroll()
	assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", a.fresh())), http.StatusConflict, "mfa_already_enabled")
}

// Two confirmations of one enrolment at once: exactly one wins.
func TestConcurrentConfirmationsHaveOneWinner(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	body := jsonBody("code", a.code())
	codes := make([]int, 8)
	var wg sync.WaitGroup
	for i := range codes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i] = e.postJSON(mfaAPI+"/me/mfa/enroll/confirm", body, bearer(a.token)...).Code
		}()
	}
	wg.Wait()
	ok, conflict := 0, 0
	for _, c := range codes {
		switch c {
		case http.StatusOK:
			ok++
		case http.StatusConflict:
			conflict++
		default:
			t.Errorf("status %d, want 200 or 409", c)
		}
	}
	if ok != 1 || conflict != len(codes)-1 {
		t.Errorf("%d winners and %d conflicts of %d, want one winner", ok, conflict, len(codes))
	}
}

// Malformed requests are refused with a 400 before any counter moves: a code
// must be a JSON string, not empty and not longer than any code can be.
func TestMalformedCodeRequestsAreRefusedBeforeAnythingIsCounted(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	confirm := func(body string) *httptest.ResponseRecorder { return a.post("/me/mfa/enroll/confirm", body) }
	for name, body := range map[string]string{
		"missing":         `{}`,
		"empty":           jsonBody("code", ""),
		"only separators": jsonBody("code", " - -  "),
		"a JSON number":   fmt.Sprintf(`{"code":%s}`, a.code()),
		"a JSON null":     `{"code":null}`,
		"a JSON array":    `{"code":["123456"]}`,
		"not JSON":        `code=123456`,
		"just over 64":    jsonBody("code", strings.Repeat("1", 65)),
		"five thousand":   jsonBody("code", strings.Repeat("1", 5000)),
		"most of a MiB":   jsonBody("code", strings.Repeat("1", 900_000)),
	} {
		if rec := confirm(body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400 (%.80s)", name, rec.Code, rec.Body.String())
		}
	}
	// None of those counted: nine real wrong guesses still leave the right code usable.
	for range db.MFAMaxFailures - 1 {
		assertError(t, confirm(jsonBody("code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	}
	assertOK(t, confirm(jsonBody("code", a.code())))
}

// Anything that is not six ASCII digits, or a backup code, is a wrong code:
// answered as one, counted as one, never a crash or a different answer.
func TestInputThatIsNotACodeIsAWrongCode(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	for name, code := range map[string]string{
		"five digits":          "12345",
		"seven digits":         "1234567",
		"six letters":          "abcdef",
		"full-width digits":    "１２３４５６",
		"Arabic-Indic digits":  "١٢٣٤٥٦",
		"a zero-width space":   "123\u200b456",
		"a combining mark":     "12345\u0301 6",
		"digits and a letter":  "12345a",
		"emoji":                "🙂🙂🙂🙂🙂🙂",
		"a backup-code shape":  "ABCDE-FGHJK-MNPQR-STVWX",
		"dotless i":            "ıııı-ıııı-ıııı-ıııı-ıııı",
		"long s":               "ſſſſſſſſſſſſſſſſſſſſ",
		"an invalid UTF-8 run": "\xff\xfe\xfd123456",
	} {
		assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", code)), http.StatusUnauthorized, "invalid_code")
		// Clear the count, so that each case is judged on its own and not as a locked account.
		if _, err := e.store.ClearMFALock(a.user.ID); err != nil {
			t.Fatal(err)
		}
		_ = name
	}
	if a.status().Enabled {
		t.Errorf("an input that is not a code turned two-step on")
	}
}

func TestSpacesAndHyphensInACodeAreIgnored(t *testing.T) {
	for name, format := range map[string]func(string) string{
		"a space":        func(c string) string { return c[:3] + " " + c[3:] },
		"a hyphen":       func(c string) string { return c[:3] + "-" + c[3:] },
		"edges":          func(c string) string { return "  " + c + "\n" },
		"every position": func(c string) string { return strings.Join(strings.Split(c, ""), " ") },
	} {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			a := e.newMFAAccount(aliceName)
			a.start()
			if rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", format(a.code()))); rec.Code != http.StatusOK {
				t.Errorf("%d %s", rec.Code, rec.Body.String())
			}
		})
	}
}

// N2: a backup code never confirms an enrolment.
func TestConfirmNeverTakesABackupCode(t *testing.T) {
	e := newEnv(t)
	other := e.newMFAAccount(bobName)
	other.enroll()
	a := e.newMFAAccount(aliceName)
	a.start()
	for _, code := range []string{other.backups[0], "ABCDE-FGHJK-MNPQR-STVWX"} {
		assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", code)), http.StatusUnauthorized, "invalid_code")
	}
	if a.status().Enabled {
		t.Errorf("a backup code turned two-step on")
	}
}

// ---- status ----

// AC-E7: the status never carries a secret, a link or a code.
func TestStatusNeverCarriesASecretALinkOrACode(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	off := e.get(mfaAPI+"/me/mfa", bearer(a.token)...)
	if off.Code != http.StatusOK || !strings.Contains(off.Body.String(), `"enabled":false`) || !strings.Contains(off.Body.String(), `"backup_codes_remaining":0`) {
		t.Errorf("status when off: %d %s", off.Code, off.Body.String())
	}
	a.enroll()
	on := e.get(mfaAPI+"/me/mfa", bearer(a.token)...)
	st := dec[mfaStatusReply](t, on)
	if !st.Enabled || st.BackupCodesRemaining != 10 || st.EnabledAt == nil {
		t.Errorf("status when on = %+v", st)
	}
	var keys map[string]json.RawMessage
	_ = json.Unmarshal(on.Body.Bytes(), &keys)
	for k := range keys {
		switch k {
		case "enabled", "enabled_at", "backup_codes_remaining", "required", "enrollment_required":
		default:
			t.Errorf("status has a field %q the contract does not name", k)
		}
	}
	if b := on.Body.String(); !strings.Contains(b, `"required":false`) || !strings.Contains(b, `"enrollment_required":false`) {
		t.Errorf("a server without the administrator policy should say required and enrollment_required are false: %s", b)
	}
	body := on.Body.String()
	for _, secret := range append([]string{totp.EncodeSecret(a.secret), "otpauth"}, a.backups...) {
		if strings.Contains(body, secret) {
			t.Errorf("status contains %q", secret)
		}
	}
}

// ---- sign-in ----

// AC-S1: an account without two-step verification signs in exactly as before,
// to the released 3.0 app and to scripts: the same three fields, and a user that
// only gained a field.
func TestAnAccountWithoutTwoStepSignsInAsBefore(t *testing.T) {
	e := newEnv(t)
	e.newAccount(aliceName, alicePassword, models.RoleUser)
	for _, path := range []string{"/login", mfaAPI + "/login"} {
		rec := e.postJSON(path, `{"username":"alice","password":"alice-password-1","device_name":"Pixel 8"}`, anonymous...)
		decodeSession(t, rec, http.StatusOK)
		var top map[string]json.RawMessage
		if err := json.Unmarshal(rec.Body.Bytes(), &top); err != nil {
			t.Fatal(err)
		}
		if len(top) != 3 || top["token"] == nil || top["expires_at"] == nil || top["user"] == nil {
			t.Errorf("%s reply has fields %v, want exactly token, expires_at and user", path, keysOf(top))
		}
		var user map[string]any
		_ = json.Unmarshal(top["user"], &user)
		for _, k := range []string{"id", "username", "role", "created_at", "disabled", "mfa_enabled"} {
			if _, ok := user[k]; !ok {
				t.Errorf("%s user lacks %q: %v", path, k, user)
			}
		}
		if user["mfa_enabled"] != false {
			t.Errorf("%s mfa_enabled = %v, want false", path, user["mfa_enabled"])
		}
	}
}

func keysOf(m map[string]json.RawMessage) []string {
	var out []string
	for k := range m {
		out = append(out, k)
	}
	return out
}

// AC-S2: the password of an enrolled account gets no session, only a challenge.
func TestAnEnrolledAccountGetsAChallengeNotASession(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	sessions := func() int {
		return countRows(t, e, fmt.Sprintf("SELECT COUNT(*) FROM sessions WHERE user_id = %d", a.user.ID))
	}
	before := sessions()
	for _, path := range []string{mfaAPI + "/login", "/login"} {
		rec := e.postJSON(path, loginBody(aliceName, mfaPW), anonymous...)
		if sessions() != before {
			t.Errorf("%s created a session before the code", path)
		}
		env := assertError(t, rec, http.StatusUnauthorized, "mfa_required")
		noStore(t, rec, path+" mfa_required")
		if !strings.Contains(env.Error.Message, "two-step verification") || !strings.Contains(env.Error.Message, "Update the Tempo app") {
			t.Errorf("message %q should tell an old app to update", env.Error.Message)
		}
		var raw map[string]json.RawMessage
		_ = json.Unmarshal(rec.Body.Bytes(), &raw)
		if raw["token"] != nil || raw["user"] != nil || raw["expires_at"] != nil {
			t.Errorf("the reply carries session fields: %s", rec.Body.String())
		}
		c := dec[challengeReply](t, rec)
		if len(c.MFAToken) != 43 {
			t.Errorf("mfa_token %q has %d characters, want 43 (256 bits)", c.MFAToken, len(c.MFAToken))
		}
		if want := e.clock.Now().Add(db.MFAChallengeTTL); !c.MFAExpiresAt.Equal(want) {
			t.Errorf("mfa_expires_at = %v, want %v (5 minutes)", c.MFAExpiresAt, want)
		}
		// The challenge is not a session.
		if rec := e.get(mfaAPI+"/me", bearer(c.MFAToken)...); rec.Code != http.StatusUnauthorized {
			t.Errorf("the challenge token opened a session: %d", rec.Code)
		}
	}
}

// AC-S3: a right code issues the usual session and uses the challenge up.
func TestARightCodeIssuesTheSessionAndUsesTheChallengeUp(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	rec := a.step2(token, "code", a.code())
	s := decodeSession(t, rec, http.StatusOK)
	noStore(t, rec, "login/mfa")
	if len(s.Token) != 43 || s.User.Username != aliceName || !s.User.MFAEnabled {
		t.Errorf("session = %+v", s)
	}
	if want := e.clock.Now().Add(30 * 24 * time.Hour); !s.ExpiresAt.Equal(want) {
		t.Errorf("expires_at = %v, want %v (30 days, as a password sign-in)", s.ExpiresAt, want)
	}
	if rec := e.get(mfaAPI+"/me", bearer(s.Token)...); rec.Code != http.StatusOK {
		t.Errorf("the new session does not work: %d", rec.Code)
	}
	var device string
	rawQuery(t, e, fmt.Sprintf("SELECT device_name FROM sessions WHERE user_id = %d ORDER BY rowid DESC LIMIT 1", a.user.ID), &device)
	if device != "Pixel 8" {
		t.Errorf("the session's device name = %q, want the one sent with the code", device)
	}
	// The same challenge cannot be used again, even with another fresh code.
	assertError(t, a.step2(token, "code", a.fresh()), http.StatusUnauthorized, "mfa_challenge_expired")
}

// AC-S4: a wrong code is a 401, no session, and the challenge keeps count.
func TestAWrongCodeIsRefusedAndTheChallengeKeepsCount(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	env := assertError(t, a.step2(token, "code", a.wrong()), http.StatusUnauthorized, "invalid_code")
	if !strings.Contains(env.Error.Message, "clock") {
		t.Errorf("message %q should hint at the phone's clock", env.Error.Message)
	}
	// And the challenge still takes a right code.
	decodeSession(t, a.step2(token, "code", a.code()), http.StatusOK)
}

// AC-S5, with the boundary: the fifth wrong code is the last that is answered;
// the sixth finds the challenge dead, even with the right code.
func TestFiveWrongCodesKillTheChallenge(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	for i := 1; i <= 5; i++ {
		assertError(t, a.step2(token, "code", a.wrong()), http.StatusUnauthorized, "invalid_code")
	}
	env := assertError(t, a.step2(token, "code", a.code()), http.StatusUnauthorized, "mfa_challenge_expired")
	if !strings.Contains(env.Error.Message, "password") {
		t.Errorf("message %q should say to enter the password again", env.Error.Message)
	}
	// A new password step opens a new challenge.
	decodeSession(t, a.step2(a.challenge(), "code", a.code()), http.StatusOK)
}

// AC-S6: expired, used, malformed and unknown challenges all answer alike.
func TestEveryDeadChallengeAnswersTheSame(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()

	expired := a.challenge()
	e.clock.Advance(db.MFAChallengeTTL) // exactly at its expiry second: dead
	used := a.challenge()
	decodeSession(t, a.step2(used, "code", a.code()), http.StatusOK)
	dead := a.challenge()
	for range 5 {
		a.step2(dead, "code", a.wrong())
	}
	good := a.fresh()

	type answer struct {
		code    int
		errCode string
		message string
	}
	var first *answer
	for name, token := range map[string]string{
		"expired":   expired,
		"used":      used,
		"dead":      dead,
		"unknown":   strings.Repeat("A", 43),
		"malformed": "not a token!",
		"long":      strings.Repeat("x", 500),
		"unicode":   "ｔｏｋｅｎ",
	} {
		rec := a.step2(token, "code", good)
		env := assertError(t, rec, http.StatusUnauthorized, "mfa_challenge_expired")
		got := answer{rec.Code, env.Error.Code, env.Error.Message}
		if first == nil {
			first = &got
		} else if got != *first {
			t.Errorf("%s: answer %+v differs from %+v", name, got, *first)
		}
		e.clock.Advance(time.Second) // keep clear of the per-address limit
	}
	// And a valid challenge is still fine afterwards: none of that moved a counter.
	decodeSession(t, a.step2(a.challenge(), "code", good), http.StatusOK)
}

func TestTheCodeStepValidatesItsRequest(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	for name, body := range map[string]string{
		"nothing":              `{}`,
		"no challenge":         jsonBody("code", a.code()),
		"an empty challenge":   jsonBody("mfa_token", "", "code", a.code()),
		"no code":              jsonBody("mfa_token", token),
		"an empty code":        jsonBody("mfa_token", token, "code", ""),
		"an empty backup code": jsonBody("mfa_token", token, "backup_code", ""),
		"both fields":          jsonBody("mfa_token", token, "code", a.code(), "backup_code", a.backups[0]),
		"a numeric code":       fmt.Sprintf(`{"mfa_token":%q,"code":%s}`, token, a.code()),
		"a numeric token":      `{"mfa_token":123,"code":"123456"}`,
		"an over-long code":    jsonBody("mfa_token", token, "code", strings.Repeat("1", 70)),
		"a long device name":   jsonBody("mfa_token", token, "code", a.code(), "device_name", strings.Repeat("d", 101)),
		"not JSON":             `mfa_token=x`,
	} {
		rec := e.postJSON(mfaAPI+"/login/mfa", body, anonymous...)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400 (%s)", name, rec.Code, rec.Body.String())
		}
	}
	// None of that touched the challenge or the counter.
	decodeSession(t, a.step2(token, "code", a.code()), http.StatusOK)
}

// AC-S7: with a wrong password nothing hints that two-step verification exists.
func TestAWrongPasswordLooksTheSameWithAndWithoutTwoStep(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	e.newAccount("carol", "carol-password-1", models.RoleUser)
	with := e.postJSON(mfaAPI+"/login", loginBody(aliceName, "wrong"), anonymous...)
	without := e.postJSON(mfaAPI+"/login", loginBody("carol", "wrong"), anonymous...)
	unknown := e.postJSON(mfaAPI+"/login", loginBody("nobody", "wrong"), anonymous...)
	for _, rec := range []*httptest.ResponseRecorder{with, without, unknown} {
		assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	}
	if with.Body.String() != without.Body.String() || with.Body.String() != unknown.Body.String() {
		t.Errorf("bodies differ: %q %q %q", with.Body.String(), without.Body.String(), unknown.Body.String())
	}
	// A disabled enrolled account is refused like a wrong password too, and gets no challenge.
	if err := e.store.SetUserDisabled(a.user.ID, true, e.clock.Now()); err != nil {
		t.Fatal(err)
	}
	disabled := e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...)
	assertError(t, disabled, http.StatusUnauthorized, "invalid_credentials")
	if strings.Contains(disabled.Body.String(), "mfa_token") {
		t.Errorf("a disabled account got a challenge")
	}
}

// AC-S8: a code that was accepted once is refused again, on every path.
func TestAnAcceptedCodeIsRefusedAgainOnEveryPath(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	code := a.code()
	decodeSession(t, a.step2(a.challenge(), "code", code), http.StatusOK)
	assertError(t, a.step2(a.challenge(), "code", code), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", code)), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", code)), http.StatusUnauthorized, "invalid_code")
	// The next step's code is a new one.
	decodeSession(t, a.step2(a.challenge(), "code", a.fresh()), http.StatusOK)
}

// AC-S9: a backup code signs in once, in either field, however it was typed.
func TestABackupCodeSignsInOnceInEitherField(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()

	decodeSession(t, a.step2(a.challenge(), "backup_code", a.backups[0]), http.StatusOK)
	assertError(t, a.step2(a.challenge(), "backup_code", a.backups[0]), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.step2(a.challenge(), "code", a.backups[0]), http.StatusUnauthorized, "invalid_code")

	typed := strings.ToLower(strings.ReplaceAll(a.backups[1], "-", " "))
	decodeSession(t, a.step2(a.challenge(), "code", typed), http.StatusOK)
	if st := a.status(); st.BackupCodesRemaining != 8 {
		t.Errorf("backup codes remaining = %d, want 8", st.BackupCodesRemaining)
	}
	// A backup_code field takes only backup codes: a six digit code there is a wrong code.
	assertError(t, a.step2(a.challenge(), "backup_code", a.code()), http.StatusUnauthorized, "invalid_code")
}

// AC-B4: two simultaneous sign-ins with one backup code: one session.
func TestOneBackupCodeUsedTwiceAtOnceSignsInOnce(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	tokens := []string{a.challenge(), a.challenge(), a.challenge(), a.challenge()}
	codes := make([]int, len(tokens))
	var wg sync.WaitGroup
	for i, tok := range tokens {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i] = a.step2(tok, "backup_code", a.backups[0]).Code
		}()
	}
	wg.Wait()
	won := 0
	for _, c := range codes {
		if c == http.StatusOK {
			won++
		}
	}
	if won != 1 {
		t.Errorf("%d sign-ins won with one backup code (%v), want 1", won, codes)
	}
}

// AC-S10: the account changes between the password and the code.
func TestAChallengeDiesWhenTheAccountChangesBeforeTheCode(t *testing.T) {
	cases := map[string]func(e *testEnv, a *mfaAccount){
		"disabled": func(e *testEnv, a *mfaAccount) {
			if err := e.store.SetUserDisabled(a.user.ID, true, e.clock.Now()); err != nil {
				t.Fatal(err)
			}
		},
		"deleted": func(e *testEnv, a *mfaAccount) {
			if err := e.store.DeleteUser(a.user.ID); err != nil {
				t.Fatal(err)
			}
		},
		"reset by an admin": func(e *testEnv, a *mfaAccount) {
			if _, err := e.store.ResetMFA(a.user.ID); err != nil {
				t.Fatal(err)
			}
		},
		"disabled by the person": func(e *testEnv, a *mfaAccount) {
			if rec := a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.fresh())); rec.Code != http.StatusNoContent {
				t.Fatalf("disable: %d %s", rec.Code, rec.Body.String())
			}
		},
	}
	for name, change := range cases {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			// An admin exists, so the last-admin rule never gets in the way.
			a := e.newMFAAccount(aliceName)
			a.enroll()
			token := a.challenge()
			change(e, a)
			good := a.fresh()
			assertError(t, a.step2(token, "code", good), http.StatusUnauthorized, "mfa_challenge_expired")
		})
	}
}

// AC-L4: the per-address limit covers the code step.
func TestTheCodeStepIsRateLimitedPerAddress(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	for i := 1; i <= 30; i++ {
		assertError(t, a.step2(fmt.Sprintf("%043d", i), "code", "123456"), http.StatusUnauthorized, "mfa_challenge_expired")
	}
	// The thirty-first is refused whatever it holds, a live challenge and the right code included.
	rec := a.step2(token, "code", a.code())
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
	retryAfter(t, rec)
	e.clock.Advance(61 * time.Second)
	decodeSession(t, a.step2(token, "code", a.fresh()), http.StatusOK)
}

// A sign-in that goes through does not use up the address's slots, as with a password.
func TestASuccessfulCodeStepGivesItsSlotBack(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	good := a.code()
	for i := 1; i <= 29; i++ {
		assertError(t, a.step2(fmt.Sprintf("%043d", i), "code", "123456"), http.StatusUnauthorized, "mfa_challenge_expired")
	}
	decodeSession(t, a.step2(token, "code", good), http.StatusOK) // 30th slot, given back
	assertError(t, a.step2(fmt.Sprintf("%043d", 30), "code", "123456"), http.StatusUnauthorized, "mfa_challenge_expired")
	assertError(t, a.step2(fmt.Sprintf("%043d", 31), "code", "123456"), http.StatusTooManyRequests, "rate_limited")
}

// ---- lockout (AC-L1 to AC-L3, AC-L5) ----

// AC-L1 and AC-L2: ten wrong codes across challenges lock, the right code is
// refused while locked, the lock ends on its own, a success resets it, and
// failing again without one doubles it.
func TestTenWrongCodesLockTheAccountAndTheLockDoubles(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	a.failCodes(db.MFAMaxFailures)

	// The eleventh is locked out, the right code and a backup code alike. The
	// password step still works: the lock is on the codes.
	rec := a.step2(a.challenge(), "code", a.code())
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	if got, want := retryAfter(t, rec), int(db.MFABaseLock/time.Second); got != want {
		t.Errorf("Retry-After = %d, want %d (15 minutes)", got, want)
	}
	assertError(t, a.step2(a.challenge(), "backup_code", a.backups[0]), http.StatusTooManyRequests, "mfa_locked")

	e.clock.Advance(db.MFABaseLock - time.Second)
	rec = a.step2(a.challenge(), "code", a.code())
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	if got := retryAfter(t, rec); got != 1 {
		t.Errorf("Retry-After one second before the end = %d, want 1", got)
	}
	e.clock.Advance(2 * time.Second)
	decodeSession(t, a.step2(a.challenge(), "code", a.code()), http.StatusOK)

	// The success started the length over: ten more wrong codes lock for 15 minutes again.
	a.failCodes(db.MFAMaxFailures)
	rec = a.step2(a.challenge(), "code", a.code())
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	if got := retryAfter(t, rec); got != int(db.MFABaseLock/time.Second) {
		t.Errorf("Retry-After after a success = %d, want the first lock length", got)
	}
	// Without a success in between, the next lock is twice as long.
	e.clock.Advance(db.MFABaseLock + time.Second)
	a.failCodes(db.MFAMaxFailures)
	rec = a.step2(a.challenge(), "code", a.code())
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	if got := retryAfter(t, rec); got != int(2*db.MFABaseLock/time.Second) {
		t.Errorf("Retry-After on the second lock = %d, want 30 minutes", got)
	}
}

// AC-L3: the lock is in the database, so a restart does not end it.
func TestTheLockSurvivesARestart(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	a.failCodes(db.MFAMaxFailures)
	e.restart()
	assertError(t, a.step2(a.challenge(), "code", a.code()), http.StatusTooManyRequests, "mfa_locked")
	e.clock.Advance(db.MFABaseLock + time.Second)
	decodeSession(t, a.step2(a.challenge(), "code", a.fresh()), http.StatusOK)
}

// AC-L5: a stolen session guesses codes through the other routes, and pays into
// the same counter as the sign-in. Guesses are spread over every route.
func TestGuessesThroughEveryRouteShareOneCounterAndLockTogether(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	for i := range 4 {
		assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.wrong())), http.StatusUnauthorized, "invalid_code")
		_ = i
	}
	for range 3 {
		assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	}
	a.failCodes(3)
	// That was ten across three routes: every route is locked, the right code included.
	good := a.code()
	assertError(t, a.step2(a.challenge(), "code", good), http.StatusTooManyRequests, "mfa_locked")
	rec := a.post("/me/mfa/disable", jsonBody("password", a.password, "code", good))
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	retryAfter(t, rec)
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", good)), http.StatusTooManyRequests, "mfa_locked")
	if !a.status().Enabled {
		t.Errorf("a locked account lost its two-step verification")
	}
}

// AC-L5 for enrolment: guesses at the confirmation count and lock too.
func TestConfirmGuessesLockTheAccountToo(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.start()
	for range db.MFAMaxFailures {
		assertError(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	}
	rec := a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code()))
	assertError(t, rec, http.StatusTooManyRequests, "mfa_locked")
	retryAfter(t, rec)
	if a.status().Enabled {
		t.Errorf("the account turned two-step on while locked")
	}
}

// The wrong code that starts a lock is logged with the user id, once, so an
// admin can tell a forgetful user from someone guessing, and the log never
// carries the code.
func TestALockoutIsLoggedWithTheUserIDAndNoCode(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	guesses := a.failCodes(db.MFAMaxFailures)
	a.step2(a.challenge(), "code", a.code()) // refused while locked: not a second lockout
	var found []map[string]any
	for _, entry := range e.logs.entries(t) {
		if msg := fmt.Sprint(entry["msg"]); strings.Contains(msg, "locked") && strings.Contains(msg, "two-step") {
			found = append(found, entry)
		}
	}
	if len(found) != 1 {
		t.Fatalf("%d lockout log lines, want 1:\n%s", len(found), e.logs.String())
	}
	if got := fmt.Sprint(found[0]["user_id"]); got != strconv.FormatInt(a.user.ID, 10) {
		t.Errorf("lockout line has user_id %q, want %d: %v", got, a.user.ID, found[0])
	}
	if found[0]["level"] != "WARN" {
		t.Errorf("lockout logged at %v, want WARN", found[0]["level"])
	}
	for _, g := range guesses {
		if logContainsCode(e.logs.String(), g) {
			t.Errorf("the log contains a guessed code")
		}
	}
}

// ---- disable (AC-D1, AC-D2, AC-D4) ----

func TestDisableTurnsItOffDeletesItAndEndsOtherSessions(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	phone := decodeSession(t, a.step2(a.challenge(), "code", a.code()), http.StatusOK)
	oldSecret := a.secret

	rec := a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.fresh()))
	if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 {
		t.Fatalf("disable: %d %q, want 204 and no body", rec.Code, rec.Body.String())
	}
	if rec := e.get(mfaAPI+"/me", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Errorf("the session that disabled was ended: %d", rec.Code)
	}
	assertError(t, e.get(mfaAPI+"/me", bearer(phone.Token)...), http.StatusUnauthorized, "session_expired")
	if st := a.status(); st.Enabled || st.BackupCodesRemaining != 0 {
		t.Errorf("status after disable = %+v", st)
	}
	// Sign-in is password only again.
	if s := e.login(aliceName, mfaPW); s.User.MFAEnabled {
		t.Errorf("mfa_enabled still true")
	}
	// AC-D4: enrolling again gives a fresh secret, never the old one.
	a.enroll()
	if string(a.secret) == string(oldSecret) {
		t.Errorf("the old secret was issued again")
	}
	assertError(t, a.step2(a.challenge(), "code", totp.CodeAt(oldSecret, e.clock.Now())), http.StatusUnauthorized, "invalid_code")
}

func TestDisableWithABackupCode(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	if rec := a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.backups[3])); rec.Code != http.StatusNoContent {
		t.Fatalf("disable with a backup code: %d %s", rec.Code, rec.Body.String())
	}
	if a.status().Enabled {
		t.Errorf("still enabled")
	}
}

// AC-D2: a wrong password or a wrong code changes nothing. A wrong password
// does not touch the code counter, and a wrong code counts.
func TestDisableNeedsThePasswordAndACode(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", "wrong", "code", a.code())), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	for name, body := range map[string]string{
		"no password": jsonBody("code", a.code()),
		"no code":     jsonBody("password", a.password),
		"nothing":     `{}`,
		"a number":    fmt.Sprintf(`{"password":%q,"code":%s}`, a.password, a.code()),
		"too long":    jsonBody("password", a.password, "code", strings.Repeat("1", 100)),
	} {
		if rec := a.post("/me/mfa/disable", body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400", name, rec.Code)
		}
	}
	if !a.status().Enabled || a.status().BackupCodesRemaining != 10 {
		t.Errorf("a refused disable changed something: %+v", a.status())
	}
	// One wrong code was counted; four wrong passwords were not, so eight more wrong codes do not lock.
	for range 4 {
		assertError(t, a.post("/me/mfa/disable", jsonBody("password", "wrong", "code", a.code())), http.StatusUnauthorized, "invalid_credentials")
	}
	a.failCodes(8)
	decodeSession(t, a.step2(a.challenge(), "code", a.code()), http.StatusOK)
}

func TestDisableWhenNotEnabledIsAConflict(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.secret = []byte("12345678901234567890")
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", "123456")), http.StatusConflict, "mfa_not_enabled")
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", "123456")), http.StatusConflict, "mfa_not_enabled")
}

// ---- regenerate (AC-B1, AC-B2) ----

func TestRegeneratingReplacesTheBackupCodes(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	old := a.backups
	decodeSession(t, a.step2(a.challenge(), "backup_code", old[0]), http.StatusOK) // one used: 9 left
	rec := a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", a.fresh()))
	if rec.Code != http.StatusOK {
		t.Fatalf("regenerate: %d %s", rec.Code, rec.Body.String())
	}
	noStore(t, rec, "regenerate")
	fresh := dec[backupReply](t, rec).BackupCodes
	if len(fresh) != 10 {
		t.Fatalf("%d codes, want 10", len(fresh))
	}
	for _, c := range fresh {
		for _, o := range old {
			if c == o {
				t.Errorf("a new code equals an old one")
			}
		}
	}
	if st := a.status(); st.BackupCodesRemaining != 10 || !st.Enabled {
		t.Errorf("status = %+v, want 10 remaining", st)
	}
	// Every old code is dead, the new ones work.
	assertError(t, a.step2(a.challenge(), "backup_code", old[1]), http.StatusUnauthorized, "invalid_code")
	decodeSession(t, a.step2(a.challenge(), "backup_code", fresh[0]), http.StatusOK)
	// The session that regenerated is not ended by it.
	if rec := e.get(mfaAPI+"/me", bearer(a.token)...); rec.Code != http.StatusOK {
		t.Errorf("regenerating ended the session: %d", rec.Code)
	}
}

func TestRegeneratingWithABackupCodeUsesItUp(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	rec := a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", a.backups[2]))
	if rec.Code != http.StatusOK {
		t.Fatalf("regenerate with a backup code: %d %s", rec.Code, rec.Body.String())
	}
	if st := a.status(); st.BackupCodesRemaining != 10 {
		t.Errorf("remaining = %d, want 10 new ones", st.BackupCodesRemaining)
	}
}

func TestAFailedRegenerationKeepsTheOldCodes(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", "wrong", "code", a.code())), http.StatusUnauthorized, "invalid_credentials")
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", a.wrong())), http.StatusUnauthorized, "invalid_code")
	assertError(t, a.post("/me/mfa/backup-codes", `{}`), http.StatusBadRequest, "bad_request")
	decodeSession(t, a.step2(a.challenge(), "backup_code", a.backups[0]), http.StatusOK)
}

// ---- fail closed (AC-O2, R4) ----

// An enrolled account never gets in without its second step because the key is
// not there: no key provider means 503 at the password step, not a session and
// not a challenge nobody can answer.
func TestAnEnrolledAccountCannotSignInWithoutAKeyProvider(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	good := a.code()

	opts := e.opts
	opts.MFAKeys = nil
	e.handler = NewRouter(opts)
	rec := e.postJSON(mfaAPI+"/login", loginBody(aliceName, mfaPW), anonymous...)
	assertError(t, rec, http.StatusServiceUnavailable, "mfa_unavailable")
	if strings.Contains(rec.Body.String(), `"token"`) || strings.Contains(rec.Body.String(), "mfa_token") {
		t.Errorf("a token was issued without a key: %s", rec.Body.String())
	}
	assertError(t, a.step2(token, "code", good), http.StatusServiceUnavailable, "mfa_unavailable")
	assertError(t, a.post("/me/mfa/disable", jsonBody("password", a.password, "code", good)), http.StatusServiceUnavailable, "mfa_unavailable")
	assertError(t, a.post("/me/mfa/backup-codes", jsonBody("password", a.password, "code", good)), http.StatusServiceUnavailable, "mfa_unavailable")
	// Accounts without two-step verification are not affected by the missing key.
	e.newAccount("carol", "carol-password-1", models.RoleUser)
	if rec := e.postJSON(mfaAPI+"/login", loginBody("carol", "carol-password-1"), anonymous...); rec.Code != http.StatusOK {
		t.Errorf("an account without two-step could not sign in: %d", rec.Code)
	}
}

// A secret that was sealed with a key this server does not have cannot be
// opened: the code step is 503, no session, and it is not counted as a wrong code.
func TestASecretThatCannotBeOpenedFailsClosedAndIsNotCounted(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	token := a.challenge()
	good := a.code()

	other, err := mfa.NewKeys(mfa.KeysOptions{Supplied: strings.Repeat("c3", 32), Dir: t.TempDir(), Logger: e.logger})
	if err != nil {
		t.Fatal(err)
	}
	opts := e.opts
	opts.MFAKeys = other
	e.handler = NewRouter(opts)
	for range 12 {
		assertError(t, a.step2(token, "code", good), http.StatusServiceUnavailable, "mfa_unavailable")
		e.clock.Advance(3 * time.Second)
	}
	// Back with the right key: nothing was counted, the account is not locked.
	e.handler = NewRouter(e.opts)
	decodeSession(t, a.step2(token, "code", a.code()), http.StatusOK)
}

// ---- users carry mfa_enabled ----

func TestUserJSONCarriesMFAEnabledEverywhere(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	check := func(want bool) {
		t.Helper()
		if me := dec[models.User](t, e.get(mfaAPI+"/me", bearer(a.token)...)); me.MFAEnabled != want {
			t.Errorf("/me mfa_enabled = %v, want %v", me.MFAEnabled, want)
		}
		var users []struct {
			Username   string `json:"username"`
			MFAEnabled bool   `json:"mfa_enabled"`
		}
		if err := json.Unmarshal(e.get("/users").Body.Bytes(), &users); err != nil {
			t.Fatal(err)
		}
		for _, u := range users {
			if want2 := u.Username == aliceName && want; u.MFAEnabled != want2 {
				t.Errorf("GET /users: %s mfa_enabled = %v, want %v", u.Username, u.MFAEnabled, want2)
			}
		}
	}
	check(false)
	a.start()
	check(false) // not until confirmed
	assertOK(t, a.post("/me/mfa/enroll/confirm", jsonBody("code", a.code())))
	check(true)
}

func assertOK(t *testing.T, rec *httptest.ResponseRecorder) {
	t.Helper()
	if rec.Code < 200 || rec.Code > 299 {
		t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
	}
}

// ---- nothing secret is stored plain or logged (AC-O3, AC-B3) ----

// logContainsCode reports whether a six digit code stands on its own in the
// log. A run of digits inside a longer number, such as the fraction of a
// timestamp, is not the code.
func logContainsCode(out, code string) bool {
	for i := 0; i+len(code) <= len(out); i++ {
		if out[i:i+len(code)] != code {
			continue
		}
		before := i == 0 || out[i-1] < '0' || out[i-1] > '9'
		after := i+len(code) == len(out) || out[i+len(code)] < '0' || out[i+len(code)] > '9'
		if before && after {
			return true
		}
	}
	return false
}

// fileBytes reads the database and its write-ahead log.
func fileBytes(t *testing.T, e *testEnv) []byte {
	t.Helper()
	var all []byte
	for _, suffix := range []string{"", "-wal"} {
		b, err := os.ReadFile(e.dbPath + suffix)
		if err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		all = append(all, b...)
	}
	return all
}

func assertNotInDatabase(t *testing.T, e *testEnv, needles ...string) {
	t.Helper()
	data := fileBytes(t, e)
	for _, n := range needles {
		if n != "" && bytes.Contains(data, []byte(n)) {
			t.Errorf("the database file contains %q", n)
		}
	}
}

// secrets that must never reach a log line, with the names to report.
func mfaSecretsOf(t *testing.T, e *testEnv, a *mfaAccount, extra map[string]string) map[string]string {
	t.Helper()
	m := map[string]string{
		"authenticator secret (base32)": totp.EncodeSecret(a.secret),
		"authenticator secret (raw)":    string(a.secret),
		"authenticator secret (hex)":    hex.EncodeToString(a.secret),
		"otpauth link":                  "otpauth://",
		"link label":                    "otpauth",
	}
	for i, b := range a.backups {
		m[fmt.Sprintf("backup code %d", i)] = b
		m[fmt.Sprintf("backup code %d without dashes", i)] = strings.ReplaceAll(b, "-", "")
	}
	if keyFile, err := os.ReadFile(e.opts.MFAKeys.Path()); err == nil {
		k := strings.TrimSpace(string(keyFile))
		m["key (as stored)"] = k
		if raw, err := base64.StdEncoding.DecodeString(k); err == nil {
			m["key (hex)"] = hex.EncodeToString(raw)
		}
	}
	for k, v := range extra {
		m[k] = v
	}
	return m
}

func TestNoMFASecretIsInAnyLogLineOrStoredInThePlain(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	start := a.start()
	extra := map[string]string{"enrolment link": start.URI, "password": mfaPW}
	var codes []string
	remember := func(c string) string { codes = append(codes, c); return c }

	// Enrol, with a wrong code and then the right one.
	remember(a.wrong())
	a.post("/me/mfa/enroll/confirm", jsonBody("code", codes[0]))
	conf := a.post("/me/mfa/enroll/confirm", jsonBody("code", remember(a.code())))
	a.backups = dec[backupReply](t, conf).BackupCodes
	e.clock.Advance(30 * time.Second)

	// Sign in with a code, with a backup code, with a wrong code and with a dead challenge.
	token := a.challenge()
	extra["challenge token"] = token
	a.step2(token, "code", remember(a.wrong()))
	a.step2(token, "code", remember(a.code()))
	t2 := a.challenge()
	extra["second challenge token"] = t2
	a.step2(t2, "backup_code", a.backups[0])
	a.step2("made-up-challenge-token-value", "code", "123456")
	// Step-up routes, a regeneration, and finally a lockout and a disable.
	regen := a.post("/me/mfa/backup-codes", jsonBody("password", mfaPW, "code", remember(a.fresh())))
	newCodes := dec[backupReply](t, regen).BackupCodes
	for i, c := range newCodes {
		extra[fmt.Sprintf("regenerated backup code %d", i)] = c
	}
	a.failCodes(db.MFAMaxFailures)
	e.clock.Advance(db.MFABaseLock + time.Second)
	a.post("/me/mfa/disable", jsonBody("password", mfaPW, "code", remember(a.fresh())))

	out := e.logs.String()
	if len(out) == 0 {
		t.Fatal("nothing was logged at all")
	}
	secrets := mfaSecretsOf(t, e, a, extra)
	for name, secret := range secrets {
		if secret != "" && strings.Contains(out, secret) {
			t.Errorf("the log contains the %s", name)
		}
	}
	for i, c := range codes {
		if logContainsCode(out, c) {
			t.Errorf("the log contains a code that was sent (%d)", i)
		}
	}
	// In the database file: no plain secret, no plain backup code, no key.
	var plain []string
	for name, s := range secrets {
		if strings.HasPrefix(name, "authenticator secret") || strings.Contains(name, "backup code") || strings.HasPrefix(name, "key") {
			plain = append(plain, s)
		}
	}
	assertNotInDatabase(t, e, plain...)
}

// While two-step verification is on, the file holds the sealed secret and only hashes.
func TestTheDatabaseHoldsOnlySealedSecretsAndHashedBackupCodes(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	secrets := mfaSecretsOf(t, e, a, nil)
	var plain []string
	for name, s := range secrets {
		if strings.HasPrefix(name, "authenticator secret") || strings.Contains(name, "backup code") || strings.HasPrefix(name, "key") {
			plain = append(plain, s)
		}
	}
	assertNotInDatabase(t, e, plain...)
	var n int
	rawQuery(t, e, "SELECT COUNT(*) FROM mfa_backup_codes WHERE length(code_hash) = 32", &n)
	if n != 10 {
		t.Errorf("%d backup code rows with a 32 byte hash, want 10", n)
	}
	var enc []byte
	rawQuery(t, e, "SELECT secret_enc FROM user_mfa", &enc)
	if bytes.Contains(enc, a.secret) || len(enc) < 12+totp.SecretBytes {
		t.Errorf("secret_enc (%d bytes) does not look sealed", len(enc))
	}
}

// ---- routes ----

// The new routes exist under /api/v1 only, need a session (except the code
// step, which is public like the password step), and the code step is not in the
// unprefixed tree.
func TestTheMFARoutesAreRegisteredUnderV1Only(t *testing.T) {
	e := newEnv(t)
	have := map[string]bool{}
	for _, r := range e.handler.routes {
		have[r] = true
	}
	for _, r := range []string{
		"POST " + apiV1 + "/login/mfa",
		"GET " + apiV1 + "/me/mfa",
		"POST " + apiV1 + "/me/mfa/enroll",
		"POST " + apiV1 + "/me/mfa/enroll/confirm",
		"POST " + apiV1 + "/me/mfa/backup-codes",
		"POST " + apiV1 + "/me/mfa/disable",
	} {
		if !have[r] {
			t.Errorf("route %q is not registered", r)
		}
		if bare := strings.Replace(r, apiV1, "", 1); have[bare] {
			t.Errorf("route %q is registered without the %s prefix too", bare, apiV1)
		}
	}
	// The public one answers without a token; the others do not.
	rec := e.postJSON(mfaAPI+"/login/mfa", `{}`, anonymous...)
	assertError(t, rec, http.StatusBadRequest, "bad_request")
	for _, r := range []string{"/me/mfa/enroll", "/me/mfa/enroll/confirm", "/me/mfa/backup-codes", "/me/mfa/disable"} {
		assertError(t, e.postJSON(mfaAPI+r, `{}`, anonymous...), http.StatusUnauthorized, "unauthorized")
	}
	assertError(t, e.get(mfaAPI+"/me/mfa", anonymous...), http.StatusUnauthorized, "unauthorized")
}

// A session cannot be the challenge and the challenge cannot be a session: a
// session token in mfa_token is a dead challenge, and the reverse.
func TestSessionsAndChallengesAreNotInterchangeable(t *testing.T) {
	e := newEnv(t)
	a := e.newMFAAccount(aliceName)
	a.enroll()
	assertError(t, a.step2(a.token, "code", a.code()), http.StatusUnauthorized, "mfa_challenge_expired")
	token := a.challenge()
	assertError(t, e.get(mfaAPI+"/me", bearer(token)...), http.StatusUnauthorized, "session_expired")
}
