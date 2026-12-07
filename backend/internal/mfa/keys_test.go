package mfa

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
)

// logBuffer collects what the keys log, so a test can count the notices and
// check that no key appears in them.
type logBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *logBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *logBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

func (b *logBuffer) lines() []string {
	s := strings.TrimSpace(b.String())
	if s == "" {
		return nil
	}
	return strings.Split(s, "\n")
}

func openKeys(t *testing.T, supplied, dir string) (*Keys, *logBuffer) {
	t.Helper()
	logs := &logBuffer{}
	k, err := NewKeys(KeysOptions{Supplied: supplied, Dir: dir, Logger: slog.New(slog.NewTextHandler(logs, nil))})
	if err != nil {
		t.Fatalf("NewKeys: %v", err)
	}
	return k, logs
}

func keyFile(dir string) string { return filepath.Join(dir, KeyFileName) }

func skipOnWindows(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("file modes mean something else on Windows")
	}
}

// ---- C2: where the key comes from ----

func TestWithNoKeyAnywhereThereIsNoRingAndNothingIsCreated(t *testing.T) {
	dir := t.TempDir()
	k, logs := openKeys(t, "", dir)
	if _, err := k.Ring(); !errors.Is(err, ErrNoKey) {
		t.Errorf("Ring = %v, want ErrNoKey", err)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Errorf("opening the keys created %d files: no behaviour may change until someone enrols", len(entries))
	}
	if len(logs.lines()) != 0 {
		t.Errorf("opening the keys logged: %s", logs.String())
	}
}

func TestASuppliedKeyIsUsedAndNoFileIsCreated(t *testing.T) {
	dir := t.TempDir()
	key := randomKey(t)
	k, logs := openKeys(t, hex.EncodeToString(key), dir)
	r, err := k.Ring()
	if err != nil || r.KeyID() != KeyID(key) {
		t.Fatalf("Ring = %v, %v", r, err)
	}
	if r2, err := k.Ensure(); err != nil || r2.KeyID() != KeyID(key) {
		t.Fatalf("Ensure = %v, %v", r2, err)
	}
	if _, err := os.Stat(keyFile(dir)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a key file was created although a key was supplied (stat err %v)", err)
	}
	if len(logs.lines()) != 0 {
		t.Errorf("a supplied key logged: %s", logs.String())
	}
	if k.Source() != SourceSupplied {
		t.Errorf("Source = %v", k.Source())
	}
}

func TestASuppliedKeyThatIsNotAKeyFailsAndTheErrorNamesTheSettingNotTheValue(t *testing.T) {
	bad := "not-a-key-but-a-very-secret-looking-string"
	_, err := NewKeys(KeysOptions{Supplied: bad, Dir: t.TempDir()})
	if err == nil {
		t.Fatal("NewKeys accepted it")
	}
	if !strings.Contains(err.Error(), "TEMPO_MFA_KEY") || strings.Contains(err.Error(), bad) {
		t.Errorf("error = %v", err)
	}
}

// Ensure is what the first enrolment calls. It makes the key file once, mode
// 0600, and says so once.
func TestEnsureCreatesA0600KeyFileAndLogsOneNotice(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	k, logs := openKeys(t, "", dir)
	r, err := k.Ensure()
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(keyFile(dir))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Errorf("key file mode = %v, want 0600", info.Mode().Perm())
	}
	raw, _ := os.ReadFile(keyFile(dir))
	key, err := ParseKey(string(raw))
	if err != nil || len(key) != 32 || KeyID(key) != r.KeyID() {
		t.Errorf("the file does not hold the key of the ring: %v", err)
	}
	if k.Source() != SourceGenerated {
		t.Errorf("Source = %v", k.Source())
	}

	// One notice, naming the file, saying what it protects, with no key in it.
	lines := logs.lines()
	if len(lines) != 1 {
		t.Fatalf("%d log lines, want exactly one notice:\n%s", len(lines), logs.String())
	}
	for _, want := range []string{keyFile(dir), "TEMPO_MFA_KEY"} {
		if !strings.Contains(lines[0], want) {
			t.Errorf("the notice does not mention %q: %s", want, lines[0])
		}
	}
	for _, leak := range []string{strings.TrimSpace(string(raw)), hex.EncodeToString(key), base64.StdEncoding.EncodeToString(key), base64.RawStdEncoding.EncodeToString(key)} {
		if strings.Contains(logs.String(), leak) {
			t.Errorf("the notice contains the key")
		}
	}

	// A second Ensure, and a restart, reuse the key and say nothing more.
	if again, err := k.Ensure(); err != nil || again.KeyID() != r.KeyID() {
		t.Errorf("second Ensure = %v, %v", again, err)
	}
	k2, logs2 := openKeys(t, "", dir)
	if r2, err := k2.Ring(); err != nil || r2.KeyID() != r.KeyID() {
		t.Errorf("after a restart: Ring = %v, %v, want the same key", r2, err)
	}
	if len(logs.lines()) != 1 || len(logs2.lines()) != 0 {
		t.Errorf("more notices after the first: %q / %q", logs.String(), logs2.String())
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 1 {
		t.Errorf("the data folder holds %d files, want only the key file (no temporary file left behind)", len(entries))
	}
}

