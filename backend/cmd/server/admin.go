package main

import (
	"bufio"
	"context"
	"database/sql"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/mfa"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const adminUsage = `usage: tempo admin reset-password [--password-file FILE] USERNAME
       tempo admin reset-mfa USERNAME
       tempo admin reset-mfa --unlock USERNAME
       tempo admin reset-mfa --all [--yes] [--force]

reset-password sets a new password for an account and signs it out everywhere.
The new password is read from FILE, or from the first line of standard input,
and never from the command line, where it would end up in the shell history.

  docker compose exec -T tempo tempo admin reset-password USERNAME < new-password.txt

reset-mfa turns two-step verification off for an account whose authenticator and
backup codes are lost, deletes its backup codes, and signs it out everywhere.
The account then signs in with its password alone and can set it up again. It
does not change any password.

  docker compose exec tempo tempo admin reset-mfa USERNAME

If the account was locked by wrong codes that its owner did not send, someone
has its password. Turning two-step verification off then leaves that someone
with the password alone, so run reset-password for the account as well.

reset-mfa --unlock USERNAME ends a lock caused by wrong codes and nothing else:
two-step verification, the backup codes and the sessions stay as they are. Use
it for a person who locked themselves out. If the codes were not theirs, see
the note above.

  docker compose exec tempo tempo admin reset-mfa --unlock USERNAME

reset-mfa --all does the reset for every account. Use it when the key that
protects the authenticator secrets is lost for good. It says how many accounts
it will reset and asks you to type yes; pass --yes to answer for it in a script.
If the key the server is given still opens every setup, the key is not lost and
resetting would remove them for nothing, so it refuses unless you also pass
--force.

  docker compose exec tempo tempo admin reset-mfa --all

Run these on the server with the same environment as the server (MUSIC_DIR,
DB_PATH).
`

// adminIO is everything the admin command touches outside the database, so a
// test can stand in for it.
type adminIO struct {
	stdin      io.Reader
	stdinIsTTY bool
	stdout     io.Writer
	stderr     io.Writer
	getenv     func(string) string
}

// adminCommand runs "tempo admin ..." and returns the process exit status.
func adminCommand(args []string, env adminIO) int {
	if len(args) > 0 {
		switch args[0] {
		case "reset-password":
			return resetPasswordCommand(args[1:], env)
		case "reset-mfa":
			return resetMFACommand(args[1:], env)
		}
	}
	fmt.Fprint(env.stderr, adminUsage)
	return 2
}

func resetPasswordCommand(args []string, env adminIO) int {
	fs := flag.NewFlagSet("tempo admin reset-password", flag.ContinueOnError)
	fs.SetOutput(env.stderr)
	fs.Usage = func() { fmt.Fprint(env.stderr, adminUsage) }
	passwordFile := fs.String("password-file", "", "read the new password from this file")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	if fs.NArg() != 1 {
		fs.Usage()
		return 2
	}
	username := fs.Arg(0)

	password, err := newPassword(env, *passwordFile)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: %v\n", err)
		return 2
	}

	// A password reset needs no key, so a bad key setting must not stop it.
	database, code := openAdminDatabase(env, withoutMFASettings(env.getenv))
	if database == nil {
		return code
	}
	defer database.Close()

	hasher := auth.NewHasher(auth.DefaultParams, 1)
	if err := auth.ResetPassword(context.Background(), database, hasher, username, password); err != nil {
		fmt.Fprintf(env.stderr, "tempo: %v\n", err)
		return 1
	}
	fmt.Fprintf(env.stdout, "Password changed for %s. Every session of that account was ended.\n", username)
	return 0
}

// resetMFACommand is the way back in for someone who lost their authenticator
// and their backup codes, and for a server whose key is lost: it needs a shell
// on the server, not a session. It never needs the key, so it works when the key
// is gone, and it prints nothing secret. --unlock ends a lock and nothing else.
func resetMFACommand(args []string, env adminIO) int {
	fs := flag.NewFlagSet("tempo admin reset-mfa", flag.ContinueOnError)
	fs.SetOutput(env.stderr)
	fs.Usage = func() { fmt.Fprint(env.stderr, adminUsage) }
	all := fs.Bool("all", false, "reset every account")
	unlock := fs.Bool("unlock", false, "end the lock of wrong codes on one account, and nothing else")
	yes := fs.Bool("yes", false, "with --all: do not ask for confirmation")
	force := fs.Bool("force", false, "with --all: reset even though the configured key opens every setup")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	username := strings.TrimSpace(fs.Arg(0))
	var usageOK bool
	switch {
	case *all:
		usageOK = !*unlock && fs.NArg() == 0
	default: // one account: a reset, or an unlock
		usageOK = !*yes && !*force && fs.NArg() == 1 && username != ""
	}
	if !usageOK {
		fs.Usage()
		return 2
	}

	// The two-step verification settings are hidden from the configuration check:
	// a lost key is what this command is for, a TEMPO_MFA_KEY_FILE that points at
	// the deleted file must not stop it, and neither must a policy value that
	// cannot be read (see adminPolicy).
	database, code := openAdminDatabase(env, withoutMFASettings(env.getenv))
	if database == nil {
		return code
	}
	defer database.Close()

	switch {
	case *all:
		return resetAllMFA(env, database, *yes, *force)
	case *unlock:
		return unlockMFA(env, database, username)
	}
	return resetOneMFA(env, database, username, adminPolicy(env))
}

// adminPolicy reports whether the server requires two-step verification of
// administrators, for the one line of advice reset-mfa gives. The server refuses
// to start on a value it cannot read, but this command is what an operator runs
// when something is already wrong, so it warns, reads the policy as unknown (not
// required) and goes on.
func adminPolicy(env adminIO) bool {
	const name = "TEMPO_MFA_REQUIRE_ADMIN"
	v := env.getenv(name)
	if v == "" {
		return false
	}
	on, err := config.ParseSwitch(name, v)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: warning: %v. This command ignores it, but the server will not start until it is fixed.\n", err)
		return false
	}
	return on
}

// adminAccount finds the account an admin command names. On failure it prints
// the reason and returns the exit status.
func adminAccount(env adminIO, database *db.DB, username string) (models.User, int) {
	user, _, err := database.GetUserCredentials(username)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		fmt.Fprintf(env.stderr, "tempo: no account named %q\n", username)
		return models.User{}, 1
	case err != nil:
		fmt.Fprintf(env.stderr, "tempo: look up account %q: %v\n", username, err)
		return models.User{}, 1
	}
	return user, 0
}

// resetOneMFA resets one account. requireAdmin is the server's policy: for an
// admin it adds the line that says they must set it up again before anything else.
func resetOneMFA(env adminIO, database *db.DB, username string, requireAdmin bool) int {
	user, code := adminAccount(env, database, username)
	if code != 0 {
		return code
	}
	had, err := database.ResetMFA(user.ID)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: reset two-step verification for %q: %v\n", username, err)
		return 1
	}
	if !had {
		fmt.Fprintf(env.stdout, "%s has no two-step verification set up. Nothing was changed.\n", user.Username)
		return 0
	}
	fmt.Fprintf(env.stdout, "Two-step verification was reset for %s. Every session of that account was ended, and it can sign in with its password alone and set it up again.\n", user.Username)
	if requireAdmin && user.Role == models.RoleAdmin {
		fmt.Fprintf(env.stdout, "Two-step verification is required for administrators on this server, so %s has to set it up again before using anything else.\n", user.Username)
	}
	fmt.Fprintf(env.stdout, "If this was done because of a lock from codes the person did not send, someone has their password: run `tempo admin reset-password %s` too.\n", user.Username)
	return 0
}

// unlockMFA ends the lock of wrong codes on one account and changes nothing
// else, so that a person who locked themselves out is let back in without
// losing the protection the lock was giving them.
func unlockMFA(env adminIO, database *db.DB, username string) int {
	user, code := adminAccount(env, database, username)
	if code != 0 {
		return code
	}
	had, err := database.ClearMFALock(user.ID)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: clear the two-step verification lock of %q: %v\n", username, err)
		return 1
	}
	if !had {
		fmt.Fprintf(env.stdout, "%s has no two-step verification set up. Nothing was changed.\n", user.Username)
		return 0
	}
	fmt.Fprintf(env.stdout, "The wrong-code lock on %s was cleared. Their two-step verification, backup codes and sessions were not touched.\n", user.Username)
	fmt.Fprintf(env.stdout, "If the lock came from codes the person did not send, someone has their password: run `tempo admin reset-password %s` too.\n", user.Username)
	return 0
}

// resetAllMFA clears every account's two-step verification. It cannot be undone,
// so it says how many accounts that is, refuses when the configured key shows
// that the key is not lost (unless force), and then asks for a typed yes (unless
// yes), before it deletes anything.
func resetAllMFA(env adminIO, database *db.DB, yes, force bool) int {
	n, err := database.MFAAccountCount()
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: count the accounts with two-step verification: %v\n", err)
		return 1
	}
	if n == 0 {
		fmt.Fprintln(env.stdout, "No account has two-step verification set up. Nothing was changed.")
		return 0
	}
	fmt.Fprintf(env.stdout, "This will turn off two-step verification for %d account%s, delete their backup codes and sign them out everywhere. Passwords are not changed.\n", n, plural(n))

	if !force && configuredKeyOpensEverySetup(env, database) {
		fmt.Fprintln(env.stderr, "tempo: the key this server is given opens every two-step verification setup, so the key is not lost "+
			"and the server can start with it. Resetting would remove them for nothing. "+
			"If you are sure anyway, run the command again with --force.")
		return 1
	}

	if !yes {
		if !env.stdinIsTTY {
			fmt.Fprintln(env.stderr, "tempo: there is no terminal to ask on, so nothing was changed. "+
				"Run it from a terminal and type yes, or pass --yes.")
			return 2
		}
		fmt.Fprint(env.stdout, "Type yes to continue: ")
		line, err := bufio.NewReader(env.stdin).ReadString('\n')
		if err != nil && !errors.Is(err, io.EOF) {
			fmt.Fprintf(env.stderr, "\ntempo: read the answer: %v\n", err)
			return 1
		}
		if !strings.HasSuffix(line, "\n") {
			fmt.Fprintln(env.stdout) // the answer did not end its line
		}
		if !strings.EqualFold(strings.TrimSpace(line), "yes") {
			fmt.Fprintln(env.stdout, "Nothing was changed.")
			return 1
		}
	}

	n, err = database.ResetAllMFA()
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: reset two-step verification: %v\n", err)
		return 1
	}
	if n == 0 {
		fmt.Fprintln(env.stdout, "No account has two-step verification set up. Nothing was changed.")
		return 0
	}
	fmt.Fprintf(env.stdout, "Two-step verification was reset for %d account%s. Their sessions were ended, and each can sign in with its password alone and set it up again.\n", n, plural(n))
	return 0
}

// configuredKeyOpensEverySetup reports whether the key the server would be given
// (TEMPO_MFA_KEY, TEMPO_MFA_KEY_FILE or the key file in the data folder) opens
// every finished setup, which is the check the server makes at startup: then the
// key is not lost. A setup that is not finished needs no key, so with none
// finished there is nothing a key could be needed for, and the answer is no. A
// configuration or key that cannot be read, or that is not the one the setups were
// made with, is a key that is lost. Nothing is created or printed.
func configuredKeyOpensEverySetup(env adminIO, database *db.DB) bool {
	usage, err := database.MFAKeyUsage()
	if err != nil {
		return false
	}
	finished := 0
	for _, n := range usage {
		finished += n
	}
	if finished == 0 {
		return false
	}
	cfg, err := config.Load(env.getenv) // with the key settings: that is the point
	if err != nil {
		return false
	}
	keys, err := mfa.NewKeys(mfa.KeysOptions{
		Supplied: cfg.MFAKey.Reveal(),
		Dir:      dataDir(cfg.DBPath),
		Logger:   slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	if err != nil {
		return false
	}
	return mfa.CheckStartup(database, keys) == nil
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// withoutMFASettings returns getenv with the two-step verification settings
// blanked: the key, which a lost key must not make unusable, and the policy for
// administrators, which a value that cannot be read must not either.
func withoutMFASettings(getenv func(string) string) func(string) string {
	return func(name string) string {
		switch name {
		case "TEMPO_MFA_KEY", "TEMPO_MFA_KEY_FILE", "TEMPO_MFA_REQUIRE_ADMIN":
			return ""
		}
		return getenv(name)
	}
}

// openAdminDatabase loads the configuration and opens the database for an admin
// command. On failure it prints the reason and returns a nil database and the
// exit status.
func openAdminDatabase(env adminIO, getenv func(string) string) (*db.DB, int) {
	cfg, err := config.Load(getenv)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: invalid configuration:\n  - %s\n", strings.ReplaceAll(err.Error(), "\n", "\n  - "))
		return nil, 2
	}
	database, err := db.New(cfg.DBPath)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: open database %q: %v\n", cfg.DBPath, err)
		return nil, 1
	}
	return database, 0
}

// newPassword reads the new password from the named file, or from the first
// line of standard input. It refuses to read from a terminal, where the typing
// would show on screen.
func newPassword(env adminIO, file string) (string, error) {
	if file != "" {
		return auth.ReadPasswordFile(file)
	}
	if env.stdinIsTTY {
		return "", errors.New("the new password is read from standard input or --password-file, not typed here: " +
			"pipe it in (tempo admin reset-password USERNAME < file) or pass --password-file")
	}
	line, err := bufio.NewReader(env.stdin).ReadString('\n')
	if err != nil && !errors.Is(err, io.EOF) {
		return "", fmt.Errorf("read the new password: %w", err)
	}
	return strings.TrimSuffix(strings.TrimSuffix(line, "\n"), "\r"), nil
}
