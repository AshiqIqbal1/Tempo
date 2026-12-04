package main

import (
	"bufio"
	"context"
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

Sets a new password for an account and signs it out everywhere. Run it on the
server with the same environment as the server (MUSIC_DIR, DB_PATH). The new
password is read from FILE, or from the first line of standard input, and never
from the command line, where it would end up in the shell history.

  docker compose exec -T tempo tempo admin reset-password USERNAME < new-password.txt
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
	if len(args) == 0 || args[0] != "reset-password" {
		fmt.Fprint(env.stderr, adminUsage)
		return 2
	}

	fs := flag.NewFlagSet("tempo admin reset-password", flag.ContinueOnError)
	fs.SetOutput(env.stderr)
	fs.Usage = func() { fmt.Fprint(env.stderr, adminUsage) }
	passwordFile := fs.String("password-file", "", "read the new password from this file")
	if err := fs.Parse(args[1:]); err != nil {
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

	cfg, err := config.Load(env.getenv)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: invalid configuration:\n  - %s\n", strings.ReplaceAll(err.Error(), "\n", "\n  - "))
		return 2
	}
	database, err := db.New(cfg.DBPath)
	if err != nil {
		fmt.Fprintf(env.stderr, "tempo: open database %q: %v\n", cfg.DBPath, err)
		return 1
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