func TestConcurrentEnsureMakesOneKey(t *testing.T) {
	dir := t.TempDir()
	k, logs := openKeys(t, "", dir)
	const n = 16
	ids := make([]string, n)
	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r, err := k.Ensure()
			if err != nil {
				t.Errorf("Ensure: %v", err)
				return
			}
			ids[i] = r.KeyID()
		}()
	}
	wg.Wait()
	for _, id := range ids {
		if id != ids[0] {
			t.Fatalf("two keys were made: %v", ids)
		}
	}
	if len(logs.lines()) != 1 {
		t.Errorf("%d notices, want 1", len(logs.lines()))
	}
}

// Two servers on one data folder is not supported, but a second process that
// loses the race to create the file must adopt the winner's key, not replace it.
func TestEnsureAdoptsAKeyFileAnotherProcessMadeFirst(t *testing.T) {
	dir := t.TempDir()
	first, _ := openKeys(t, "", dir)
	second, _ := openKeys(t, "", dir) // opened while there was no file
	r1, err := first.Ensure()
	if err != nil {
		t.Fatal(err)
	}
	r2, err := second.Ensure()
	if err != nil || r2.KeyID() != r1.KeyID() {
		t.Errorf("second Ensure = %v, %v, want the first key", r2, err)
	}
}

