package db

import (
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// The limits of two-step verification. They live here, next to the code that
// applies them, so there is one place to read them.
const (
	// MFAEnrollmentTTL is how long an issued secret waits to be confirmed.
	MFAEnrollmentTTL = 15 * time.Minute
	// MFAMaxFailures is how many wrong codes in a row, across every way of
	// checking one, lock the account.
	MFAMaxFailures = 10
	// MFABaseLock is the first lock. Each further lock without a success in
	// between doubles it, up to MFAMaxLock.
	MFABaseLock = 15 * time.Minute
	MFAMaxLock  = 24 * time.Hour
	// MFAChallengeTTL is how long a sign-in that has passed the password waits
	// for its code.
	MFAChallengeTTL = 5 * time.Minute
	// MFAChallengeAttempts is how many wrong codes one challenge takes before it
	// is dead: the fifth wrong code is the last one it answers.
	MFAChallengeAttempts = 5
	// MFAMaxChallenges is how many live challenges one account may have. A new
	// one beyond that replaces the oldest.
	MFAMaxChallenges = 5
)

var (
	// ErrMFAAlreadyEnabled is returned when enrolment is started or confirmed
	// for an account that already has two-step verification on.
	ErrMFAAlreadyEnabled = errors.New("two-step verification is already on")
	// ErrMFANotEnabled is returned by a code check, a disable or a regeneration
	// for an account that does not have it on.
	ErrMFANotEnabled = errors.New("two-step verification is not on")
	// ErrMFANoPending is returned by a confirmation when no enrolment was started.
	ErrMFANoPending = errors.New("no two-step enrolment is waiting to be confirmed")
	// ErrMFAEnrollmentExpired is returned by a confirmation made after
	// MFAEnrollmentTTL. The person has to start again.
	ErrMFAEnrollmentExpired = errors.New("the two-step enrolment expired")
	// ErrMFAInvalidCode is returned for a wrong, replayed or malformed code. It
	// has been counted toward the lock.
	ErrMFAInvalidCode = errors.New("the code is not valid")
	// ErrMFALocked is returned, as a *MFALockedError that says until when, for an
	// account locked by too many wrong codes. The code is not even looked at.
	ErrMFALocked = errors.New("too many wrong codes: two-step verification is locked")
	// ErrMFAChallengeInvalid is returned for a challenge that is unknown,
	// expired, used up, dead from wrong codes, or whose account has changed
	// since. All of them look the same on purpose.
	ErrMFAChallengeInvalid = errors.New("the sign-in challenge is not valid")
	// ErrMFAClockBehind accompanies ErrMFAInvalidCode when the server's clock is
	// behind the newest code step it ever accepted for the account, as after the
	// clock was stepped back. No code can match then, so the attempt is refused
	// without being counted: a server clock that is wrong must not lock the
	// person out. The caller can log it as a hint to check the server's time.
	ErrMFAClockBehind = errors.New("the server clock is behind the newest accepted code")
	// ErrMFARequiredByPolicy is returned by DisableMFA, when it is asked to
	// refuse admins, for an account that is an admin. Nothing was counted, spent
	// or changed.
	ErrMFARequiredByPolicy = errors.New("two-step verification is required for administrators")
	// ErrActorGone is returned by ResetMFAAs when the acting session is not a
	// live session of the acting account any more: it ended, it expired, the
	// account was disabled or deleted, or the session is someone else's.
	ErrActorGone = errors.New("the acting session is no longer a live session of the acting account")
	// ErrActorIsTarget is returned by ResetMFAAs when an administrator asks to
	// reset their own two-step verification. Turning it off asks for a code and a
	// reset does not, so that is not a way to get around the code. Nothing was
	// changed.
	ErrActorIsTarget = errors.New("an administrator cannot reset their own two-step verification")
	// ErrActorNotAdmin is returned by ResetMFAAs when the acting account is not an
	// admin at the moment of the reset.
	ErrActorNotAdmin = errors.New("the acting account is no longer an administrator")
	// ErrActorMustEnroll is returned by ResetMFAAs, when the actor needs two-step
	// verification, for an admin who does not have it on at the moment of the
	// reset: under the policy such an admin may enrol and nothing else.
	ErrActorMustEnroll = errors.New("the acting administrator has not set up two-step verification")
	// ErrMFAUnavailable is returned when the authenticator secret cannot be
	// opened (the key is missing or wrong, or the row was altered). Nothing is
	// accepted then: a key problem never turns the second step off.
	ErrMFAUnavailable = errors.New("two-step verification is unavailable: the secret cannot be opened")
)

// MFALockedError is the error of a locked account. errors.Is(err, ErrMFALocked)
// matches it.
type MFALockedError struct{ Until time.Time }

func (e *MFALockedError) Error() string {
	return fmt.Sprintf("%s until %s", ErrMFALocked, e.Until.UTC().Format(time.RFC3339))
}

func (e *MFALockedError) Is(target error) bool { return target == ErrMFALocked }

// MFALockoutError is what the wrong code that starts a lock returns. It is a
// wrong code (errors.Is(err, ErrMFAInvalidCode)), answered as one, and it also
// says whose account is now locked and until when, so that the caller can log
// the lockout. Codes that are refused because the account is already locked get
// a *MFALockedError instead.
type MFALockoutError struct {
	UserID int64
	Until  time.Time
}

func (e *MFALockoutError) Error() string {
	return fmt.Sprintf("%s, and the account is now locked until %s", ErrMFAInvalidCode, e.Until.UTC().Format(time.RFC3339))
}

func (e *MFALockoutError) Is(target error) bool { return target == ErrMFAInvalidCode }

// MFAMethod says which kind of code was accepted.
type MFAMethod int

const (
	MFAMethodTOTP MFAMethod = iota + 1
	MFAMethodBackup
)

// MFACode is a code to check, already cleaned up by the caller. Exactly one
// field is set for a real attempt. A value with neither or both is what a
// malformed submission becomes: it matches nothing, and it counts as a wrong code.
type MFACode struct {
	// TOTP is exactly six ASCII digits.
	TOTP string
	// BackupHash is the SHA-256 of a normalised backup code (auth.HashCode).
	BackupHash []byte
}

// MFAOpener opens a sealed authenticator secret. The store never holds the key,
// so it asks one that does. userID and keyID are bound into the seal.
type MFAOpener interface {
	Open(userID int64, keyID string, sealed []byte) ([]byte, error)
}

// MFAStatus is what may be shown about an account's two-step verification. It
// never carries a secret, a code or a link.
type MFAStatus struct {
	Enabled   bool
	EnabledAt time.Time
	// Pending is true while an enrolment has been started, has not expired and
	// has not been confirmed.
	Pending          bool
	PendingExpiresAt time.Time
	// BackupCodesRemaining counts the codes not used yet.
	BackupCodesRemaining int
	// LockedUntil is set while the account is locked.
	LockedUntil time.Time
}

type mfaRow struct {
	secretEnc   []byte
	keyID       string
	createdAt   int64
	confirmedAt sql.NullInt64
	lastStep    int64
	failures    int
	lockLevel   int
	lockedUntil int64
}

func loadMFARow(tx *sql.Tx, userID int64) (mfaRow, error) {
	var r mfaRow
	err := tx.QueryRow(`
		SELECT secret_enc, key_id, created_at, confirmed_at, last_step, failures, lock_level, locked_until
		FROM user_mfa WHERE user_id = ?`, userID).
		Scan(&r.secretEnc, &r.keyID, &r.createdAt, &r.confirmedAt, &r.lastStep, &r.failures, &r.lockLevel, &r.lockedUntil)
	return r, err
}

// loadEnrolled returns the row of an account that has two-step verification on,
// or ErrMFANotEnabled.
func loadEnrolled(tx *sql.Tx, userID int64) (mfaRow, error) {
	row, err := loadMFARow(tx, userID)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return mfaRow{}, ErrMFANotEnabled
	case err != nil:
		return mfaRow{}, err
	case !row.confirmedAt.Valid:
		return mfaRow{}, ErrMFANotEnabled
	}
	return row, nil
}

