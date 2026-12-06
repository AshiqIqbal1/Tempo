package api

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const (
	// sessionTTL is how long a session lasts without being used. Using it moves
	// the expiry forward, so a phone that plays music every week stays signed in.
	sessionTTL = 30 * 24 * time.Hour
	// sessionTouchInterval is how stale a session's last use must be before the
	// next request records a new one. Writing on every request would put every
	// stream and cover behind the single database writer.
	sessionTouchInterval = 10 * time.Minute
	// inviteTTL is how long an invite code can be redeemed.
	inviteTTL = 7 * 24 * time.Hour

	// A sign-in attempt that fails counts against its username and against the
	// client's address. Ten wrong guesses a minute for one name is enough for a
	// person who forgot a password; the address limit is higher so a household
	// behind one router does not lock itself out, and low enough to stop one
	// machine from trying many names.
	signInAttemptsPerUsername = 10
	signInAttemptsPerAddress  = 30
	signInWindow              = time.Minute

	maxDeviceNameRunes = 100
	maxUsernameBytes   = 64
	maxPasswordBytes   = 1024
)

// PasswordHasher hashes and verifies passwords. *auth.Hasher implements it.
type PasswordHasher interface {
	Hash(ctx context.Context, password string) (string, error)
	// Verify reports whether password matches; stale says the hash should be replaced.
	Verify(ctx context.Context, encoded, password string) (ok, stale bool, err error)
	// VerifyDummy does the work of a failed Verify, for names that do not exist.
	VerifyDummy(ctx context.Context, password string) error
}

var (
	errUnauthorized = &apiError{
		status:  http.StatusUnauthorized,
		code:    "unauthorized",
		message: "Sign in to use this server.",
		header:  http.Header{"Www-Authenticate": {"Bearer"}},
	}
	errSessionExpired = &apiError{
		status:  http.StatusUnauthorized,
		code:    "session_expired",
		message: "Your session has expired. Sign in again.",
		header:  http.Header{"Www-Authenticate": {`Bearer error="invalid_token"`}},
	}
	// The one message for an unknown user and a wrong password, so a login
	// never says which usernames exist.
	errInvalidCredentials = &apiError{
		status:  http.StatusUnauthorized,
		code:    "invalid_credentials",
		message: "invalid username or password",
	}
	errWrongCurrentPassword = &apiError{
		status:  http.StatusUnauthorized,
		code:    "invalid_credentials",
		message: "The current password is not correct.",
	}
	errBadSetupCode = &apiError{
		status:  http.StatusForbidden,
		code:    "forbidden",
		message: "The setup code is missing or not valid. Find it in the server log.",
	}
	errBadInviteCode = &apiError{
		status:  http.StatusForbidden,
		code:    "forbidden",
		message: "The invite code is not valid or has expired.",
	}
	errAdminOnly = &apiError{
		status:  http.StatusForbidden,
		code:    "forbidden",
		message: "Only an administrator can do this.",
	}
	errUsernameTaken = &apiError{status: http.StatusConflict, code: "conflict", message: "That username is already taken."}
)

// tooManyAttempts is the 429 for a sign-in, setup or invite attempt that came
// too soon, with the seconds to wait in Retry-After.
func tooManyAttempts(wait time.Duration) *apiError {
	secs := max(1, int((wait+time.Second-1)/time.Second))
	return &apiError{
		status:  http.StatusTooManyRequests,
		code:    "rate_limited",
		message: "Too many failed attempts. Try again in " + strconv.Itoa(secs) + " seconds.",
		header:  http.Header{"Retry-After": {strconv.Itoa(secs)}},
	}
}

// inputError turns a validation failure into a 400 with its own message.
func inputError(err error) error {
	var in auth.InputError
	if errors.As(err, &in) {
		return badRequest(in.Error())
	}
	return internalError(err)
}

// ---- sessions ----

type principal struct {
	user      models.User
	tokenHash []byte
}

type principalKey struct{}

// principalFrom returns who the request is signed in as. Only handlers
// registered with handle or admin run with one.
func principalFrom(r *http.Request) *principal {
	p, _ := r.Context().Value(principalKey{}).(*principal)
	return p
}

