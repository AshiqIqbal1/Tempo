package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

const assistantSecret = "AIzaSyPROCESS-secret-value-0123456789"

// syncBuffer is a log sink the test can read while the server still writes.
type syncBuffer struct {
	mu sync.Mutex
	b  strings.Builder
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

// startServer runs the real server as a child process with the given extra
// environment, on a free port with its own music folder and database.
func startServer(t *testing.T, extra ...string) (cmd *exec.Cmd, logs *syncBuffer, exited chan error) {
	t.Helper()
	dir := t.TempDir()
	music := filepath.Join(dir, "music")
	if err := os.Mkdir(music, 0o755); err != nil {
		t.Fatal(err)
	}
	cmd = exec.Command(os.Args[0], "-test.run=^$")
	cmd.Env = append(os.Environ(), serverChildEnv+"=1", "MUSIC_DIR="+music, "DB_PATH="+filepath.Join(dir, "tempo.db"),
		fmt.Sprintf("TEMPO_PORT=%d", freePort(t)), "TEMPO_LOG_FORMAT=json", "TEMPO_LOG_LEVEL=debug")
	cmd.Env = append(cmd.Env, extra...)
	logs = &syncBuffer{}
	cmd.Stderr = logs
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	exited = make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	t.Cleanup(func() { _ = cmd.Process.Kill() })
	return cmd, logs, exited
}

func writeKeyFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "assistant-key")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

// SD5: a bad assistant setting stops the server before it opens anything, with
// exit status 2 and a message that names the variable.
func TestBadAssistantSettingStopsStartupNamingTheVariable(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the child process helper is POSIX only")
	}
	spaced := writeKeyFile(t, assistantSecret+" "+assistantSecret)
	cases := []struct {
		name string
		env  []string
		want string
	}{
		{"provider", []string{"TEMPO_ASSISTANT_PROVIDER=skynet"}, "TEMPO_ASSISTANT_PROVIDER"},
		{"budget", []string{"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD=five"}, "TEMPO_ASSISTANT_MONTHLY_BUDGET_USD"},
		{"missing key file", []string{"TEMPO_ASSISTANT_PROVIDER=gemini", "TEMPO_ASSISTANT_API_KEY_FILE=/no/such/key"}, "TEMPO_ASSISTANT_API_KEY_FILE"},
		{"malformed key file", []string{"TEMPO_ASSISTANT_PROVIDER=gemini", "TEMPO_ASSISTANT_API_KEY_FILE=" + spaced}, "TEMPO_ASSISTANT_API_KEY_FILE"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, logs, exited := startServer(t, c.env...)
			select {
			case err := <-exited:
				var exit *exec.ExitError
				if !errors.As(err, &exit) || exit.ExitCode() != 2 {
					t.Fatalf("the server exited with %v, want status 2\n%s", err, logs)
				}
			case <-time.After(30 * time.Second):
				t.Fatalf("the server kept running with a bad %s\n%s", c.want, logs)
			}
			out := logs.String()
			if !strings.Contains(out, "invalid configuration") || !strings.Contains(out, c.want) {
				t.Errorf("stderr does not name %s:\n%s", c.want, out)
			}
			if strings.Contains(out, assistantSecret) {
				t.Errorf("stderr reveals the key:\n%s", out)
			}
		})
	}
}

// SD5: a key given as a file is read, the server runs with it, and it is not
// written to the log, not even at debug level.
func TestAPIKeyFromAFileIsNeverLogged(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	cmd, logs, exited := startServer(t,
		"TEMPO_ASSISTANT_PROVIDER=gemini",
		"TEMPO_ASSISTANT_API_KEY_FILE="+writeKeyFile(t, assistantSecret+"\n"),
		"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD=7.5")

	deadline := time.Now().Add(30 * time.Second)
	for !strings.Contains(logs.String(), `"msg":"server started"`) {
		select {
		case err := <-exited:
			t.Fatalf("the server exited before it started: %v\n%s", err, logs)
		default:
		}
		if time.Now().After(deadline) {
			t.Fatalf("the server did not start in 30 s\n%s", logs)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-exited:
		if err != nil {
			t.Errorf("the server exited with %v after SIGTERM\n%s", err, logs)
		}
	case <-time.After(10 * time.Second):
		t.Fatalf("the server was still running 10 s after SIGTERM\n%s", logs)
	}

	out := logs.String()
	if strings.Contains(out, assistantSecret) {
		t.Errorf("the log reveals the key:\n%s", out)
	}
	for _, want := range []string{`"msg":"assistant settings loaded"`, `"provider":"gemini"`, `"model":"gemini-3.5-flash-lite"`, `"api_key_set":true`, `"monthly_budget_usd":7.5`} {
		if !strings.Contains(out, want) {
			t.Errorf("the log has no %s:\n%s", want, out)
		}
	}
}

// With the assistant off the server says nothing about it.
func TestAssistantOffLogsNothingAboutIt(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("needs POSIX signals")
	}
	cmd, logs, exited := startServer(t)
	deadline := time.Now().Add(30 * time.Second)
	for !strings.Contains(logs.String(), `"msg":"server started"`) {
		select {
		case err := <-exited:
			t.Fatalf("the server exited before it started: %v\n%s", err, logs)
		default:
		}
		if time.Now().After(deadline) {
			t.Fatalf("the server did not start in 30 s\n%s", logs)
		}
		time.Sleep(10 * time.Millisecond)
	}
	_ = cmd.Process.Signal(syscall.SIGTERM)
	<-exited
	if strings.Contains(logs.String(), "assistant") {
		t.Errorf("the log mentions the assistant while it is off:\n%s", logs)
	}
}
