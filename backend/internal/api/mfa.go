package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/totp"
)

// Two-step verification over HTTP.
//
// Every route here that looks at a code hands it to the store, which has one
// verifier and one persisted failure counter for all of them (see
// db.verifyMFACode). This file never compares a code itself. That is what keeps
// a stolen session from guessing codes through enrolment, disable or
// regeneration instead of the sign-in: all of it pays into the same lock.

const (
	// mfaIssuer is the name an authenticator app shows for the account.
	mfaIssuer = "Tempo"
	// maxChallengeBytes is the longest mfa_token that is looked up at all. A real
	// one is 43 characters; anything longer is the same dead challenge, answered
	// without hashing it.
	maxChallengeBytes = 128
)

var (
	// The password of the signed-in person, asked again before enrolling,
	// disabling or regenerating. Same code as a wrong sign-in password.
	errWrongPassword = &apiError{
		status:  http.StatusUnauthorized,
		code:    "invalid_credentials",
		message: "The password is not correct.",
	}
	// Wrong, replayed and malformed codes all get this answer, so it never says
	// which of them it was. The hint is for the commonest cause.
	errInvalidCode = &apiError{
		status:  http.StatusUnauthorized,
		code:    "invalid_code",
		message: "That code is not right. Check that your phone's clock is set automatically, then try the next code.",
	}
	// An expired, used, dead, malformed or unknown challenge, and one whose
	// account changed since the password step, all look the same.
	errChallengeExpired = &apiError{
		status:  http.StatusUnauthorized,
		code:    "mfa_challenge_expired",
		message: "That sign-in timed out. Enter your password again, then use the next code.",
	}
	errMFAAlreadyEnabled = &apiError{
		status:  http.StatusConflict,
		code:    "mfa_already_enabled",
		message: "Two-step verification is already on for this account.",
	}
	errMFANotEnabled = &apiError{
		status:  http.StatusConflict,
		code:    "mfa_not_enabled",
		message: "Two-step verification is not on for this account.",
	}
	errMFANoPending = &apiError{
		status:  http.StatusConflict,
		code:    "mfa_no_pending_enrollment",
		message: "Start setting up two-step verification first to get a key.",
	}
	errMFAEnrollmentExpired = &apiError{
		status:  http.StatusConflict,
		code:    "mfa_enrollment_expired",
		message: "The setup timed out. Start again to get a new key.",
	}
)

// mfaUnavailable is the 503 for a key problem: the server has no key, or the
// secret of this account cannot be opened with it. It never turns the second
// step off. cause is logged, never sent.
func mfaUnavailable(cause error) *apiError {
	return &apiError{
		status:  http.StatusServiceUnavailable,
		code:    "mfa_unavailable",
		message: "Two-step verification is not available on this server right now. Ask its administrator to check the server log.",
		cause:   cause,
	}
}

// mfaLocked is the 429 for an account whose codes are locked, with the seconds
// to wait in Retry-After. It is not rate_limited: the limit is per account and
// lasts minutes, not seconds.
func mfaLocked(until, now time.Time) *apiError {
	secs := max(1, int((until.Sub(now)+time.Second-1)/time.Second))
	minutes := (secs + 59) / 60
	return &apiError{
		status:  http.StatusTooManyRequests,
		code:    "mfa_locked",
		message: "Too many wrong codes. Try again in " + strconv.Itoa(minutes) + " " + plural("minute", minutes) + ".",
		header:  http.Header{"Retry-After": {strconv.Itoa(secs)}},
	}
}

func plural(word string, n int) string {
	if n == 1 {
		return word
	}
	return word + "s"
}

// mfaRequired is the 401 of a sign-in that passed the password and now needs a
// code. The challenge rides beside the error, and the answer is not cacheable.
func mfaRequired(token string, expires time.Time) *apiError {
	return &apiError{
		status:    http.StatusUnauthorized,
		code:      "mfa_required",
		message:   "This account uses two-step verification. Update the Tempo app to sign in.",
		header:    http.Header{"Cache-Control": {"no-store"}},
		challenge: &mfaChallenge{token: token, expires: expires},
	}
}