// verdict is the result of one code check, as data, so that the changes it made
// (a counted failure above all) are committed even though the caller reports an
// error. Returning an error from inside the transaction would roll them back.
type verdict struct {
	ok     bool
	method MFAMethod
	locked bool
	until  time.Time
	// lockStarted is set on the wrong code that starts a lock, with until the end
	// of it. The code itself is still answered as a wrong one.
	lockStarted bool
	// clockBehind is set when a TOTP code was refused, uncounted, because the
	// server's clock is behind the newest accepted step.
	clockBehind bool
}

// err turns a verdict into the error the caller returns once the transaction
// has committed. userID is the account the code was checked for.
func (v verdict) err(userID int64) error {
	switch {
	case v.ok:
		return nil
	case v.locked:
		return &MFALockedError{Until: v.until}
	case v.lockStarted:
		return &MFALockoutError{UserID: userID, Until: v.until}
	case v.clockBehind:
		return fmt.Errorf("%w: %w", ErrMFAInvalidCode, ErrMFAClockBehind)
	}
	return ErrMFAInvalidCode
}

// lockDuration is how long the lock lasts after level earlier locks without a
// success in between: 15 minutes, 30, 1 hour, 2, and so on up to 24 hours.
func lockDuration(level int) time.Duration {
	d := MFABaseLock
	for i := 0; i < level && d < MFAMaxLock; i++ {
		d *= 2
	}
	return min(d, MFAMaxLock)
}