// N10(a): the file appears between the moment Ensure looked for it and the
// moment createFile links its own in, as another process would make it. The
// link fails with "exists", and createFile hands back the winner's key without
// replacing the file and without leaving its temporary file behind. The test
// calls createFile itself, because Ensure's own look at the file would find it
// first and never reach this branch.
func TestCreateFileAdoptsAKeyFileThatAppearedWhileItWasBeingMade(t *testing.T) {
	dir := t.TempDir()
	k, logs := openKeys(t, "", dir) // opened while there was no file
	winner := randomKey(t)
	want := base64.StdEncoding.EncodeToString(winner) + "\n"
	if err := os.WriteFile(keyFile(dir), []byte(want), 0o600); err != nil {
		t.Fatal(err)
	}

	key, created, err := k.createFile()
	if err != nil {
		t.Fatalf("createFile: %v", err)
	}
	if created {
		t.Errorf("created = true: the file was already there, so this call made nothing")
	}
	if !bytes.Equal(key, winner) {
		t.Errorf("createFile returned a key that is not the winner's")
	}
	if got, err := os.ReadFile(keyFile(dir)); err != nil || string(got) != want {
		t.Errorf("the winner's file was replaced or changed: %q, %v", got, err)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Name() != KeyFileName {
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Errorf("the folder holds %v, want only %s (no temporary file left)", names, KeyFileName)
	}
	if logs.String() != "" || strings.Contains(logs.String(), base64.StdEncoding.EncodeToString(winner)) {
		t.Errorf("createFile logged %q: the notice belongs to the call that made the file", logs.String())
	}
}

// The same race, but what appeared is not a key. createFile fails and names
// the file, and leaves what is there alone.
func TestCreateFileRefusesAFileThatAppearedAndIsNotAKey(t *testing.T) {
	dir := t.TempDir()
	k, _ := openKeys(t, "", dir)
	const junk = "not a key at all"
	if err := os.WriteFile(keyFile(dir), []byte(junk), 0o600); err != nil {
		t.Fatal(err)
	}
	key, created, err := k.createFile()
	if err == nil {
		t.Fatalf("createFile accepted a file that is not a key: key %v, created %v", key, created)
	}
	if !strings.Contains(err.Error(), keyFile(dir)) {
		t.Errorf("the error does not name the key file: %v", err)
	}
	if strings.Contains(err.Error(), junk) {
		t.Errorf("the error repeats the file's content: %v", err)
	}
	if got, _ := os.ReadFile(keyFile(dir)); string(got) != junk {
		t.Errorf("the file was replaced: %q", got)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 1 {
		t.Errorf("%d files in the folder, want only the key file (no temporary file left)", len(entries))
	}
}

func TestAKeyFileThatIsReadableByOthersWorksButIsReported(t *testing.T) {
	skipOnWindows(t)
	dir := t.TempDir()
	key := randomKey(t)
	if err := os.WriteFile(keyFile(dir), []byte(hex.EncodeToString(key)+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	k, logs := openKeys(t, "", dir)
	r, err := k.Ring()
	if err != nil || r.KeyID() != KeyID(key) {
		t.Fatalf("Ring = %v, %v", r, err)
	}
	if !strings.Contains(logs.String(), "chmod 600") || strings.Contains(logs.String(), hex.EncodeToString(key)) {
		t.Errorf("log = %q, want a chmod 600 warning without the key", logs.String())
	}
}

func TestAKeyFileThatIsNotAKeyIsAnErrorNamingTheFile(t *testing.T) {
	for name, content := range map[string]string{
		"empty":      "",
		"garbage":    "this is not a key file but it is long enough to be one, hm",
		"short key":  hex.EncodeToString(make([]byte, 16)),
		"two lines":  hex.EncodeToString(randomKey(t)) + "\n" + hex.EncodeToString(randomKey(t)),
		"huge":       strings.Repeat("a", 1<<20),
		"binary nul": "\x00\x01\x02",
	} {
		dir := t.TempDir()
		if err := os.WriteFile(keyFile(dir), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		_, err := NewKeys(KeysOptions{Dir: dir})
		if err == nil {
			t.Errorf("%s: NewKeys accepted the file", name)
			continue
		}
		if !strings.Contains(err.Error(), keyFile(dir)) {
			t.Errorf("%s: the error does not name the file: %v", name, err)
		}
		if content != "" && len(content) < 200 && strings.Contains(err.Error(), content) {
			t.Errorf("%s: the error repeats the file's content", name)
		}
	}
}

func TestAKeyFilePathThatIsADirectoryIsAnError(t *testing.T) {
	dir := t.TempDir()
	if err := os.Mkdir(keyFile(dir), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := NewKeys(KeysOptions{Dir: dir}); err == nil || !strings.Contains(err.Error(), keyFile(dir)) {
		t.Errorf("err = %v", err)
	}
}

func TestEnsureInAFolderThatDoesNotExistFailsClearly(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "missing")
	k, _ := openKeys(t, "", dir)
	_, err := k.Ensure()
	if err == nil || !strings.Contains(err.Error(), dir) {
		t.Errorf("err = %v, want one that names the folder", err)
	}
	if _, err := k.Ring(); !errors.Is(err, ErrNoKey) {
		t.Errorf("after a failed Ensure: Ring = %v, want ErrNoKey", err)
	}
}

// A person who starts with the generated file and later supplies a key of their
// own keeps their enrolments: the file's key stays readable, new secrets use the
// supplied one.
func TestASuppliedKeyBesideAGeneratedFileKeepsOldEnrolmentsReadable(t *testing.T) {
	dir := t.TempDir()
	gen, _ := openKeys(t, "", dir)
	genRing, err := gen.Ensure()
	if err != nil {
		t.Fatal(err)
	}
	sealedByFile, fileID, _ := genRing.Seal(9, testSecret)

	supplied := randomKey(t)
	k, _ := openKeys(t, hex.EncodeToString(supplied), dir)
	r, err := k.Ring()
	if err != nil {
		t.Fatal(err)
	}
	if r.KeyID() != KeyID(supplied) {
		t.Errorf("new secrets would be sealed with %q, want the supplied key %q", r.KeyID(), KeyID(supplied))
	}
	if got, err := r.Open(9, fileID, sealedByFile); err != nil || !bytes.Equal(got, testSecret) {
		t.Errorf("opening a secret the file's key sealed: %q, %v", got, err)
	}
}

func TestKeysRingIsSafeToUseFromManyGoroutines(t *testing.T) {
	dir := t.TempDir()
	k, _ := openKeys(t, "", dir)
	if _, err := k.Ensure(); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r, err := k.Ring()
			if err != nil {
				t.Error(err)
				return
			}
			sealed, id, _ := r.Seal(int64(i), testSecret)
			if _, err := r.Open(int64(i), id, sealed); err != nil {
				t.Error(err)
			}
		}()
	}
	wg.Wait()
}