// mfaRing returns the keyring that opens authenticator secrets, or the 503.
func (a *Router) mfaRing() (*mfa.Keyring, error) {
	if a.mfaKeys == nil {
		return nil, mfaUnavailable(mfa.ErrNoKey)
	}
	ring, err := a.mfaKeys.Ring()
	if err != nil {
		return nil, mfaUnavailable(err)
	}
	return ring, nil
}

// failedOpener is the opener of a server that has no key. It opens nothing, so
// every code check fails closed with mfa_unavailable, while the answers that need
// no key (nothing is pending, it is not on, the challenge is dead) are still
// given as what they are.
type failedOpener struct{ err error }

func (o failedOpener) Open(int64, string, []byte) ([]byte, error) { return nil, o.err }

// mfaOpener returns what opens authenticator secrets: the keyring, or an opener
// that fails closed when the server has no key.
func (a *Router) mfaOpener() db.MFAOpener {
	if a.mfaKeys == nil {
		return failedOpener{mfa.ErrNoKey}
	}
	ring, err := a.mfaKeys.Ring()
	if err != nil {
		return failedOpener{err}
	}
	return ring
}

// parseCode turns what a person sent into a candidate for the verifier. An empty
// or over-long code is a 400 before anything is counted; anything else that is not
// a code is a wrong code, answered and counted as one.
func parseCode(s string) (db.MFACode, error) {
	code, err := mfa.ParseCode(s)
	switch {
	case errors.Is(err, mfa.ErrCodeEmpty):
		return db.MFACode{}, badRequest("Enter the code from your authenticator app, or one of your backup codes.")
	case errors.Is(err, mfa.ErrCodeTooLong):
		return db.MFACode{}, badRequest("That is too long to be a code.")
	case err != nil:
		return db.MFACode{}, internalError(err)
	}
	return code, nil
}

// mfaError maps what the store returns for a code check to the API's answer, and
// logs the two events an administrator needs to see: a lockout, and a server
// clock that is behind. Nothing it logs is a code, a secret or a link.
func (a *Router) mfaError(r *http.Request, userID int64, err error) error {
	var locked *db.MFALockedError
	var lockout *db.MFALockoutError
	switch {
	case errors.As(err, &locked):
		return mfaLocked(locked.Until, a.now())
	case errors.Is(err, db.ErrMFAClockBehind):
		a.logger.Warn("a two-step code was refused because the server clock is behind the newest code it accepted: check the server's time",
			"request_id", infoFrom(r).id, "user_id", userID)
		return errInvalidCode
	case errors.As(err, &lockout):
		a.logger.Warn("two-step verification locked after repeated wrong codes",
			"request_id", infoFrom(r).id, "user_id", lockout.UserID, "remote_ip", auth.RequestKey(r, a.trustedProxies),
			"locked_until", lockout.Until.UTC().Format(time.RFC3339))
		return errInvalidCode
	case errors.Is(err, db.ErrMFAInvalidCode):
		return errInvalidCode
	case errors.Is(err, db.ErrMFAUnavailable):
		return mfaUnavailable(err)
	case errors.Is(err, db.ErrMFARequiredByPolicy):
		return errMFARequiredByPolicy
	case errors.Is(err, db.ErrMFAAlreadyEnabled):
		return errMFAAlreadyEnabled
	case errors.Is(err, db.ErrMFANotEnabled):
		return errMFANotEnabled
	case errors.Is(err, db.ErrMFANoPending):
		return errMFANoPending
	case errors.Is(err, db.ErrMFAEnrollmentExpired):
		return errMFAEnrollmentExpired
	case errors.Is(err, sql.ErrNoRows): // the account is gone
		return errSessionExpired
	}
	return internalError(err)
}