// bearerToken returns the token of an "Authorization: Bearer <token>" header.
// Tokens are never taken from the URL, where they would reach proxy logs.
func bearerToken(r *http.Request) (string, bool) {
	scheme, token, ok := strings.Cut(r.Header.Get("Authorization"), " ")
	token = strings.TrimSpace(token)
	if !ok || !strings.EqualFold(scheme, "Bearer") || token == "" {
		return "", false
	}
	return token, true
}

// requireSession runs h only for a request with a live session. It answers 401
// with code unauthorized when there is no token and session_expired when the
// token is unknown, revoked or expired, before anything else about the
// request is read. pattern is the route h is registered for.
//
// It is also where two-step verification is required for admins: an admin whom
// the policy restricts gets 403 mfa_enrollment_required unless the route is one of
// restrictedAdminRoutes. The role and whether two-step verification is on were
// read with the session, so the decision is made on one consistent read.
func (a *Router) requireSession(pattern string, h handlerFunc) handlerFunc {
	return func(w http.ResponseWriter, r *http.Request) error {
		token, ok := bearerToken(r)
		if !ok {
			return errUnauthorized
		}
		hash := auth.HashToken(token)
		now := a.now()
		user, info, err := a.store.GetSession(hash, now)
		if errors.Is(err, sql.ErrNoRows) {
			return errSessionExpired
		}
		if err != nil {
			return internalError(err)
		}
		if now.Sub(info.LastUsedAt) >= sessionTouchInterval {
			if err := a.store.TouchSession(hash, now, now.Add(sessionTTL)); err != nil {
				a.logger.Warn("could not record session use", "request_id", infoFrom(r).id, "error", err)
			}
		}
		user = a.withPolicy(user)
		if user.MFAEnrollmentRequired && !restrictedAdminRoutes[pattern] {
			return errMFAEnrollmentRequired
		}
		ctx := context.WithValue(r.Context(), principalKey{}, &principal{user: user, tokenHash: hash})
		return h(w, r.WithContext(ctx))
	}
}

func (a *Router) requireAdmin(h handlerFunc) handlerFunc {
	return func(w http.ResponseWriter, r *http.Request) error {
		if principalFrom(r).user.Role != models.RoleAdmin {
			return errAdminOnly
		}
		return h(w, r)
	}
}

// sessionBody is the reply of setup, login and register.
type sessionBody struct {
	Token     string      `json:"token"`
	ExpiresAt time.Time   `json:"expires_at"`
	User      models.User `json:"user"`
}

// issueSession opens a session for user and replies with its token, the only
// time the token exists outside the client. The reply is not cacheable.
func (a *Router) issueSession(w http.ResponseWriter, r *http.Request, status int, user models.User, deviceName string) error {
	_, err := a.issueSessionWith(w, r, status, user, deviceName, func(s db.NewSession) (bool, error) {
		return true, a.store.CreateSession(s)
	})
	return err
}

// issuePasswordSession is issueSession for a sign-in that had the password and
// nothing else. The session is stored only while the account does not have
// two-step verification on, checked at the moment of the insert, because the
// password check takes long enough for the account to turn it on meanwhile. It
// reports false, and has replied nothing, when the account has it on now. When
// the password hash is no longer passwordHash it stores nothing and returns
// db.ErrPasswordChanged.
func (a *Router) issuePasswordSession(w http.ResponseWriter, r *http.Request, user models.User, passwordHash, deviceName string) (bool, error) {
	return a.issueSessionWith(w, r, http.StatusOK, user, deviceName, func(s db.NewSession) (bool, error) {
		return a.store.CreatePasswordSession(s, passwordHash)
	})
}

func (a *Router) issueSessionWith(w http.ResponseWriter, r *http.Request, status int, user models.User, deviceName string,
	create func(db.NewSession) (bool, error)) (bool, error) {
	si, err := a.prepareSession(r, deviceName)
	if err != nil {
		return false, err
	}
	si.row.UserID = user.ID
	stored, err := create(si.row)
	if errors.Is(err, db.ErrPasswordChanged) {
		return false, err
	}
	if err != nil {
		return false, internalError(err)
	}
	if !stored {
		return false, nil
	}
	return true, a.replySession(w, r, status, user, si)
}

