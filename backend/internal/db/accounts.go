package db

import (
	"database/sql"
	"errors"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	sqlite3 "modernc.org/sqlite/lib"
)

var (
	// ErrUserExists is returned when a username is taken. Usernames compare
	// without regard to case.
	ErrUserExists = errors.New("username already taken")
	// ErrSetupDone is returned by CreateFirstAdmin when an admin exists.
	ErrSetupDone = errors.New("an admin account already exists")
	// ErrLastAdmin is returned when deleting or disabling an account would
	// leave no enabled admin.
	ErrLastAdmin = errors.New("this is the last enabled admin account")
	// ErrInviteInvalid is returned when an invite code is unknown, used or expired.
	ErrInviteInvalid = errors.New("invite code is not valid")
)

// userColumns are the columns an insert returns and every read starts with.
const userColumns = "id, username, role, created_at, disabled_at"

// mfaOn is a select expression that says whether an account has two-step
// verification on, for the row of the users table that goes by alias. An
// enrolment that was started and not confirmed does not count.
func mfaOn(alias string) string {
	return "EXISTS (SELECT 1 FROM user_mfa m WHERE m.user_id = " + alias + ".id AND m.confirmed_at IS NOT NULL)"
}

type rowScanner interface{ Scan(dest ...any) error }

func scanUser(r rowScanner, extra ...any) (models.User, error) {
	var (
		u        models.User
		created  int64
		disabled sql.NullInt64
	)
	err := r.Scan(append([]any{&u.ID, &u.Username, &u.Role, &created, &disabled}, extra...)...)
	u.CreatedAt = time.Unix(created, 0).UTC()
	u.Disabled = disabled.Valid
	return u, err
}

// scanAccount is scanUser for a row that also selects mfaOn right after the
// user columns, so that the user it returns knows whether two-step verification
// is on. extra are the columns after that.
func scanAccount(r rowScanner, extra ...any) (models.User, error) {
	var on bool
	u, err := scanUser(r, append([]any{&on}, extra...)...)
	u.MFAEnabled = on
	return u, err
}

func isUnique(err error) bool { return sqliteCode(err) == sqlite3.SQLITE_CONSTRAINT_UNIQUE }

// insertUser adds an account inside tx.
func insertUser(tx *sql.Tx, username, passwordHash, role string, now time.Time) (models.User, error) {
	u, err := scanUser(tx.QueryRow(`
		INSERT INTO users (username, password_hash, role, created_at)
		VALUES (?, ?, ?, ?)
		RETURNING `+userColumns, username, passwordHash, role, now.Unix()))
	if isUnique(err) {
		return models.User{}, ErrUserExists
	}
	return u, err
}

// CreateUser adds an account. passwordHash is the encoded argon2id hash.
// It returns ErrUserExists if the username is taken.
func (db *DB) CreateUser(username, passwordHash, role string, now time.Time) (models.User, error) {
	var u models.User
	err := db.inTx(func(tx *sql.Tx) (err error) {
		u, err = insertUser(tx, username, passwordHash, role, now)
		return err
	})
	if err != nil {
		return models.User{}, err
	}
	return u, nil
}

// HasAdmin reports whether any admin account exists, enabled or not.
func (db *DB) HasAdmin() (bool, error) {
	var has bool
	err := db.read.QueryRow("SELECT EXISTS (SELECT 1 FROM users WHERE role = 'admin')").Scan(&has)
	return has, err
}

// CreateFirstAdmin creates the admin account of a server that has none, and
// hands it every playlist the single-user releases created (the ones of kind
// 'user' that have no owner yet), with their entries untouched. It returns
// ErrSetupDone if an admin exists, so of any number of concurrent calls
// exactly one succeeds.
func (db *DB) CreateFirstAdmin(username, passwordHash string, now time.Time) (models.User, error) {
	var u models.User
	err := db.inTx(func(tx *sql.Tx) (err error) {
		var exists bool
		if err := tx.QueryRow("SELECT EXISTS (SELECT 1 FROM users WHERE role = 'admin')").Scan(&exists); err != nil {
			return err
		}
		if exists {
			return ErrSetupDone
		}
		if u, err = insertUser(tx, username, passwordHash, models.RoleAdmin, now); err != nil {
			return err
		}
		_, err = tx.Exec("UPDATE playlists SET owner_id = ? WHERE kind = 'user' AND owner_id IS NULL", u.ID)
		return err
	})
	if err != nil {
		return models.User{}, err
	}
	return u, nil
}

