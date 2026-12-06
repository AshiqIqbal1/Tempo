package main

import (
	"bufio"
	"context"
	"database/sql"
	"errors"
	"flag"
	"fmt"
	"io"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/auth"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

const adminUsage = `usage: tempo admin reset-password [--password-file FILE] USERNAME
       tempo admin reset-mfa USERNAME
       tempo admin reset-mfa --all

reset-password sets a new password for an account and signs it out everywhere.
The new password is read from FILE, or from the first line of standard input,
and never from the command line, where it would end up in the shell history.

  docker compose exec -T tempo tempo admin reset-password USERNAME < new-password.txt

reset-mfa turns two-step verification off for an account whose authenticator and
backup codes are lost, deletes its backup codes, and signs it out everywhere.
The account then signs in with its password alone and can set it up again. With
--all it does this for every account: use it when the key that protects the
authenticator secrets is lost for good. It does not change any password.

  docker compose exec tempo tempo admin reset-mfa USERNAME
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
	database, code := openAdminDatabase(env, withoutMFAKey(env.getenv))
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
// on the server, not a session. It never reads the key, so it works when the key
// is gone, and it prints nothing secret.
func resetMFACommand(args []string, env adminIO) int {
	fs := flag.NewFlagSet("tempo admin reset-mfa", flag.ContinueOnError)
	fs.SetOutput(env.stderr)
	fs.Usage = func() { fmt.Fprint(env.stderr, adminUsage) }
	all := fs.Bool("all", false, "reset every account")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	username := strings.TrimSpace(fs.Arg(0))
	if (*all && fs.NArg() != 0) || (!*all && (fs.NArg() != 1 || username == "")) {
		fs.Usage()
		return 2
	}

	// The key settings are hidden from the configuration check: a lost key is
	// what this command is for, and a TEMPO_MFA_KEY_FILE that points at the
	// deleted file must not stop it.
	database, code := openAdminDatabase(env, withoutMFAKey(env.getenv))
	if database == nil {
		return code
	}
	defer database.Close()

	if *all {
		n, err := database.ResetAllMFA()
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

	user, _, err := database.GetUserCredentials(username)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		fmt.Fprintf(env.stderr, "tempo: no account named %q\n", username)
		return 1
	case err != nil:
		fmt.Fprintf(env.stderr, "tempo: look up account %q: %v\n", username, err)
		return 1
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
	return 0
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// withoutMFAKey returns getenv with the two-step verification key settings
// blanked.
func withoutMFAKey(getenv func(string) string) func(string) string {
	return func(name string) string {
		if name == "TEMPO_MFA_KEY" || name == "TEMPO_MFA_KEY_FILE" {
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