// pendingSession is a session a sign-in is about to store: the token that only
// the client will have, and the row that holds its hash.
type pendingSession struct {
	token   string
	expires time.Time
	row     db.NewSession // without its user, which the sign-in knows best
}

// prepareSession makes the token and the row of a new session, and purges the
// sessions that have expired, without storing anything.
func (a *Router) prepareSession(r *http.Request, deviceName string) (pendingSession, error) {
	token, hash, err := auth.NewToken()
	if err != nil {
		return pendingSession{}, internalError(err)
	}
	now := a.now()
	if err := a.store.PurgeSessions(now); err != nil {
		a.logger.Warn("could not purge expired sessions", "request_id", infoFrom(r).id, "error", err)
	}
	expires := now.Add(sessionTTL)
	return pendingSession{token: token, expires: expires,
		row: db.NewSession{TokenHash: hash, DeviceName: deviceName, CreatedAt: now, ExpiresAt: expires}}, nil
}

// replySession answers a sign-in with the session's token. The reply says whether
// the policy restricts this account right now, so the app can go straight to
// setting up two-step verification.
func (a *Router) replySession(w http.ResponseWriter, r *http.Request, status int, user models.User, si pendingSession) error {
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, status, sessionBody{Token: si.token, ExpiresAt: si.expires, User: a.withPolicy(user)})
}

// ---- rate limiting ----

// attempt is a sign-in, setup or invite attempt that has claimed a slot in
// the limiters. The slot is claimed before the slow password check, so
// parallel guesses cannot all slip through. It stays used when the attempt
// fails; refund returns it when the attempt was not a wrong guess.
type attempt struct {
	a    *Router
	ip   string
	user string
}

// beginAttempt claims a slot for the client address and, when username is not
// empty, for that username (compared without regard to case, and whether or
// not the account exists). It returns the 429 error when either is used up.
func (a *Router) beginAttempt(r *http.Request, username string) (*attempt, error) {
	t := &attempt{a: a, ip: auth.RequestKey(r, a.trustedProxies)}
	if wait := a.ipLimiter.Allow(t.ip); wait > 0 {
		a.logger.Warn("sign-in attempts blocked for an address", "request_id", infoFrom(r).id, "remote_ip", t.ip)
		return nil, tooManyAttempts(wait)
	}
	if username != "" {
		key := strings.ToLower(username)
		if wait := a.userLimiter.Allow(key); wait > 0 {
			a.ipLimiter.Refund(t.ip)
			a.logger.Warn("sign-in attempts blocked for an account", "request_id", infoFrom(r).id, "remote_ip", t.ip)
			return nil, tooManyAttempts(wait)
		}
		t.user = key
	}
	return t, nil
}

// refund gives the slots back: the attempt succeeded, or was not a guess at all.
func (t *attempt) refund() {
	if t.user != "" {
		t.a.userLimiter.Refund(t.user)
	}
	t.a.ipLimiter.Refund(t.ip)
}

// ---- handlers ----

type credentials struct {
	Username   string `json:"username"`
	Password   string `json:"password"`
	DeviceName string `json:"device_name"`
}

// validateDeviceName trims and checks the optional device name.
func validateDeviceName(s string) (string, error) {
	s = strings.TrimSpace(s)
	if utf8.RuneCountInString(s) > maxDeviceNameRunes {
		return "", badRequest("The device name must be at most 100 characters.")
	}
	return s, nil
}

// setupGate holds the one-time setup code. It is in memory only: it is made
// at startup, logged once, and gone as soon as it is used.
type setupGate struct {
	mu   sync.Mutex
	code string
}

// consume checks guess against the code in constant time and, when it
// matches, runs create under the lock. The code is burned when create
// succeeds or finds an admin already there, and kept when create reports a
// bad request so the person can fix their input and try again.
func (g *setupGate) consume(guess string, create func() error) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !auth.CodesEqual(g.code, guess) {
		return errBadSetupCode
	}
	err := create()
	if err == nil || errors.Is(err, db.ErrSetupDone) {
		g.code = ""
	}
	if errors.Is(err, db.ErrSetupDone) {
		return errBadSetupCode
	}
	return err
}