// GetUserCredentials returns the account with this username and its encoded
// password hash. It returns sql.ErrNoRows if there is none.
func (db *DB) GetUserCredentials(username string) (models.User, string, error) {
	var hash string
	u, err := scanAccount(db.read.QueryRow("SELECT "+userColumns+", "+mfaOn("users")+", password_hash FROM users WHERE username = ?", username), &hash)
	if err != nil {
		return models.User{}, "", err
	}
	return u, hash, nil
}

// GetUser returns the account with this id, or sql.ErrNoRows.
func (db *DB) GetUser(id int64) (models.User, error) {
	return scanAccount(db.read.QueryRow("SELECT "+userColumns+", "+mfaOn("users")+" FROM users WHERE id = ?", id))
}

// ListUsers returns every account, oldest first, with the number of
// playlists each owns.
func (db *DB) ListUsers() ([]models.UserListItem, error) {
	rows, err := db.read.Query(`
		SELECT u.id, u.username, u.role, u.created_at, u.disabled_at, ` + mfaOn("u") + `,
		       (SELECT COUNT(*) FROM playlists p WHERE p.owner_id = u.id)
		FROM users u
		ORDER BY u.id`)
	if err != nil {
		return nil, err
	}
	return collect(rows, func(rows *sql.Rows) (models.UserListItem, error) {
		var n int
		u, err := scanAccount(rows, &n)
		return models.UserListItem{User: u, PlaylistCount: n}, err
	})
}

// enabledAdmins counts the admins who are not disabled.
func enabledAdmins(tx *sql.Tx) (n int, err error) {
	err = tx.QueryRow("SELECT COUNT(*) FROM users WHERE role = 'admin' AND disabled_at IS NULL").Scan(&n)
	return n, err
}

// lockUser reads the role and state of an account inside tx.
func lockUser(tx *sql.Tx, id int64) (role string, disabled bool, err error) {
	var at sql.NullInt64
	err = tx.QueryRow("SELECT role, disabled_at FROM users WHERE id = ?", id).Scan(&role, &at)
	return role, at.Valid, err
}

// DeleteUser deletes an account with its sessions, invites, playlists and
// assistant conversations. It returns sql.ErrNoRows if there is no such
// account and ErrLastAdmin if it is the last enabled admin.
func (db *DB) DeleteUser(id int64) error {
	return db.inTx(func(tx *sql.Tx) error {
		role, disabled, err := lockUser(tx, id)
		if err != nil {
			return err
		}
		if role == models.RoleAdmin && !disabled {
			if n, err := enabledAdmins(tx); err != nil {
				return err
			} else if n <= 1 {
				return ErrLastAdmin
			}
		}
		_, err = tx.Exec("DELETE FROM users WHERE id = ?", id)
		return err
	})
}

// SetUserDisabled disables or enables an account. Disabling ends its
// sessions. It returns sql.ErrNoRows if there is no such account and
// ErrLastAdmin when disabling the last enabled admin.
func (db *DB) SetUserDisabled(id int64, disabled bool, now time.Time) error {
	return db.inTx(func(tx *sql.Tx) error {
		role, alreadyDisabled, err := lockUser(tx, id)
		if err != nil {
			return err
		}
		if !disabled {
			_, err := tx.Exec("UPDATE users SET disabled_at = NULL WHERE id = ?", id)
			return err
		}
		if role == models.RoleAdmin && !alreadyDisabled {
			if n, err := enabledAdmins(tx); err != nil {
				return err
			} else if n <= 1 {
				return ErrLastAdmin
			}
		}
		if _, err := tx.Exec("UPDATE users SET disabled_at = COALESCE(disabled_at, ?) WHERE id = ?", now.Unix(), id); err != nil {
			return err
		}
		_, err = tx.Exec("DELETE FROM sessions WHERE user_id = ?", id)
		return err
	})
}

// ErrPasswordChanged is returned when an account's password hash is not the one
// a sign-in checked the password against: the password changed meanwhile.
var ErrPasswordChanged = errors.New("db: the password changed")

// SetPassword replaces an account's password hash and, in the same transaction,
// ends every session of the account except keepSession (nil keeps none) and
// every sign-in of it that is waiting for its code. It returns sql.ErrNoRows if
// there is no such account.
func (db *DB) SetPassword(userID int64, passwordHash string, keepSession []byte) error {
	return db.inTx(func(tx *sql.Tx) error {
		res, err := tx.Exec("UPDATE users SET password_hash = ? WHERE id = ?", passwordHash, userID)
		if err != nil {
			return err
		}
		if n, err := res.RowsAffected(); err != nil {
			return err
		} else if n == 0 {
			return sql.ErrNoRows
		}
		if _, err := tx.Exec("DELETE FROM mfa_challenges WHERE user_id = ?", userID); err != nil {
			return err
		}
		return endSessions(tx, userID, keepSession)
	})
}

