package mfa

import "fmt"

// KeyUsage is what CheckStartup needs from the database: how many accounts have
// two-step verification on, by key id. *db.DB implements it.
type KeyUsage interface {
	MFAKeyUsage() (map[string]int, error)
}

// refusal is the error CheckStartup returns. It carries the whole message the
// operator reads, and unwraps to the cause.
type refusal struct {
	msg   string
	cause error
}

func (r *refusal) Error() string { return r.msg }
func (r *refusal) Unwrap() error { return r.cause }

func accounts(n int) string {
	if n == 1 {
		return "1 account has"
	}
	return fmt.Sprintf("%d accounts have", n)
}

// CheckStartup is the fail-closed check the server runs before it listens. If
// any account has two-step verification on, the key that opens its secret must
// be available, or the server refuses to start: a server that cannot check the
// second step must not be one that skips it. It looks at the key ids the
// accounts were sealed with, so a different key than the one used to enrol is
// caught here too, with one message, instead of locking people out one by one.
//
// With nobody enrolled it passes whatever the key, so a server that never uses
// two-step verification is not affected. A database error is an error: an
// unreadable table must not look like "nobody enrolled". Neither a key nor a
// key id appears in the message.
func CheckStartup(store KeyUsage, keys *Keys) error {
	usage, err := store.MFAKeyUsage()
	if err != nil {
		return fmt.Errorf("check which accounts use two-step verification: %w", err)
	}
	total := 0
	for _, n := range usage {
		total += n
	}
	if total == 0 {
		return nil
	}
	const recovery = "Restore the key from a backup. If it is lost for good, run `tempo admin reset-mfa --all` once: " +
		"it clears every enrolment and signs those accounts out, and each person enrols again. " +
		"The server will not start until then, because it would otherwise let these accounts sign in with the password alone."

	ring, err := keys.Ring()
	if err != nil {
		return &refusal{
			msg: fmt.Sprintf("%s two-step verification on, but the key that opens the authenticator secrets was not found "+
				"(looked at TEMPO_MFA_KEY, TEMPO_MFA_KEY_FILE and %s). %s", accounts(total), keys.Path(), recovery),
			cause: err,
		}
	}
	lost := 0
	for id, n := range usage {
		if !ring.Knows(id) {
			lost += n
		}
	}
	if lost > 0 {
		return &refusal{
			msg: fmt.Sprintf("%s two-step verification on with a key that is not the one this server was given "+
				"(TEMPO_MFA_KEY, TEMPO_MFA_KEY_FILE or %s is a different key than the one used to enrol). %s",
				accounts(lost), keys.Path(), recovery),
			cause: ErrUnknownKey,
		}
	}
	return nil
}
