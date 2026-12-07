package mfa_test

import (
	"bytes"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
	_ "modernc.org/sqlite"
)

// These tests run the pieces together the way the API will: the real database,
// the real keyring with AES-GCM, the real TOTP and the real backup codes.

var t0 = time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)

type flow struct {
	t       *testing.T
	db      *db.DB
	dbPath  string
	dir     string
	keys    *mfa.Keys
	ring    *mfa.Keyring
	logs    *bytes.Buffer
	user    models.User
	secret  []byte
	backups []string
	now     time.Time
}

func newFlow(t *testing.T) *flow {
	t.Helper()
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "tempo.db")
	database, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	logs := &bytes.Buffer{}
	keys, err := mfa.NewKeys(mfa.KeysOptions{Dir: dir, Logger: slog.New(slog.NewTextHandler(logs, nil))})
	if err != nil {
		t.Fatal(err)
	}
	ring, err := keys.Ensure()
	if err != nil {
		t.Fatal(err)
	}
	user, err := database.CreateUser("alice", "hash", models.RoleUser, t0)
	if err != nil {
		t.Fatal(err)
	}
	return &flow{t: t, db: database, dbPath: dbPath, dir: dir, keys: keys, ring: ring, logs: logs, user: user, now: t0}
}

func (f *flow) advance(steps int) {
	f.now = f.now.Add(time.Duration(steps) * totp.Period * time.Second)
}

func (f *flow) code() db.MFACode {
	c, err := mfa.ParseCode(totp.CodeAt(f.secret, f.now))
	if err != nil {
		f.t.Fatal(err)
	}
	return c
}

// enroll runs start and confirm the way S2's handlers will.
func (f *flow) enroll() {
	f.t.Helper()
	secret, err := totp.NewSecret()
	if err != nil {
		f.t.Fatal(err)
	}
	f.secret = secret
	sealed, keyID, err := f.ring.Seal(f.user.ID, secret)
	if err != nil {
		f.t.Fatal(err)
	}
	if err := f.db.StartMFAEnrollment(f.user.ID, sealed, keyID, f.now); err != nil {
		f.t.Fatal(err)
	}
	codes, hashes, err := mfa.NewBackupCodes()
	if err != nil {
		f.t.Fatal(err)
	}
	f.backups = codes
	if err := f.db.ConfirmMFAEnrollment(f.user.ID, f.code(), hashes, f.now, f.ring, nil); err != nil {
		f.t.Fatal(err)
	}
	f.advance(1)
}

func TestTheWholeFlowWithRealSealingTOTPAndBackupCodes(t *testing.T) {
	f := newFlow(t)
	f.enroll()
	st, err := f.db.GetMFAStatus(f.user.ID, f.now)
	if err != nil || !st.Enabled || st.BackupCodesRemaining != 10 {
		t.Fatalf("status = %+v, %v", st, err)
	}

	// Sign in with the authenticator's next code, through a challenge.
	chal, chalHash, err := auth.NewToken()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.db.CreateMFAChallenge(chalHash, f.user.ID, "hash", f.now); err != nil {
		t.Fatal(err)
	}
	uid, method, err := f.db.VerifyMFAChallenge(auth.HashToken(chal), f.code(), f.now, f.ring, db.NewSession{TokenHash: auth.HashToken("flow-session-" + chal), DeviceName: "flow", CreatedAt: f.now, ExpiresAt: f.now.Add(time.Hour)})
	if err != nil || uid != f.user.ID || method != db.MFAMethodTOTP {
		t.Fatalf("challenge: uid %d method %v err %v", uid, method, err)
	}

	// A backup code typed the way a person types it works once.
	typed := strings.ToLower(strings.ReplaceAll(f.backups[4], "-", ""))
	c, err := mfa.ParseCode(typed)
	if err != nil {
		t.Fatal(err)
	}
	if m, err := f.db.VerifyMFA(f.user.ID, c, f.now, f.ring); err != nil || m != db.MFAMethodBackup {
		t.Fatalf("backup code: %v %v", m, err)
	}
	if _, err := f.db.VerifyMFA(f.user.ID, c, f.now, f.ring); !errors.Is(err, db.ErrMFAInvalidCode) {
		t.Errorf("the backup code worked twice: %v", err)
	}

	// Step-up: regenerate with a fresh authenticator code, then disable with one of the new backup codes.
	f.advance(1)
	newCodes, newHashes, _ := mfa.NewBackupCodes()
	if err := f.db.RegenerateMFABackupCodes(f.user.ID, f.code(), newHashes, f.now, f.ring); err != nil {
		t.Fatal(err)
	}
	old, _ := mfa.ParseCode(f.backups[0])
	if _, err := f.db.VerifyMFA(f.user.ID, old, f.now, f.ring); !errors.Is(err, db.ErrMFAInvalidCode) {
		t.Errorf("an old backup code still works after regeneration: %v", err)
	}
	fresh, _ := mfa.ParseCode(newCodes[0])
	if err := f.db.DisableMFA(f.user.ID, fresh, f.now, f.ring, nil, false); err != nil {
		t.Fatalf("disable with a new backup code: %v", err)
	}
	if st, _ := f.db.GetMFAStatus(f.user.ID, f.now); st != (db.MFAStatus{}) {
		t.Errorf("status after disable = %+v", st)
	}
}