// confirmPassword checks the signed-in person's password again. A wrong guess
// counts against the same sign-in limits as a password change, because a stolen
// session guessing the password here is no different from one guessing it at
// sign-in.
func (a *Router) confirmPassword(r *http.Request, p *principal, password string) error {
	if password == "" {
		return badRequest("Enter your password.")
	}
	if len(password) > maxPasswordBytes {
		return badRequest("The password is too long.")
	}
	att, err := a.beginAttempt(r, p.user.Username)
	if err != nil {
		return err
	}
	_, hash, err := a.store.GetUserCredentials(p.user.Username)
	if err != nil {
		return internalError(err)
	}
	ok, _, err := a.hasher.Verify(r.Context(), hash, password)
	if err != nil {
		return internalError(err)
	}
	if !ok {
		return errWrongPassword
	}
	att.refund()
	return nil
}

// ---- status and enrolment ----

// mfaStatusBody is the reply of GET /me/mfa. It never carries a secret, a link
// or a code.
type mfaStatusBody struct {
	Enabled              bool       `json:"enabled"`
	EnabledAt            *time.Time `json:"enabled_at"`
	BackupCodesRemaining int        `json:"backup_codes_remaining"`
	// Required says the server requires this account to use two-step verification
	// (an admin, while the operator's policy is on), so it cannot be turned off.
	Required bool `json:"required"`
	// EnrollmentRequired is Required and not enabled: the account is an admin who
	// has to set it up before using anything else. The app reads it to go straight
	// to the setup; a restricted admin may call this route for that reason.
	EnrollmentRequired bool `json:"enrollment_required"`
}

func (a *Router) mfaStatus(w http.ResponseWriter, r *http.Request) error {
	p := principalFrom(r)
	st, err := a.store.GetMFAStatus(p.user.ID, a.now())
	if err != nil {
		return internalError(err)
	}
	body := mfaStatusBody{Enabled: st.Enabled, BackupCodesRemaining: st.BackupCodesRemaining}
	body.Required = a.mfaRequiredFor(p.user)
	body.EnrollmentRequired = body.Required && !st.Enabled
	if st.Enabled {
		enabledAt := st.EnabledAt.UTC()
		body.EnabledAt = &enabledAt
	}
	return writeJSON(w, r, http.StatusOK, body)
}

type enrollBody struct {
	Secret    string    `json:"secret"`
	URI       string    `json:"uri"`
	ExpiresAt time.Time `json:"expires_at"`
}

// mfaEnrollStart issues a new authenticator secret, after the password. It is
// stored sealed and pending: nothing is enforced until the confirmation, so a
// setup that is abandoned can never lock anyone out. A second start replaces the
// first, so only the latest secret can be confirmed.
func (a *Router) mfaEnrollStart(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Password string `json:"password"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	p := principalFrom(r)
	if err := a.confirmPassword(r, p, body.Password); err != nil {
		return err
	}
	if a.mfaKeys == nil {
		return mfaUnavailable(mfa.ErrNoKey)
	}
	// The key file is made here, the first time anyone gets as far as a secret.
	ring, err := a.mfaKeys.Ensure()
	if err != nil {
		return mfaUnavailable(err)
	}
	secret, err := totp.NewSecret()
	if err != nil {
		return internalError(err)
	}
	defer clear(secret)
	sealed, keyID, err := ring.Seal(p.user.ID, secret)
	if err != nil {
		return internalError(err)
	}
	now := a.now()
	if err := a.store.StartMFAEnrollment(p.user.ID, sealed, keyID, now); err != nil {
		return a.mfaError(r, p.user.ID, err)
	}
	a.logger.Info("two-step verification setup started", "request_id", infoFrom(r).id, "user_id", p.user.ID)
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusOK, enrollBody{
		Secret:    totp.EncodeSecret(secret),
		URI:       totp.URI(mfaIssuer, p.user.Username, secret),
		ExpiresAt: now.Add(db.MFAEnrollmentTTL).UTC(),
	})
}

type backupCodesBody struct {
	BackupCodes []string `json:"backup_codes"`
}

// mfaEnrollConfirm turns two-step verification on when the code is a current
// code of the pending secret, and returns the backup codes, once. Every other
// session of the account ends, so a session that existed before the second
// factor does not outlive it.
func (a *Router) mfaEnrollConfirm(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Code string `json:"code"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	code, err := parseCode(body.Code)
	if err != nil {
		return err
	}
	codes, hashes, err := mfa.NewBackupCodes()
	if err != nil {
		return internalError(err)
	}
	p := principalFrom(r)
	if err := a.store.ConfirmMFAEnrollment(p.user.ID, code, hashes, a.now(), a.mfaOpener(), p.tokenHash); err != nil {
		return a.mfaError(r, p.user.ID, err)
	}
	a.logger.Info("two-step verification turned on", "request_id", infoFrom(r).id, "user_id", p.user.ID)
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusOK, backupCodesBody{BackupCodes: codes})
}