// UpgradePasswordHash replaces oldHash with newHash, a hash of the same password
// made with newer parameters. It changes nothing, and returns ErrPasswordChanged,
// when the stored hash is no longer oldHash, so it never brings back a password
// that was changed meanwhile.
func (db *DB) UpgradePasswordHash(userID int64, oldHash, newHash string) error {
	res, err := db.write.Exec("UPDATE users SET password_hash = ? WHERE id = ? AND password_hash = ?", newHash, userID, oldHash)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil {
		return err
	} else if n == 0 {
		return ErrPasswordChanged
	}
	return nil
}

// checkPasswordHash returns ErrPasswordChanged unless the account's stored
// password hash is passwordHash and the account is not disabled, inside tx, and
// sql.ErrNoRows if there is no such account.
func checkPasswordHash(tx *sql.Tx, userID int64, passwordHash string) error {
	var stored string
	var disabled sql.NullInt64
	if err := tx.QueryRow("SELECT password_hash, disabled_at FROM users WHERE id = ?", userID).Scan(&stored, &disabled); err != nil {
		return err
	}
	if stored != passwordHash || disabled.Valid {
		return ErrPasswordChanged
	}
	return nil
}

// NewSession is a session to store. TokenHash is the SHA-256 of the token;
// the token itself is never stored.
type NewSession struct {
	TokenHash  []byte
	UserID     int64
	DeviceName string
	CreatedAt  time.Time
	ExpiresAt  time.Time
}

// SessionInfo is what the middleware needs to know about a live session.
type SessionInfo struct {
	LastUsedAt time.Time
	ExpiresAt  time.Time
}

// CreateSession stores a session.
func (db *DB) CreateSession(s NewSession) error {
	_, err := db.write.Exec(`
		INSERT INTO sessions (token_hash, user_id, created_at, last_used_at, expires_at, device_name)
		VALUES (?, ?, ?, ?, ?, ?)`,
		s.TokenHash, s.UserID, s.CreatedAt.Unix(), s.CreatedAt.Unix(), s.ExpiresAt.Unix(), s.DeviceName)
	return err
}

// CreatePasswordSession stores the session of a sign-in that had only the
// password, and reports whether it did. It stores nothing, and reports false,
// when the account has two-step verification on, so a sign-in can never turn a
// password into a session for an account that needs a code. It returns
// ErrPasswordChanged, and stores nothing, when the account's password hash is no
// longer passwordHash, the one the sign-in checked the password against, or the
// account has been disabled since it was read.
//
// The checks and the insert are one transaction, and writes are serialised, so
// the insert lands either before a confirmation of two-step verification or a
// new password, which then end it with the other sessions, or after, and is
// refused. That closes the gap a sign-in has between reading the account and
// writing its session, which is as long as the password check.
func (db *DB) CreatePasswordSession(s NewSession, passwordHash string) (bool, error) {
	var n int64
	err := db.inTx(func(tx *sql.Tx) error {
		if err := checkPasswordHash(tx, s.UserID, passwordHash); err != nil {
			return err
		}
		res, err := tx.Exec(`
			INSERT INTO sessions (token_hash, user_id, created_at, last_used_at, expires_at, device_name)
			SELECT ?, ?, ?, ?, ?, ?
			WHERE NOT EXISTS (SELECT 1 FROM user_mfa WHERE user_id = ? AND confirmed_at IS NOT NULL)`,
			s.TokenHash, s.UserID, s.CreatedAt.Unix(), s.CreatedAt.Unix(), s.ExpiresAt.Unix(), s.DeviceName, s.UserID)
		if err != nil {
			return err
		}
		n, err = res.RowsAffected()
		return err
	})
	return n == 1, err
}

// GetSession returns the user a session belongs to. It returns sql.ErrNoRows
// when there is no such session, it has expired at now, or its user is
// disabled. The lookup is an indexed read that never waits for a writer.
func (db *DB) GetSession(tokenHash []byte, now time.Time) (models.User, SessionInfo, error) {
	var lastUsed, expires int64
	u, err := scanAccount(db.read.QueryRow(`
		SELECT u.id, u.username, u.role, u.created_at, u.disabled_at, `+mfaOn("u")+`, s.last_used_at, s.expires_at
		FROM sessions s
		JOIN users u ON u.id = s.user_id
		WHERE s.token_hash = ? AND s.expires_at > ? AND u.disabled_at IS NULL`,
		tokenHash, now.Unix()), &lastUsed, &expires)
	if err != nil {
		return models.User{}, SessionInfo{}, err
	}
	return u, SessionInfo{LastUsedAt: time.Unix(lastUsed, 0).UTC(), ExpiresAt: time.Unix(expires, 0).UTC()}, nil
}