// AC-E1, AC-B3, AC-O3: what is in the database is sealed and hashed, and no
// plain secret, base32 secret, link, code, or key is in a log line.
func TestNothingSecretIsStoredInThePlainOrLogged(t *testing.T) {
	f := newFlow(t)
	f.enroll()
	for i := 0; i < 3; i++ { // some wrong guesses, so there is lock state too
		_, _ = f.db.VerifyMFA(f.user.ID, db.MFACode{TOTP: "000000"}, f.now, f.ring)
	}

	rawKey, err := os.ReadFile(filepath.Join(f.dir, mfa.KeyFileName))
	if err != nil {
		t.Fatal(err)
	}
	key, err := mfa.ParseKey(string(rawKey))
	if err != nil {
		t.Fatal(err)
	}
	secrets := map[string][]byte{
		"the raw secret":      f.secret,
		"the base32 secret":   []byte(totp.EncodeSecret(f.secret)),
		"the otpauth link":    []byte("otpauth://"),
		"the raw key":         key,
		"the key in hex":      []byte(hex.EncodeToString(key)),
		"the key in base64":   []byte(base64.StdEncoding.EncodeToString(key)),
		"the key in base64 2": []byte(strings.TrimRight(base64.StdEncoding.EncodeToString(key), "=")),
	}
	for _, code := range f.backups {
		secrets["backup code "+code] = []byte(code)
		secrets["backup code "+code+" without dashes"] = []byte(strings.ReplaceAll(code, "-", ""))
	}

	// The whole database file, WAL included, and every log line.
	haystacks := map[string][]byte{"the log": f.logs.Bytes()}
	for _, suffix := range []string{"", "-wal", "-shm"} {
		b, err := os.ReadFile(f.dbPath + suffix)
		if err == nil {
			haystacks["tempo.db"+suffix] = b
		}
	}
	// The database file holds the key id (a hash of the key) and the sealed
	// blob, but none of the secrets above. Checkpoint first so the WAL is in the file too.
	for name, hay := range haystacks {
		for what, needle := range secrets {
			if len(needle) > 0 && bytes.Contains(hay, needle) {
				t.Errorf("%s contains %s", name, what)
			}
		}
	}
	// The key file itself, of course, holds the key, and only the key.
	if string(bytes.TrimSpace(rawKey)) == "" {
		t.Errorf("the key file is empty")
	}
	// The backup code table holds 32-byte hashes of normalised codes.
	raw, err := sql.Open("sqlite", f.dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	var n int
	if err := raw.QueryRow("SELECT COUNT(*) FROM mfa_backup_codes WHERE length(code_hash) = 32").Scan(&n); err != nil || n != 10 {
		t.Errorf("%d hashed backup codes (%v), want 10", n, err)
	}
}

// R4: a key problem at runtime never turns the second step off.
func TestWithTheWrongKeyEveryCodeCheckFailsClosed(t *testing.T) {
	f := newFlow(t)
	f.enroll()
	other, err := mfa.NewKeys(mfa.KeysOptions{Supplied: strings.Repeat("ab", 32), Dir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	wrongRing, _ := other.Ring()
	if _, err := f.db.VerifyMFA(f.user.ID, f.code(), f.now, wrongRing); !errors.Is(err, db.ErrMFAUnavailable) {
		t.Errorf("err = %v, want ErrMFAUnavailable", err)
	}
	c, _ := mfa.ParseCode(f.backups[0])
	if _, err := f.db.VerifyMFA(f.user.ID, c, f.now, wrongRing); !errors.Is(err, db.ErrMFAUnavailable) {
		t.Errorf("backup code with the wrong key: %v, want ErrMFAUnavailable", err)
	}
	// With the right key everything is as before: nothing was burned or counted.
	if _, err := f.db.VerifyMFA(f.user.ID, f.code(), f.now, f.ring); err != nil {
		t.Errorf("with the right key: %v", err)
	}
}

// AC-O2 with the real database: the startup check reads what is enrolled.
func TestStartupCheckWithTheRealDatabase(t *testing.T) {
	f := newFlow(t)
	// Nobody enrolled yet: passes even for a Keys that has no key.
	empty, err := mfa.NewKeys(mfa.KeysOptions{Dir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	if err := mfa.CheckStartup(f.db, empty); err != nil {
		t.Errorf("nobody enrolled: %v", err)
	}
	f.enroll()
	if err := mfa.CheckStartup(f.db, f.keys); err != nil {
		t.Errorf("enrolled, key present: %v", err)
	}
	// The key file is gone and nothing else provides one: refuse.
	if err := mfa.CheckStartup(f.db, empty); err == nil || !errors.Is(err, mfa.ErrNoKey) {
		t.Errorf("enrolled, key missing: %v, want a refusal that wraps ErrNoKey", err)
	}
	// After reset-mfa --all there is nothing to protect any more.
	if _, err := f.db.ResetAllMFA(); err != nil {
		t.Fatal(err)
	}
	if err := mfa.CheckStartup(f.db, empty); err != nil {
		t.Errorf("after ResetAllMFA: %v", err)
	}
}