// stepUp reads the body of a route that needs the password and a code, and
// checks the password. The code is returned for the store to check.
func (a *Router) stepUp(w http.ResponseWriter, r *http.Request) (db.MFACode, error) {
	var body struct {
		Password string `json:"password"`
		Code     string `json:"code"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return db.MFACode{}, err
	}
	if body.Password == "" {
		return db.MFACode{}, badRequest("Enter your password.")
	}
	code, err := parseCode(body.Code)
	if err != nil {
		return db.MFACode{}, err
	}
	if err := a.confirmPassword(r, principalFrom(r), body.Password); err != nil {
		return db.MFACode{}, err
	}
	return code, nil
}

// mfaBackupCodes replaces every backup code, after the password and a code (a
// TOTP code or a backup code). The old codes stop working at the moment the new
// ones start.
func (a *Router) mfaBackupCodes(w http.ResponseWriter, r *http.Request) error {
	code, err := a.stepUp(w, r)
	if err != nil {
		return err
	}
	codes, hashes, err := mfa.NewBackupCodes()
	if err != nil {
		return internalError(err)
	}
	p := principalFrom(r)
	if err := a.store.RegenerateMFABackupCodes(p.user.ID, code, hashes, a.now(), a.mfaOpener()); err != nil {
		return a.mfaError(r, p.user.ID, err)
	}
	a.logger.Info("two-step backup codes regenerated", "request_id", infoFrom(r).id, "user_id", p.user.ID)
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusOK, backupCodesBody{BackupCodes: codes})
}

// mfaDisable turns two-step verification off, after the password and a code (a
// TOTP code or a backup code). The secret and the backup codes are deleted, and
// every other session ends.
//
// While the operator requires two-step verification for admins, an admin gets
// 403 mfa_required_by_policy, before the password and the code are looked at, so
// the refusal counts for nothing and spends nothing. The store makes the same
// refusal again on the role it reads in its own transaction.
func (a *Router) mfaDisable(w http.ResponseWriter, r *http.Request) error {
	p := principalFrom(r)
	if a.mfaRequiredFor(p.user) {
		return errMFARequiredByPolicy
	}
	code, err := a.stepUp(w, r)
	if err != nil {
		return err
	}
	if err := a.store.DisableMFA(p.user.ID, code, a.now(), a.mfaOpener(), p.tokenHash, a.requireAdminMFA); err != nil {
		return a.mfaError(r, p.user.ID, err)
	}
	a.logger.Info("two-step verification turned off", "request_id", infoFrom(r).id, "user_id", p.user.ID)
	w.WriteHeader(http.StatusNoContent)
	return nil
}

// ---- sign-in ----

// mfaChallengeFor is the end of the password step for an account that has
// two-step verification on: no session, a challenge to answer with a code. When
// the server cannot check a code it refuses here instead of issuing a challenge
// nobody could answer, and it never falls back to a session.
func (a *Router) mfaChallengeFor(w http.ResponseWriter, r *http.Request, user models.User, passwordHash, device string) error {
	if _, err := a.mfaRing(); err != nil {
		return err
	}
	token, hash, err := auth.NewToken()
	if err != nil {
		return internalError(err)
	}
	expires, err := a.store.CreateMFAChallenge(hash, user.ID, passwordHash, a.now())
	switch {
	case errors.Is(err, db.ErrMFANotEnabled):
		// Turned off between the password check and now: the password was the
		// whole sign-in, as it is for any account without it. The session is
		// stored only if it is still off at that moment.
		user.MFAEnabled = false // what the reply says about the account is what is true now
		issued, err := a.issuePasswordSession(w, r, user, passwordHash, device)
		if err != nil || issued {
			return err
		}
		// Turned on again within the same instant: nothing was issued, and the
		// person signs in again.
		return errChallengeExpired
	case errors.Is(err, db.ErrPasswordChanged):
		return a.signInFailed(r)
	case err != nil:
		return internalError(err)
	}
	return mfaRequired(token, expires)
}

// loginMFA is the second step of a sign-in: the challenge from the password
// step, and a code or a backup code. It issues the same session as a sign-in
// with a password alone.
func (a *Router) loginMFA(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		MFAToken   string `json:"mfa_token"`
		Code       string `json:"code"`
		BackupCode string `json:"backup_code"`
		DeviceName string `json:"device_name"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if body.MFAToken == "" {
		return badRequest("The sign-in has no challenge. Enter your password again.")
	}
	if body.Code != "" && body.BackupCode != "" {
		return badRequest("Send a code or a backup code, not both.")
	}
	field, backup := body.Code, false
	if body.BackupCode != "" {
		field, backup = body.BackupCode, true
	}
	code, err := parseCode(field)
	if err != nil {
		return err
	}
	if backup && code.BackupHash == nil {
		// The backup_code field takes backup codes only. Anything else is a wrong
		// code, counted like one, and matches nothing.
		code = db.MFACode{}
	}
	device, err := validateDeviceName(body.DeviceName)
	if err != nil {
		return err
	}
	// Every guess at the code step claims a slot of the address limiter, as a
	// wrong password does. It is given back when the sign-in succeeds.
	att, err := a.beginAttempt(r, "")
	if err != nil {
		return err
	}
	var hash []byte
	if len(body.MFAToken) <= maxChallengeBytes {
		hash = auth.HashToken(body.MFAToken)
	} // a longer one is not a challenge: nil is looked up as unknown
	// The session is stored by the transaction that checks the code and uses the
	// challenge up, so an administrator's reset or a new password that comes after
	// the code check ends this session with the others instead of missing it.
	si, err := a.prepareSession(r, strings.TrimSpace(device))
	if err != nil {
		return err
	}
	userID, method, err := a.store.VerifyMFAChallenge(hash, code, a.now(), a.mfaOpener(), si.row)
	switch {
	case errors.Is(err, db.ErrMFAChallengeInvalid):
		return errChallengeExpired
	case err != nil:
		return a.mfaError(r, userID, err)
	}
	att.refund()
	user, err := a.store.GetUser(userID)
	if err != nil {
		// The session was stored and its token will never reach the client.
		if delErr := a.store.DeleteSession(si.row.TokenHash); delErr != nil {
			a.logger.Warn("could not remove the session of a sign-in that failed", "request_id", infoFrom(r).id, "user_id", userID, "error", delErr)
		}
		if errors.Is(err, sql.ErrNoRows) {
			return errChallengeExpired
		}
		return internalError(err)
	}
	if method == db.MFAMethodBackup {
		a.logger.Info("signed in with a backup code", "request_id", infoFrom(r).id, "user_id", userID)
	}
	return a.replySession(w, r, http.StatusOK, user, si)
}