// verifyMFACode is the only place a code is checked. Enrolment, sign-in,
// disabling and backup code regeneration all come through it, so they share one
// replay guard (last_step) and one failure counter, and guessing at any of them
// pays into the same lock. Do not write a second way to check a code.
//
// It runs inside the caller's transaction, which takes the write lock when it
// begins, so reading the row, comparing and updating it cannot interleave with
// another check of the same account.
//
// An account that is locked is refused before the code is looked at, and
// nothing changes. Otherwise the secret is opened (an error there is
// ErrMFAUnavailable, and does not count as a wrong code), and the candidate is
// tried:
//   - a TOTP code must match a step newer than last_step, which moves forward
//     to it, so no code is accepted twice;
//   - a backup code must be unused, and is used up in the same statement that
//     finds it, so of two simultaneous uses exactly one wins.
//
// A right code resets the failure count and the lock length. A wrong one adds
// to the count; at MFAMaxFailures the account is locked for lockDuration and
// the count starts again, so the lock grows for as long as the guessing goes on.
func verifyMFACode(tx *sql.Tx, userID int64, row mfaRow, code MFACode, now time.Time, open MFAOpener) (verdict, error) {
	if now.Unix() < row.lockedUntil {
		return verdict{locked: true, until: time.Unix(row.lockedUntil, 0).UTC()}, nil
	}
	secret, err := open.Open(userID, row.keyID, row.secretEnc)
	if err != nil {
		return verdict{}, fmt.Errorf("%w: %w", ErrMFAUnavailable, err)
	}
	defer clear(secret)

	v := verdict{}
	switch {
	case code.TOTP != "" && code.BackupHash == nil:
		// A clock behind the newest accepted step cannot match any code, so there
		// is nothing to guess and nothing to count: refuse, and let the clock
		// catch up (or a backup code, which needs no clock, be used).
		if row.lastStep > totp.Step(now)+totp.Skew {
			return verdict{clockBehind: true}, nil
		}
		if step, ok := totp.Match(secret, code.TOTP, now, row.lastStep); ok {
			// Compare-and-set: the step moves forward only if nothing newer was
			// accepted since the row was read.
			res, err := tx.Exec(`
				UPDATE user_mfa SET last_step = ?, failures = 0, lock_level = 0, locked_until = 0
				WHERE user_id = ? AND last_step < ?`, step, userID, step)
			if err != nil {
				return verdict{}, err
			}
			if n, err := res.RowsAffected(); err != nil {
				return verdict{}, err
			} else if n == 1 {
				return verdict{ok: true, method: MFAMethodTOTP}, nil
			}
		}
	case code.BackupHash != nil && code.TOTP == "":
		res, err := tx.Exec("UPDATE mfa_backup_codes SET used_at = ? WHERE user_id = ? AND code_hash = ? AND used_at IS NULL",
			now.Unix(), userID, code.BackupHash)
		if err != nil {
			return verdict{}, err
		}
		if n, err := res.RowsAffected(); err != nil {
			return verdict{}, err
		} else if n == 1 {
			if _, err := tx.Exec("UPDATE user_mfa SET failures = 0, lock_level = 0, locked_until = 0 WHERE user_id = ?", userID); err != nil {
				return verdict{}, err
			}
			return verdict{ok: true, method: MFAMethodBackup}, nil
		}
	}

	// A wrong code.
	failures, level, lockedUntil := row.failures+1, row.lockLevel, row.lockedUntil
	if failures >= MFAMaxFailures {
		lockedUntil = now.Add(lockDuration(level)).Unix()
		failures, level = 0, level+1
		v.lockStarted, v.until = true, time.Unix(lockedUntil, 0).UTC()
	}
	if _, err := tx.Exec("UPDATE user_mfa SET failures = ?, lock_level = ?, locked_until = ? WHERE user_id = ?",
		failures, level, lockedUntil, userID); err != nil {
		return verdict{}, err
	}
	return v, nil
}