// TouchSession records that a session was used and moves its expiry.
func (db *DB) TouchSession(tokenHash []byte, lastUsed, expires time.Time) error {
	_, err := db.write.Exec("UPDATE sessions SET last_used_at = ?, expires_at = ? WHERE token_hash = ?",
		lastUsed.Unix(), expires.Unix(), tokenHash)
	return err
}

// DeleteSession ends one session. A session that does not exist is not an error.
func (db *DB) DeleteSession(tokenHash []byte) error {
	_, err := db.write.Exec("DELETE FROM sessions WHERE token_hash = ?", tokenHash)
	return err
}

// PurgeSessions deletes the sessions that have expired at now.
func (db *DB) PurgeSessions(now time.Time) error {
	_, err := db.write.Exec("DELETE FROM sessions WHERE expires_at <= ?", now.Unix())
	return err
}

// NewInvite is an invite to store. CodeHash is the SHA-256 of the code.
type NewInvite struct {
	CodeHash  []byte
	Role      string
	CreatedBy int64
	CreatedAt time.Time
	ExpiresAt time.Time
}

func scanInvite(r rowScanner) (models.Invite, error) {
	var (
		inv                models.Invite
		created, expiresAt int64
	)
	err := r.Scan(&inv.ID, &inv.Role, &inv.CreatedBy, &created, &expiresAt)
	inv.CreatedAt = time.Unix(created, 0).UTC()
	inv.ExpiresAt = time.Unix(expiresAt, 0).UTC()
	return inv, err
}

const inviteColumns = "id, role, created_by, created_at, expires_at"

// CreateInvite stores an invite and drops the ones that have expired.
func (db *DB) CreateInvite(n NewInvite) (models.Invite, error) {
	var inv models.Invite
	err := db.inTx(func(tx *sql.Tx) (err error) {
		if _, err := tx.Exec("DELETE FROM invites WHERE expires_at <= ?", n.CreatedAt.Unix()); err != nil {
			return err
		}
		inv, err = scanInvite(tx.QueryRow(`
			INSERT INTO invites (code_hash, role, created_by, created_at, expires_at)
			VALUES (?, ?, ?, ?, ?)
			RETURNING `+inviteColumns, n.CodeHash, n.Role, n.CreatedBy, n.CreatedAt.Unix(), n.ExpiresAt.Unix()))
		return err
	})
	if err != nil {
		return models.Invite{}, err
	}
	return inv, nil
}

// ListInvites returns the invites that have not expired at now, oldest first.
func (db *DB) ListInvites(now time.Time) ([]models.Invite, error) {
	rows, err := db.read.Query("SELECT "+inviteColumns+" FROM invites WHERE expires_at > ? ORDER BY id", now.Unix())
	if err != nil {
		return nil, err
	}
	return collect(rows, func(rows *sql.Rows) (models.Invite, error) { return scanInvite(rows) })
}

// DeleteInvite revokes an invite. It returns sql.ErrNoRows if there is none.
func (db *DB) DeleteInvite(id int64) error {
	res, err := db.write.Exec("DELETE FROM invites WHERE id = ?", id)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err == nil && n == 0 {
		return sql.ErrNoRows
	}
	return nil
}

// RedeemInvite creates an account from an unexpired invite and uses the
// invite up, in one transaction: of any number of concurrent calls with the
// same code exactly one succeeds, and a call that fails (ErrUserExists, say)
// leaves the invite usable. It returns ErrInviteInvalid for a code that is
// unknown, used or expired at now.
func (db *DB) RedeemInvite(codeHash []byte, username, passwordHash string, now time.Time) (models.User, error) {
	var u models.User
	err := db.inTx(func(tx *sql.Tx) (err error) {
		var id int64
		var role string
		switch err := tx.QueryRow("SELECT id, role FROM invites WHERE code_hash = ? AND expires_at > ?", codeHash, now.Unix()).Scan(&id, &role); {
		case errors.Is(err, sql.ErrNoRows):
			return ErrInviteInvalid
		case err != nil:
			return err
		}
		if u, err = insertUser(tx, username, passwordHash, role, now); err != nil {
			return err
		}
		_, err = tx.Exec("DELETE FROM invites WHERE id = ?", id)
		return err
	})
	if err != nil {
		return models.User{}, err
	}
	return u, nil
}
