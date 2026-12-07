package api

import (
	"database/sql"
	"errors"
	"net/http"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Two-step verification required for administrators.
//
// The operator turns it on with TEMPO_MFA_REQUIRE_ADMIN, which is read once at
// startup, so it is constant for the life of a Router. It restricts an admin who
// has not set up two-step verification: every route but the ones in
// restrictedAdminRoutes (setting it up, reading its status, asking who they are
// and signing out) answers 403 mfa_enrollment_required.
//
// There is one place that decides, requireSession, and it decides on every
// request from what the request's own session lookup read: the role and whether
// two-step verification is on come out of the same SELECT that finds the session
// (see db.GetSession). So there is nothing to remember and nothing that can fall
// out of step with the confirmation of an enrolment. It covers a session that
// was open before the switch was turned on, a new session, the first admin made
// through setup, an admin created by another admin, and an account that was
// promoted after it signed in. Turning the switch off lifts it at once and
// changes no data. Regular users are never touched: the check starts with the role.

// resetRefusedMsg is the log message of a refused reset.
const resetRefusedMsg = "an administrator's two-step reset was refused"

var (
	errMFAEnrollmentRequired = &apiError{
		status:  http.StatusForbidden,
		code:    "mfa_enrollment_required",
		message: "Administrator accounts must use two-step verification. Set it up to continue.",
	}
	errMFARequiredByPolicy = &apiError{
		status:  http.StatusForbidden,
		code:    "mfa_required_by_policy",
		message: "This server requires administrators to use two-step verification, so it cannot be turned off.",
	}
	errResetOwnMFA = &apiError{
		status:  http.StatusForbidden,
		code:    "forbidden",
		message: "You cannot reset your own two-step verification this way: turning it off asks for a code, and a reset does not. Turn it off in your account settings, or ask another administrator.",
	}
	errNothingToReset = &apiError{
		status:  http.StatusConflict,
		code:    "mfa_not_enabled",
		message: "That account has no two-step verification set up, so there is nothing to reset. A setup that was started and not finished does not count.",
	}
)

// restrictedAdminRoutes are the routes an admin who must still set up two-step
// verification may call, by the pattern they are registered with: setting it up,
// reading the status of their own two-step verification (the app's screen for it
// opens with that, and the reply says what is required), asking who they are, and
// signing out. Every other route, present and future, is restricted, because a
// route is only exempt if it is on this list.
var restrictedAdminRoutes = map[string]bool{
	"GET /me":                                true,
	v1Pattern("GET /me"):                     true,
	"POST /logout":                           true,
	v1Pattern("POST /logout"):                true,
	v1Pattern("GET /me/mfa"):                 true,
	v1Pattern("POST /me/mfa/enroll"):         true,
	v1Pattern("POST /me/mfa/enroll/confirm"): true,
}

// mfaRequiredFor reports whether the policy covers this account: an admin, while
// the operator requires two-step verification for admins.
func (a *Router) mfaRequiredFor(u models.User) bool {
	return a.requireAdminMFA && u.Role == models.RoleAdmin
}

// mustEnroll reports whether the policy restricts this account right now: it
// covers it and two-step verification is not on.
func (a *Router) mustEnroll(u models.User) bool {
	return a.mfaRequiredFor(u) && !u.MFAEnabled
}

// withPolicy returns u as the API sends it: with mfa_enrollment_required set when
// the policy restricts it, and unset (so absent from the JSON) otherwise.
func (a *Router) withPolicy(u models.User) models.User {
	u.MFAEnrollmentRequired = a.mustEnroll(u)
	return u
}

// confirmActingAdmin is the check every sensitive admin action makes first: the acting
// admin's own password, asked again, so that a stolen admin session cannot do it
// silently. It is confirmPassword, with the two refusals that suggest a guessed
// password (a wrong one, and the sign-in limit) handed to refuse, which logs them
// in the caller's own words and returns the error to send. A missing or too long
// password is a plain 400 and is not logged. Resetting someone's two-step
// verification, making an admin account and setting a password through PATCH all
// use it, so they ask the same question, count guesses the same way and fail the
// same way.
func (a *Router) confirmActingAdmin(r *http.Request, p *principal, password string, refuse func(reason string, err error) error) error {
	err := a.confirmPassword(r, p, password)
	if err == nil {
		return nil
	}
	var limited *apiError
	switch {
	case err == errWrongPassword:
		return refuse("wrong_password", err)
	case errors.As(err, &limited) && limited.status == http.StatusTooManyRequests:
		return refuse("rate_limited", err)
	}
	return err
}

// mfaReset is POST /api/v1/users/{id}/mfa/reset: an administrator turns off
// someone's two-step verification, for a person who lost their authenticator and
// their backup codes. It needs the acting admin's own password, so that a stolen
// admin session cannot strip anyone's two-step verification silently, and it
// counts guesses at that password against the sign-in limits, like every other
// place that asks for a password. That holds only because a stolen session has no
// other way to get a password it knows: making an admin account (POST /users) and
// setting a password (PATCH /users/{id}) ask for the same password through
// confirmActingAdmin, and there is no route that promotes an existing account.
// It ends all of the target's sessions and
// changes nothing else about the account: not the password, not the role, not
// whether it is disabled. An account whose setup was never finished has nothing
// to reset.
//
// An admin cannot use it on their own account. Turning it off asks for the
// password and a code; a reset asks for the password only, so it would be a way
// around the code, and under the policy a way around turning it off being refused.
//
// The acting session's authority is checked again inside the transaction that
// does the reset (db.ResetMFAAs), because the password check takes time.
//
// Every refusal that suggests someone is misusing a session or guessing the
// password is logged at WARN, with the acting admin, the target and the reason.
func (a *Router) mfaReset(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "User")
	if err != nil {
		return err
	}
	var body struct {
		Password string `json:"password"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	p := principalFrom(r)
	refuse := func(reason string, err error) error {
		a.logger.Warn(resetRefusedMsg, "request_id", infoFrom(r).id, "reason", reason,
			"admin_id", p.user.ID, "user_id", id, "remote_ip", auth.RequestKey(r, a.trustedProxies))
		return err
	}
	ownAccount := func() error {
		if a.mfaRequiredFor(p.user) {
			return refuse("own_account", errMFARequiredByPolicy)
		}
		return refuse("own_account", errResetOwnMFA)
	}
	if id == p.user.ID {
		return ownAccount()
	}
	if err := a.confirmActingAdmin(r, p, body.Password, refuse); err != nil {
		return err
	}
	actor := db.AdminActor{UserID: p.user.ID, Session: p.tokenHash, NeedsMFA: a.requireAdminMFA}
	had, err := a.store.ResetMFAAs(actor, id, a.now())
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return errUserNotFound
	case errors.Is(err, db.ErrActorIsTarget):
		return ownAccount()
	case errors.Is(err, db.ErrActorGone):
		return refuse("session_ended", errSessionExpired)
	case errors.Is(err, db.ErrActorNotAdmin):
		return refuse("not_admin", errAdminOnly)
	case errors.Is(err, db.ErrActorMustEnroll):
		return refuse("must_enrol", errMFAEnrollmentRequired)
	case err != nil:
		return internalError(err)
	case !had:
		return errNothingToReset
	}
	a.logger.Info("two-step verification reset by an administrator",
		"request_id", infoFrom(r).id, "admin_id", p.user.ID, "user_id", id)
	w.WriteHeader(http.StatusNoContent)
	return nil
}