// insertBackupCodes stores the hashes of a new set of backup codes.
func insertBackupCodes(tx *sql.Tx, userID int64, hashes [][]byte) error {
	for _, h := range hashes {
		if _, err := tx.Exec("INSERT INTO mfa_backup_codes (user_id, code_hash) VALUES (?, ?)", userID, h); err != nil {
			return err
		}
	}
	return nil
}

// StartMFAEnrollment stores a newly issued authenticator secret, already sealed
// by the caller, as pending. It replaces an earlier pending secret and starts
// the replay guard and the failure count afresh, so only the latest start can be
// confirmed. Nothing is enforced until ConfirmMFAEnrollment succeeds. It returns
// ErrMFAAlreadyEnabled for an account that has two-step verification on, and
// sql.ErrNoRows for an account that does not exist.
func (db *DB) StartMFAEnrollment(userID int64, sealed []byte, keyID string, now time.Time) error {
	return db.inTx(func(tx *sql.Tx) error {
		if _, _, err := lockUser(tx, userID); err != nil {
			return err
		}
		switch row, err := loadMFARow(tx, userID); {
		case errors.Is(err, sql.ErrNoRows):
		case err != nil:
			return err
		case row.confirmedAt.Valid:
			return ErrMFAAlreadyEnabled
		}
		_, err := tx.Exec(`
			INSERT INTO user_mfa (user_id, secret_enc, key_id, created_at)
			VALUES (?, ?, ?, ?)
			ON CONFLICT (user_id) DO UPDATE SET
				secret_enc = excluded.secret_enc, key_id = excluded.key_id, created_at = excluded.created_at,
				confirmed_at = NULL, last_step = 0, failures = 0, lock_level = 0, locked_until = 0`,
			userID, sealed, keyID, now.Unix())
		return err
	})
}

// ConfirmMFAEnrollment turns two-step verification on if code is a current code
// of the pending secret, and stores the hashes of the account's backup codes. It
// checks the code like every other check, so a wrong one is counted toward the
// lock and the pending secret stays usable. The confirming code is used up like
// any accepted code.
//
// It returns ErrMFANoPending when nothing was started, ErrMFAAlreadyEnabled when
// two-step verification is already on (so of two simultaneous confirmations
// exactly one succeeds), and ErrMFAEnrollmentExpired once MFAEnrollmentTTL has
// passed since the start; none of these three counts as a wrong code.
//
// Turning it on ends every other session of the account in the same
// transaction: keepSession is the hash of the one that stays (nil keeps none).
// There is no moment in which it is on and an older session lives, and if the
// sessions cannot be ended nothing changes at all: not the setup, not the backup
// codes, not the use of the code.
func (db *DB) ConfirmMFAEnrollment(userID int64, code MFACode, backupHashes [][]byte, now time.Time, open MFAOpener, keepSession []byte) error {
	var v verdict
	err := db.inTx(func(tx *sql.Tx) error {
		row, err := loadMFARow(tx, userID)
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return ErrMFANoPending
		case err != nil:
			return err
		case row.confirmedAt.Valid:
			return ErrMFAAlreadyEnabled
		case now.Unix() >= row.createdAt+int64(MFAEnrollmentTTL/time.Second):
			return ErrMFAEnrollmentExpired
		}
		// Only a code from the authenticator proves it works. A backup code is
		// never one, so it becomes the empty candidate here: it matches nothing
		// and is counted like any wrong code.
		if code.BackupHash != nil {
			code = MFACode{}
		}
		if v, err = verifyMFACode(tx, userID, row, code, now, open); err != nil || !v.ok {
			return err
		}
		if _, err := tx.Exec("UPDATE user_mfa SET confirmed_at = ? WHERE user_id = ?", now.Unix(), userID); err != nil {
			return err
		}
		if _, err := tx.Exec("DELETE FROM mfa_backup_codes WHERE user_id = ?", userID); err != nil {
			return err
		}
		if err := insertBackupCodes(tx, userID, backupHashes); err != nil {
			return err
		}
		return endSessions(tx, userID, keepSession)
	})
	if err != nil {
		return err
	}
	return v.err(userID)
}