// setupAdmin creates the first admin. It is the only way to get an account on
// a server that has none, and it needs the code the server logged at startup,
// so someone else on the network cannot claim the admin account first.
func (a *Router) setupAdmin(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		credentials
		Code string `json:"code"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	att, err := a.beginAttempt(r, "")
	if err != nil {
		return err
	}
	var user models.User
	var device string
	err = a.setup.consume(body.Code, func() error {
		if err := auth.ValidateUsername(body.Username); err != nil {
			return inputError(err)
		}
		if err := auth.ValidatePassword(body.Password); err != nil {
			return inputError(err)
		}
		var err error
		if device, err = validateDeviceName(body.DeviceName); err != nil {
			return err
		}
		hash, err := a.hasher.Hash(r.Context(), body.Password)
		if err != nil {
			return internalError(err)
		}
		user, err = a.store.CreateFirstAdmin(body.Username, hash, a.now())
		return err
	})
	if errors.Is(err, errBadSetupCode) {
		return err // a wrong guess keeps its slot
	}
	att.refund() // a right code, or a request that was not a guess
	var ae *apiError
	switch {
	case err == nil:
	case errors.As(err, &ae):
		return err
	case errors.Is(err, db.ErrUserExists):
		return errUsernameTaken
	default:
		return internalError(err)
	}
	a.logger.Info("admin account created through setup", "request_id", infoFrom(r).id)
	return a.issueSession(w, r, http.StatusCreated, user, device)
}

// login exchanges a username and password for a session token.
func (a *Router) login(w http.ResponseWriter, r *http.Request) error {
	var body credentials
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if body.Username == "" || body.Password == "" {
		return badRequest("Enter a username and a password.")
	}
	if len(body.Username) > maxUsernameBytes || len(body.Password) > maxPasswordBytes {
		return badRequest("The username or the password is too long.")
	}
	device, err := validateDeviceName(body.DeviceName)
	if err != nil {
		return err
	}
	att, err := a.beginAttempt(r, body.Username)
	if err != nil {
		return err
	}

	user, hash, stale, err := a.checkPassword(r, body.Username, body.Password)
	if err != nil {
		return err
	}
	att.refund()
	err = a.passwordStep(w, r, user, hash, device)
	if errors.Is(err, db.ErrPasswordChanged) {
		// The stored hash changed after it was read, as when another sign-in
		// upgraded it: the password counts if it matches the hash stored now.
		if user, hash, stale, err = a.checkPassword(r, body.Username, body.Password); err != nil {
			return err
		}
		err = a.passwordStep(w, r, user, hash, device)
	}
	if errors.Is(err, db.ErrPasswordChanged) {
		return a.signInFailed(r)
	}
	if err != nil {
		return err
	}
	if stale {
		a.rehash(r, user.ID, hash, body.Password)
	}
	return nil
}

// checkPassword reads the account called username and checks password against
// its stored hash. It returns the hash it checked against, and whether that
// hash was made with older parameters.
func (a *Router) checkPassword(r *http.Request, username, password string) (models.User, string, bool, error) {
	user, hash, err := a.store.GetUserCredentials(username)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		// Do the same work as for a wrong password, so timing does not tell
		// a name that exists from one that does not.
		if err := a.hasher.VerifyDummy(r.Context(), password); err != nil {
			return models.User{}, "", false, internalError(err)
		}
		return models.User{}, "", false, a.signInFailed(r)
	case err != nil:
		return models.User{}, "", false, internalError(err)
	}
	ok, stale, err := a.hasher.Verify(r.Context(), hash, password)
	if err != nil {
		return models.User{}, "", false, internalError(err)
	}
	if !ok || user.Disabled {
		return models.User{}, "", false, a.signInFailed(r)
	}
	return user, hash, stale, nil
}

// passwordStep ends a sign-in whose password checked out against passwordHash:
// with a session, or, for an account with two-step verification on, with the
// challenge for its code. It returns db.ErrPasswordChanged, having replied
// nothing, when the stored hash is no longer passwordHash.
func (a *Router) passwordStep(w http.ResponseWriter, r *http.Request, user models.User, passwordHash, device string) error {
	if !user.MFAEnabled {
		issued, err := a.issuePasswordSession(w, r, user, passwordHash, device)
		if err != nil || issued {
			return err
		}
		// Two-step verification was turned on after the account was read, while
		// the password was being checked. The password is not enough any more.
	}
	// The password is the first step only: no session until the code.
	return a.mfaChallengeFor(w, r, user, passwordHash, device)
}

func (a *Router) signInFailed(r *http.Request) error {
	a.logger.Warn("sign-in failed", "request_id", infoFrom(r).id, "remote_ip", auth.RequestKey(r, a.trustedProxies))
	return errInvalidCredentials
}

// rehash stores a new hash of a password that just verified against oldHash, a
// hash made with older parameters, unless the password changed since. It is
// best effort.
func (a *Router) rehash(r *http.Request, userID int64, oldHash, password string) {
	hash, err := a.hasher.Hash(r.Context(), password)
	if err == nil {
		err = a.store.UpgradePasswordHash(userID, oldHash, hash)
	}
	if err != nil && !errors.Is(err, db.ErrPasswordChanged) {
		a.logger.Warn("could not upgrade a password hash", "request_id", infoFrom(r).id, "error", err)
	}
}

// register creates an account from an invite code and signs it in.
func (a *Router) register(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		credentials
		InviteCode string `json:"invite_code"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if err := auth.ValidateUsername(body.Username); err != nil {
		return inputError(err)
	}
	if err := auth.ValidatePassword(body.Password); err != nil {
		return inputError(err)
	}
	device, err := validateDeviceName(body.DeviceName)
	if err != nil {
		return err
	}
	att, err := a.beginAttempt(r, "")
	if err != nil {
		return err
	}
	hash, err := a.hasher.Hash(r.Context(), body.Password)
	if err != nil {
		return internalError(err)
	}
	user, err := a.store.RedeemInvite(auth.HashCode(body.InviteCode), body.Username, hash, a.now())
	switch {
	case errors.Is(err, db.ErrInviteInvalid):
		return errBadInviteCode // a wrong guess keeps its slot
	case errors.Is(err, db.ErrUserExists):
		att.refund()
		return errUsernameTaken
	case err != nil:
		return internalError(err)
	}
	att.refund()
	return a.issueSession(w, r, http.StatusCreated, user, device)
}

