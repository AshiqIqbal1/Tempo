package api

import (
	"database/sql"
	"errors"
	"net/http"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var (
	errUserNotFound   = notFound("User not found.")
	errInviteNotFound = notFound("Invite not found.")
	errLastAdmin      = &apiError{
		status:  http.StatusConflict,
		code:    "conflict",
		message: "This is the last enabled administrator account, so it cannot be deleted or disabled.",
	}
	errOwnPassword = &apiError{
		status:  http.StatusForbidden,
		code:    "forbidden",
		message: "Change your own password with your current password, in POST /me/password.",
	}
)

// accountChangeRefusedMsg is the log message of an account change refused for
// its step-up password.
const accountChangeRefusedMsg = "an administrator's account change was refused"

// stepUpFor asks for the acting admin's password, with the refusal logged as
// accountChangeRefusedMsg: the action (create_admin or set_password), the acting
// admin, the target (0 when there is none yet), the reason and the client
// address, and no password.
func (a *Router) stepUpFor(r *http.Request, action string, targetID int64, password string) error {
	p := principalFrom(r)
	return a.confirmActingAdmin(r, p, password, func(reason string, err error) error {
		a.logger.Warn(accountChangeRefusedMsg, "request_id", infoFrom(r).id, "action", action, "reason", reason,
			"admin_id", p.user.ID, "user_id", targetID, "remote_ip", auth.RequestKey(r, a.trustedProxies))
		return err
	})
}

// validRole returns role, or the default user role when it is empty.
func validRole(role string) (string, error) {
	switch role {
	case "":
		return models.RoleUser, nil
	case models.RoleUser, models.RoleAdmin:
		return role, nil
	}
	return "", badRequest(`The role must be "user" or "admin".`)
}

func (a *Router) listUsers(w http.ResponseWriter, r *http.Request) error {
	users, err := a.store.ListUsers()
	if err != nil {
		return internalError(err)
	}
	for i := range users {
		users[i].User = a.withPolicy(users[i].User)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(users))
}

// createUser is POST /users. An admin account needs the acting admin's own
// password in "admin_password" (not the new account's), because an admin is the
// one thing a stolen admin session could make that it holds the password of. A
// regular user needs nothing more.
func (a *Router) createUser(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		credentials
		Role          string `json:"role"`
		AdminPassword string `json:"admin_password"`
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
	role, err := validRole(body.Role)
	if err != nil {
		return err
	}
	if role == models.RoleAdmin {
		if err := a.stepUpFor(r, "create_admin", 0, body.AdminPassword); err != nil {
			return err
		}
	}
	hash, err := a.hasher.Hash(r.Context(), body.Password)
	if err != nil {
		return internalError(err)
	}
	user, err := a.store.CreateUser(body.Username, hash, role, a.now())
	if errors.Is(err, db.ErrUserExists) {
		return errUsernameTaken
	}
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusCreated, a.withPolicy(user))
}

// updateUser disables or enables an account, or sets a new password for it,
// which ends its sessions and its sign-ins waiting for a code. An admin's own
// password is refused here: it needs the current one, in changePassword. Setting
// another account's password needs the acting admin's own password in
// "admin_password" (not the new one), because a session that could set a password it knows could use it to
// reset anyone's two-step verification. Disabling and enabling need nothing more.
// The password is checked before anything is changed, so a refused request
// changes nothing.
func (a *Router) updateUser(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "User")
	if err != nil {
		return err
	}
	var body struct {
		Disabled      *bool   `json:"disabled"`
		Password      *string `json:"password"`
		AdminPassword string  `json:"admin_password"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		return err
	}
	if body.Disabled == nil && body.Password == nil {
		return badRequest(`The request must set "disabled" or "password".`)
	}
	if body.Password != nil {
		if id == principalFrom(r).user.ID {
			return errOwnPassword
		}
		if err := auth.ValidatePassword(*body.Password); err != nil {
			return inputError(err)
		}
	}
	if _, err := a.store.GetUser(id); errors.Is(err, sql.ErrNoRows) {
		return errUserNotFound
	} else if err != nil {
		return internalError(err)
	}
	if body.Password != nil {
		if err := a.stepUpFor(r, "set_password", id, body.AdminPassword); err != nil {
			return err
		}
	}
	if body.Disabled != nil {
		err := a.store.SetUserDisabled(id, *body.Disabled, a.now())
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return errUserNotFound
		case errors.Is(err, db.ErrLastAdmin):
			return errLastAdmin
		case err != nil:
			return internalError(err)
		}
	}
	if body.Password != nil {
		hash, err := a.hasher.Hash(r.Context(), *body.Password)
		if err != nil {
			return internalError(err)
		}
		if err := a.store.SetPassword(id, hash, nil); err != nil {
			return internalError(err)
		}
	}
	user, err := a.store.GetUser(id)
	if errors.Is(err, sql.ErrNoRows) {
		return errUserNotFound
	}
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, a.withPolicy(user))
}

// deleteUser deletes an account. Its sessions end at once, and the playlists it
// owns are deleted with it; GET /users reports how many there are, for the
// confirmation a client shows first.
func (a *Router) deleteUser(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "User")
	if err != nil {
		return err
	}
	switch err := a.store.DeleteUser(id); {
	case errors.Is(err, sql.ErrNoRows):
		return errUserNotFound
	case errors.Is(err, db.ErrLastAdmin):
		return errLastAdmin
	case err != nil:
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (a *Router) listInvites(w http.ResponseWriter, r *http.Request) error {
	invites, err := a.store.ListInvites(a.now())
	if err != nil {
		return internalError(err)
	}
	return writeJSON(w, r, http.StatusOK, nonNil(invites))
}

// createInvite makes a one-time code that lets one person create a regular
// account. Admin accounts come only from setup or POST /users. The code is in
// the reply and nowhere else: only its hash is stored.
func (a *Router) createInvite(w http.ResponseWriter, r *http.Request) error {
	code, err := auth.NewCode()
	if err != nil {
		return internalError(err)
	}
	now := a.now()
	invite, err := a.store.CreateInvite(db.NewInvite{
		CodeHash: auth.HashCode(code), Role: models.RoleUser, CreatedBy: principalFrom(r).user.ID,
		CreatedAt: now, ExpiresAt: now.Add(inviteTTL),
	})
	if err != nil {
		return internalError(err)
	}
	w.Header().Set("Cache-Control", "no-store")
	return writeJSON(w, r, http.StatusCreated, struct {
		ID        int64     `json:"id"`
		Code      string    `json:"code"`
		Role      string    `json:"role"`
		CreatedAt time.Time `json:"created_at"`
		ExpiresAt time.Time `json:"expires_at"`
	}{invite.ID, code, invite.Role, invite.CreatedAt, invite.ExpiresAt})
}

func (a *Router) deleteInvite(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r, "id", "Invite")
	if err != nil {
		return err
	}
	switch err := a.store.DeleteInvite(id); {
	case errors.Is(err, sql.ErrNoRows):
		return errInviteNotFound
	case err != nil:
		return internalError(err)
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}