// endSessions deletes every session of a user except the one with the hash keep
// (nil keeps none), inside tx.
func endSessions(tx *sql.Tx, userID int64, keep []byte) error {
	if len(keep) == 0 {
		_, err := tx.Exec("DELETE FROM sessions WHERE user_id = ?", userID)
		return err
	}
	_, err := tx.Exec("DELETE FROM sessions WHERE user_id = ? AND token_hash <> ?", userID, keep)
	return err
}

// VerifyMFA checks a code of an account that has two-step verification on, for
// an action that asks for one again (not for sign-in, which has its challenge:
// VerifyMFAChallenge). It returns the kind of code that was accepted, or
// ErrMFANotEnabled, ErrMFAInvalidCode, a *MFALockedError or ErrMFAUnavailable.
func (db *DB) VerifyMFA(userID int64, code MFACode, now time.Time, open MFAOpener) (MFAMethod, error) {
	var v verdict
	err := db.inTx(func(tx *sql.Tx) error {
		row, err := loadEnrolled(tx, userID)
		if err != nil {
			return err
		}
		v, err = verifyMFACode(tx, userID, row, code, now, open)
		return err
	})
	if err != nil {
		return 0, err
	}
	return v.method, v.err(userID)
}

// VerifyMFAChallenge is the second step of a sign-in: it checks a code against
// the challenge issued after the password, and on success uses the challenge up
// and returns the account to sign in. The code goes through the same check as
// every other code, and a wrong one is also counted against the challenge,
// which is dead after MFAChallengeAttempts of them.
//
// The session the sign-in ends with is stored in the same transaction that uses
// the challenge up, for the challenge's account (session.UserID is not looked at).
// A sign-in that has passed its code check therefore cannot be followed by
// anything that ends the account's sessions without ending it too: an
// administrator's reset, a new password or turning two-step verification off
// either ran first, and then the challenge is gone and this answers
// ErrMFAChallengeInvalid, or runs after, and ends the session with the others.
// If the session cannot be stored the code step did not happen: the challenge is
// not used up and the code is not spent.
//
// ErrMFAChallengeInvalid covers a challenge that is unknown, malformed, expired
// (now at or after its expiry), used up, dead, or whose account was disabled,
// deleted or reset since. None of those counts as a wrong code. An account that
// is locked gets a *MFALockedError and the challenge keeps its attempts. With any
// other error the account's id is returned too once the challenge was found, so
// the caller can log whose code it was; for a challenge that is not valid it is 0.
func (db *DB) VerifyMFAChallenge(tokenHash []byte, code MFACode, now time.Time, open MFAOpener, session NewSession) (int64, MFAMethod, error) {
	if len(tokenHash) != 32 {
		return 0, 0, ErrMFAChallengeInvalid
	}
	var (
		userID int64
		v      verdict
	)
	err := db.inTx(func(tx *sql.Tx) error {
		var (
			expires  int64
			attempts int
		)
		switch err := tx.QueryRow("SELECT user_id, expires_at, attempts FROM mfa_challenges WHERE token_hash = ?", tokenHash).
			Scan(&userID, &expires, &attempts); {
		case errors.Is(err, sql.ErrNoRows):
			return ErrMFAChallengeInvalid
		case err != nil:
			return err
		case now.Unix() >= expires || attempts >= MFAChallengeAttempts:
			return ErrMFAChallengeInvalid
		}
		switch _, disabled, err := lockUser(tx, userID); {
		case errors.Is(err, sql.ErrNoRows) || (err == nil && disabled):
			return ErrMFAChallengeInvalid
		case err != nil:
			return err
		}
		row, err := loadEnrolled(tx, userID)
		if errors.Is(err, ErrMFANotEnabled) {
			return ErrMFAChallengeInvalid
		} else if err != nil {
			return err
		}
		if v, err = verifyMFACode(tx, userID, row, code, now, open); err != nil {
			return err
		}
		switch {
		case v.locked:
			return nil
		case v.ok:
			if _, err = tx.Exec("DELETE FROM mfa_challenges WHERE token_hash = ?", tokenHash); err == nil {
				_, err = tx.Exec(`
					INSERT INTO sessions (token_hash, user_id, created_at, last_used_at, expires_at, device_name)
					VALUES (?, ?, ?, ?, ?, ?)`,
					session.TokenHash, userID, session.CreatedAt.Unix(), session.CreatedAt.Unix(), session.ExpiresAt.Unix(), session.DeviceName)
			}
		case v.clockBehind:
			// No code could have matched, so this was not a guess to count.
		default:
			_, err = tx.Exec("UPDATE mfa_challenges SET attempts = attempts + 1 WHERE token_hash = ?", tokenHash)
		}
		return err
	})
	if err != nil {
		if errors.Is(err, ErrMFAChallengeInvalid) {
			return 0, 0, err // not a challenge of anyone's: say nothing about an account
		}
		return userID, 0, err
	}
	if err := v.err(userID); err != nil {
		return userID, 0, err
	}
	return userID, v.method, nil
}