// logout ends the session the request was made with.
func (a *Router) logout(w http.ResponseWriter, r *http.Request) error {
	if err := a.store.DeleteSession(principalFrom(r).tokenHash); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (a *Router) me(w http.ResponseWriter, r *http.Request) error {
	return writeJSON(w, r, http.StatusOK, principalFrom(r).user)
}

// changePassword sets a new password for the signed-in user and ends their
// other sessions, so a device that was lost or shared is signed out.
func (a *Router) changePassword(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Current string `json:"current_password"`
		New     string `json:"new_password"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if err := auth.ValidatePassword(body.New); err != nil {
		return inputError(err)
	}
	if len(body.Current) > maxPasswordBytes {
		return badRequest("The password is too long.")
	}
	p := principalFrom(r)
	// Guessing the current password through a stolen session counts like any
	// other guess, against the same limits as sign-in.
	att, err := a.beginAttempt(r, p.user.Username)
	if err != nil {
		return err
	}
	_, hash, err := a.store.GetUserCredentials(p.user.Username)
	if err != nil {
		return internalError(err)
	}
	ok, _, err := a.hasher.Verify(r.Context(), hash, body.Current)
	if err != nil {
		return internalError(err)
	}
	if !ok {
		return errWrongCurrentPassword
	}
	att.refund()
	newHash, err := a.hasher.Hash(r.Context(), body.New)
	if err != nil {
		return internalError(err)
	}
	if err := a.store.SetPassword(p.user.ID, newHash, p.tokenHash); err != nil {
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}