// CreateMFAChallenge stores the challenge of a sign-in that passed the password
// and returns when it expires. It drops every challenge that has expired, and
// keeps an account to MFAMaxChallenges live ones by dropping its oldest, so a
// password holder cannot fill the table and the person signing in always gets
// theirs. It returns ErrMFANotEnabled for an account without two-step
// verification, and ErrPasswordChanged when the account's password hash is no
// longer passwordHash, the one the sign-in checked the password against, or the
// account has been disabled since it was read.
func (db *DB) CreateMFAChallenge(tokenHash []byte, userID int64, passwordHash string, now time.Time) (time.Time, error) {
	expires := now.Add(MFAChallengeTTL)
	err := db.inTx(func(tx *sql.Tx) error {
		if _, err := loadEnrolled(tx, userID); err != nil {
			return err
		}
		if err := checkPasswordHash(tx, userID, passwordHash); err != nil {
			return err
		}
		if _, err := tx.Exec("DELETE FROM mfa_challenges WHERE expires_at <= ?", now.Unix()); err != nil {
			return err
		}
		if _, err := tx.Exec("INSERT INTO mfa_challenges (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)",
			tokenHash, userID, now.Unix(), expires.Unix()); err != nil {
			return err
		}
		_, err := tx.Exec(`
			DELETE FROM mfa_challenges WHERE user_id = ? AND token_hash NOT IN (
				SELECT token_hash FROM mfa_challenges WHERE user_id = ?
				ORDER BY created_at DESC, rowid DESC LIMIT ?)`, userID, userID, MFAMaxChallenges)
		return err
	})
	if err != nil {
		return time.Time{}, err
	}
	return expires.UTC(), nil
}

// DisableMFA turns two-step verification off for an account whose code checks
// out, and deletes its secret, its backup codes, its challenges and its lock.
// A wrong code changes nothing but the failure count.
//
// Turning it off ends every other session of the account in the same
// transaction: keepSession is the hash of the one that stays (nil keeps none).
// If the sessions cannot be ended it stays on, with its secret, its backup codes
// and the code unspent.
//
// With refuseAdmin set, an account that is an admin gets ErrMFARequiredByPolicy
// before anything else is looked at: no code is checked, so nothing is counted
// and nothing is spent. The role is read in this transaction, not taken from the
// request that asked, so an account that became an admin since then is refused
// too.
func (db *DB) DisableMFA(userID int64, code MFACode, now time.Time, open MFAOpener, keepSession []byte, refuseAdmin bool) error {
	var v verdict
	err := db.inTx(func(tx *sql.Tx) error {
		if refuseAdmin {
			role, _, err := lockUser(tx, userID)
			if err != nil {
				return err
			}
			if role == models.RoleAdmin {
				return ErrMFARequiredByPolicy
			}
		}
		row, err := loadEnrolled(tx, userID)
		if err != nil {
			return err
		}
		if v, err = verifyMFACode(tx, userID, row, code, now, open); err != nil || !v.ok {
			return err
		}
		if err := deleteMFA(tx, userID); err != nil {
			return err
		}
		return endSessions(tx, userID, keepSession)
	})
	if err != nil {
		return err
	}
	return v.err(userID)
}

// RegenerateMFABackupCodes replaces every backup code of an account whose code
// checks out with the new hashes, in one transaction: the old codes stop
// working at the moment the new ones start, and a failure part-way changes
// nothing, not even the use of the code.
func (db *DB) RegenerateMFABackupCodes(userID int64, code MFACode, hashes [][]byte, now time.Time, open MFAOpener) error {
	var v verdict
	err := db.inTx(func(tx *sql.Tx) error {
		row, err := loadEnrolled(tx, userID)
		if err != nil {
			return err
		}
		if v, err = verifyMFACode(tx, userID, row, code, now, open); err != nil || !v.ok {
			return err
		}
		if _, err := tx.Exec("DELETE FROM mfa_backup_codes WHERE user_id = ?", userID); err != nil {
			return err
		}
		return insertBackupCodes(tx, userID, hashes)
	})
	if err != nil {
		return err
	}
	return v.err(userID)
}

// GetMFAStatus reports an account's two-step verification. An account that never
// enrolled gets the zero status.
func (db *DB) GetMFAStatus(userID int64, now time.Time) (MFAStatus, error) {
	var (
		created, lastLock int64
		confirmed         sql.NullInt64
	)
	err := db.read.QueryRow("SELECT created_at, confirmed_at, locked_until FROM user_mfa WHERE user_id = ?", userID).
		Scan(&created, &confirmed, &lastLock)
	if errors.Is(err, sql.ErrNoRows) {
		return MFAStatus{}, nil
	} else if err != nil {
		return MFAStatus{}, err
	}
	var st MFAStatus
	if confirmed.Valid {
		st.Enabled = true
		st.EnabledAt = time.Unix(confirmed.Int64, 0).UTC()
		if err := db.read.QueryRow("SELECT COUNT(*) FROM mfa_backup_codes WHERE user_id = ? AND used_at IS NULL", userID).
			Scan(&st.BackupCodesRemaining); err != nil {
			return MFAStatus{}, err
		}
	} else if expires := created + int64(MFAEnrollmentTTL/time.Second); now.Unix() < expires {
		st.Pending = true
		st.PendingExpiresAt = time.Unix(expires, 0).UTC()
	}
	if lastLock > now.Unix() {
		st.LockedUntil = time.Unix(lastLock, 0).UTC()
	}
	return st, nil
}

// MFAKeyUsage returns how many accounts have two-step verification on, by the
// id of the key that sealed their secret. Pending enrolments are not counted:
// they enforce nothing. The startup check reads it to refuse to run without the
// key those accounts need.
func (db *DB) MFAKeyUsage() (map[string]int, error) {
	rows, err := db.read.Query("SELECT key_id, COUNT(*) FROM user_mfa WHERE confirmed_at IS NOT NULL GROUP BY key_id")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	usage := map[string]int{}
	for rows.Next() {
		var id string
		var n int
		if err := rows.Scan(&id, &n); err != nil {
			return nil, err
		}
		usage[id] = n
	}
	return usage, rows.Err()
}

// deleteMFA removes everything two-step verification keeps for an account.
func deleteMFA(tx *sql.Tx, userID int64) error {
	for _, q := range []string{
		"DELETE FROM mfa_challenges WHERE user_id = ?",
		"DELETE FROM mfa_backup_codes WHERE user_id = ?",
		"DELETE FROM user_mfa WHERE user_id = ?",
	} {
		if _, err := tx.Exec(q, userID); err != nil {
			return err
		}
	}
	return nil
}

// ResetMFA is the administrator's way back in for someone who lost their
// authenticator and their backup codes: it deletes the account's enrolment (or
// pending enrolment), its backup codes, its challenges and its lock, and ends
// all of its sessions, in one transaction. It reports whether there was
// anything to reset; when there was not, nothing is changed, sessions included.
// It never touches the password, the role or the disabled state. It returns
// sql.ErrNoRows if there is no such account.
func (db *DB) ResetMFA(userID int64) (bool, error) {
	var had bool
	err := db.inTx(func(tx *sql.Tx) (err error) {
		had, err = resetMFA(tx, userID)
		return err
	})
	return had && err == nil, err
}

func resetMFA(tx *sql.Tx, userID int64) (bool, error) {
	if _, _, err := lockUser(tx, userID); err != nil {
		return false, err
	}
	var n int
	if err := tx.QueryRow("SELECT COUNT(*) FROM user_mfa WHERE user_id = ?", userID).Scan(&n); err != nil {
		return false, err
	}
	if n == 0 {
		return false, nil
	}
	if err := deleteMFA(tx, userID); err != nil {
		return false, err
	}
	_, err := tx.Exec("DELETE FROM sessions WHERE user_id = ?", userID)
	return err == nil, err
}

// AdminActor is the administrator who asks for a reset, as the request that
// carries it knows them: who, and with which session.
type AdminActor struct {
	UserID int64
	// Session is the hash of the session the request was made with.
	Session []byte
	// NeedsMFA is set while two-step verification is required for admins: the
	// acting admin must have it on.
	NeedsMFA bool
}

// ResetMFAAs is ResetMFA for an administrator's request. The authority the
// request was given when it arrived is checked again in the transaction that
// does the reset, because a request waits for the acting admin's password check
// before it gets here, and in that time the session can end, the account can be
// disabled or demoted, or the admin's own two-step verification can go. A reset
// that was authorised before that does nothing: it returns ErrActorGone,
// ErrActorNotAdmin or ErrActorMustEnroll, and nothing is changed.
//
// An administrator cannot reset their own account (ErrActorIsTarget): turning it
// off asks for a code, and a reset does not.
//
// Otherwise it is ResetMFA, except that a setup that was started and not
// confirmed is not two-step verification and is left alone: it reports false and
// changes nothing, the account's sessions included, as for an account with
// nothing set up. (ResetMFA, the operator's command, clears a pending setup too.)
// It returns sql.ErrNoRows if the target does not exist.
func (db *DB) ResetMFAAs(actor AdminActor, targetID int64, now time.Time) (bool, error) {
	if actor.UserID == targetID {
		return false, ErrActorIsTarget
	}
	var had bool
	err := db.inTx(func(tx *sql.Tx) (err error) {
		if err := checkActor(tx, actor, now); err != nil {
			return err
		}
		var enabled bool
		if err := tx.QueryRow("SELECT "+mfaOn("u")+" FROM users u WHERE u.id = ?", targetID).Scan(&enabled); err != nil {
			return err // sql.ErrNoRows for a target that does not exist
		} else if !enabled {
			return nil
		}
		had, err = resetMFA(tx, targetID)
		return err
	})
	return had && err == nil, err
}

// checkActor reads, inside tx, whether actor is a live session of an enabled
// admin, and, when the actor needs two-step verification, whether it is on.
func checkActor(tx *sql.Tx, actor AdminActor, now time.Time) error {
	if len(actor.Session) == 0 {
		return ErrActorGone
	}
	var (
		role     string
		disabled sql.NullInt64
		enrolled bool
	)
	err := tx.QueryRow(`
		SELECT u.role, u.disabled_at, `+mfaOn("u")+`
		FROM sessions s
		JOIN users u ON u.id = s.user_id
		WHERE s.token_hash = ? AND s.user_id = ? AND s.expires_at > ?`,
		actor.Session, actor.UserID, now.Unix()).Scan(&role, &disabled, &enrolled)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return ErrActorGone
	case err != nil:
		return err
	case disabled.Valid:
		return ErrActorGone
	case role != models.RoleAdmin:
		return ErrActorNotAdmin
	case actor.NeedsMFA && !enrolled:
		return ErrActorMustEnroll
	}
	return nil
}

// ClearMFALock clears an account's wrong-code count and its lock, and nothing
// else: the secret, the backup codes, the newest accepted code step, the
// challenges and every session stay as they are. It is the administrator's way
// to end a lock without removing two-step verification, which would also remove
// what the lock was protecting. It reports whether the account has a setup (or a
// pending one) at all, and returns sql.ErrNoRows if there is no such account.
func (db *DB) ClearMFALock(userID int64) (bool, error) {
	var had bool
	err := db.inTx(func(tx *sql.Tx) error {
		if _, _, err := lockUser(tx, userID); err != nil {
			return err
		}
		res, err := tx.Exec("UPDATE user_mfa SET failures = 0, lock_level = 0, locked_until = 0 WHERE user_id = ?", userID)
		if err != nil {
			return err
		}
		n, err := res.RowsAffected()
		had = n > 0
		return err
	})
	return had && err == nil, err
}

// MFAAccountCount returns how many accounts have a row in user_mfa, confirmed or
// pending: the accounts ResetAllMFA would reset.
func (db *DB) MFAAccountCount() (int, error) {
	var n int
	err := db.read.QueryRow("SELECT COUNT(*) FROM user_mfa").Scan(&n)
	return n, err
}

// ResetAllMFA clears every enrolment, as ResetMFA does for one account, and
// ends the sessions of the accounts that had one. It returns how many accounts
// that was. It is for a lost encryption key, when no enrolment can be opened.
func (db *DB) ResetAllMFA() (int, error) {
	var n int
	err := db.inTx(func(tx *sql.Tx) error {
		if err := tx.QueryRow("SELECT COUNT(*) FROM user_mfa").Scan(&n); err != nil {
			return err
		}
		for _, q := range []string{
			"DELETE FROM sessions WHERE user_id IN (SELECT user_id FROM user_mfa)",
			"DELETE FROM mfa_challenges",
			"DELETE FROM mfa_backup_codes",
			"DELETE FROM user_mfa",
		} {
			if _, err := tx.Exec(q); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	return n, nil
}
