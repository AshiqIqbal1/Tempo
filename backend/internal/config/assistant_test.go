package config

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// secretValue is what the tests use as an API key. No output of the package may
// ever contain it.
const secretValue = "AIzaSyTEST-secret-value-0123456789"

// assistantEnv is an environment with a usable MUSIC_DIR plus kv.
func assistantEnv(t *testing.T, kv map[string]string) func(string) string {
	t.Helper()
	m := map[string]string{"MUSIC_DIR": t.TempDir()}
	for k, v := range kv {
		m[k] = v
	}
	return env(m)
}

func writeSecretFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func mustContain(t *testing.T, err error, words ...string) {
	t.Helper()
	if err == nil {
		t.Fatal("Load succeeded, want an error")
	}
	for _, w := range words {
		if !strings.Contains(err.Error(), w) {
			t.Errorf("error %q does not mention %q", err, w)
		}
	}
}

// With nothing set the assistant is off, nothing about it is required and
// existing installs start exactly as before.
func TestAssistantIsOffByDefault(t *testing.T) {
	cfg, err := Load(assistantEnv(t, nil))
	if err != nil {
		t.Fatal(err)
	}
	a := cfg.Assistant
	if a.Provider != ProviderOff || a.Enabled() {
		t.Errorf("Provider = %q, Enabled = %v; want off", a.Provider, a.Enabled())
	}
	if a.APIKey.IsSet() || a.BaseURL != "" || a.Model != "" || a.DailyCallLimit != 0 {
		t.Errorf("Assistant = %+v; want nothing set", a)
	}
	if a.MonthlyBudgetUSD != 5 {
		t.Errorf("MonthlyBudgetUSD = %v, want the 5 dollar default", a.MonthlyBudgetUSD)
	}
}

// A secret given as NAME_FILE is read from that file. The file is written the
// way Docker and Kubernetes write secrets, so a trailing line break goes.
func TestAPIKeyIsReadFromAFile(t *testing.T) {
	for name, content := range map[string]string{
		"bare":            secretValue,
		"newline":         secretValue + "\n",
		"crlf":            secretValue + "\r\n",
		"padded":          "  " + secretValue + " \n\n",
		"surrounding tab": "\t" + secretValue + "\t",
	} {
		t.Run(name, func(t *testing.T) {
			path := writeSecretFile(t, content)
			cfg, err := Load(assistantEnv(t, map[string]string{
				"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY_FILE": path,
			}))
			if err != nil {
				t.Fatal(err)
			}
			if got := cfg.Assistant.APIKey.Reveal(); got != secretValue {
				t.Errorf("key = %q, want %q", got, secretValue)
			}
			if !cfg.Assistant.APIKey.IsSet() {
				t.Error("IsSet = false")
			}
		})
	}
}

func TestAPIKeyFromTheEnvironmentAndBlankFileVariable(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": " " + secretValue + " ",
		"TEMPO_ASSISTANT_API_KEY_FILE": "  ", // a blank variable counts as unset
	}))
	if err != nil || cfg.Assistant.APIKey.Reveal() != secretValue {
		t.Fatalf("key = %q, err %v", cfg.Assistant.APIKey.Reveal(), err)
	}
}

// Two sources for one secret is a mistake worth stopping for: nobody can tell
// which one the server would use.
func TestAPIKeyGivenTwiceIsRefused(t *testing.T) {
	_, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": secretValue,
		"TEMPO_ASSISTANT_API_KEY_FILE": writeSecretFile(t, secretValue),
	}))
	mustContain(t, err, "TEMPO_ASSISTANT_API_KEY", "TEMPO_ASSISTANT_API_KEY_FILE", "not both")
	if strings.Contains(err.Error(), secretValue) {
		t.Errorf("error %q reveals the key", err)
	}
}

func TestAPIKeyFileProblemsNameTheVariableAndNeverTheKey(t *testing.T) {
	dir := t.TempDir()
	missing := filepath.Join(dir, "no-such-file")
	cases := []struct {
		name string
		path string
		want []string
	}{
		{"missing", missing, []string{missing}},
		{"empty", writeSecretFile(t, ""), []string{"empty"}},
		{"only a line break", writeSecretFile(t, "\n"), []string{"empty"}},
		{"directory", dir, []string{dir}},
		{"too large", writeSecretFile(t, strings.Repeat("k", 100_000)), []string{"larger than", "4096"}},
		{"words", writeSecretFile(t, secretValue+" "+secretValue), []string{"space"}},
		{"two lines", writeSecretFile(t, secretValue+"\n"+secretValue+"\n"), []string{"space"}},
		{"control character", writeSecretFile(t, secretValue+"\x00"+secretValue), []string{"control"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{
				"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY_FILE": c.path,
			}))
			mustContain(t, err, append([]string{"TEMPO_ASSISTANT_API_KEY_FILE"}, c.want...)...)
			if strings.Contains(err.Error(), secretValue) {
				t.Errorf("error %q reveals the key", err)
			}
		})
	}
}

func TestAPIKeyInTheEnvironmentIsValidatedWithoutEchoingIt(t *testing.T) {
	for name, value := range map[string]string{
		"words":   secretValue + " " + secretValue,
		"control": secretValue + "\x07" + secretValue,
	} {
		t.Run(name, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{
				"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": value,
			}))
			mustContain(t, err, "TEMPO_ASSISTANT_API_KEY")
			if strings.Contains(err.Error(), secretValue) {
				t.Errorf("error %q reveals the key", err)
			}
		})
	}
}

// With the assistant off the key is neither read nor checked, so a leftover key
// file that is gone must not stop the server.
func TestAPIKeyIsNotReadWhileTheAssistantIsOff(t *testing.T) {
	for _, provider := range []string{"", "off"} {
		cfg, err := Load(assistantEnv(t, map[string]string{
			"TEMPO_ASSISTANT_PROVIDER":     provider,
			"TEMPO_ASSISTANT_API_KEY_FILE": filepath.Join(t.TempDir(), "gone"),
			"TEMPO_ASSISTANT_API_KEY":      "two words",
		}))
		if err != nil || cfg.Assistant.APIKey.IsSet() {
			t.Errorf("provider %q: key set = %v, err %v", provider, cfg.Assistant.APIKey.IsSet(), err)
		}
	}
}

func TestHostedProvidersNeedAKey(t *testing.T) {
	for _, provider := range []string{"gemini", "claude"} {
		t.Run(provider, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_PROVIDER": provider}))
			mustContain(t, err, "TEMPO_ASSISTANT_API_KEY", "TEMPO_ASSISTANT_API_KEY_FILE", provider)
		})
	}
}

func TestProviderValues(t *testing.T) {
	for in, want := range map[string]string{
		"off": ProviderOff, " Gemini ": ProviderGemini, "CLAUDE": ProviderClaude, "ollama": ProviderOllama,
	} {
		cfg, err := Load(assistantEnv(t, map[string]string{
			"TEMPO_ASSISTANT_PROVIDER": in, "TEMPO_ASSISTANT_API_KEY": secretValue,
			"TEMPO_ASSISTANT_BASE_URL": "http://ollama.local:11434/v1/", "TEMPO_ASSISTANT_MODEL": "llama3.2",
		}))
		if err != nil || cfg.Assistant.Provider != want {
			t.Errorf("provider %q: got %q, %v; want %q", in, cfg.Assistant.Provider, err, want)
		}
	}
	_, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_PROVIDER": "openai"}))
	mustContain(t, err, "TEMPO_ASSISTANT_PROVIDER", `"openai"`, "off, gemini, claude, ollama")
}

func TestProviderDefaults(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": secretValue,
	}))
	if err != nil {
		t.Fatal(err)
	}
	if a := cfg.Assistant; !a.Enabled() || a.Model != "gemini-3.8-flash" ||
		a.BaseURL != "https://generativelanguage.googleapis.com/v1beta/openai/" {
		t.Errorf("gemini defaults = %+v", a)
	}

	cfg, err = Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "claude", "TEMPO_ASSISTANT_API_KEY": secretValue,
	}))
	if err != nil {
		t.Fatal(err)
	}
	if a := cfg.Assistant; a.Model != "claude-haiku-5-5" || a.BaseURL != "" {
		t.Errorf("claude defaults = %+v", a)
	}
}

func TestProviderSettingsCanBeOverridden(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": secretValue,
		"TEMPO_ASSISTANT_BASE_URL": " https://proxy.example.com/gemini/ ", "TEMPO_ASSISTANT_MODEL": " gemini-3.5-flash-lite ",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if a := cfg.Assistant; a.BaseURL != "https://proxy.example.com/gemini/" || a.Model != "gemini-3.5-flash-lite" {
		t.Errorf("Assistant = %+v", a)
	}
}

// Ollama has no address and no model that fit every machine, and a local host
// takes no key.
func TestOllamaNeedsAnAddressAndAModelButNoKey(t *testing.T) {
	_, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_PROVIDER": "ollama"}))
	mustContain(t, err, "TEMPO_ASSISTANT_BASE_URL", "TEMPO_ASSISTANT_MODEL", "ollama")
	if strings.Contains(err.Error(), "API_KEY") {
		t.Errorf("error %q asks for a key that ollama does not need", err)
	}

	cfg, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "ollama", "TEMPO_ASSISTANT_BASE_URL": "http://192.168.1.20:11434/v1", "TEMPO_ASSISTANT_MODEL": "llama3.2:3b",
	}))
	if err != nil || cfg.Assistant.APIKey.IsSet() || cfg.Assistant.Model != "llama3.2:3b" {
		t.Fatalf("cfg = %+v, %v", cfg.Assistant, err)
	}
}

func TestBaseURLIsValidated(t *testing.T) {
	for name, value := range map[string]string{
		"not a url":       "not a url",
		"wrong scheme":    "ftp://host.example/v1",
		"no scheme":       "host.example/v1",
		"no host":         "https://",
		"scheme relative": "//host.example/v1",
		"credentials":     "https://someone:hunter2@host.example/v1",
		"user only":       "https://hunter2@host.example/v1",
		"query":           "https://host.example/v1?key=hunter2",
		"fragment":        "https://host.example/v1#hunter2",
	} {
		t.Run(name, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{
				"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": secretValue, "TEMPO_ASSISTANT_BASE_URL": value,
			}))
			mustContain(t, err, "TEMPO_ASSISTANT_BASE_URL")
			if strings.Contains(err.Error(), "hunter2") {
				t.Errorf("error %q repeats a credential from the address", err)
			}
		})
	}
}

func TestModelIsValidated(t *testing.T) {
	_, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY": secretValue, "TEMPO_ASSISTANT_MODEL": "gemini flash",
	}))
	mustContain(t, err, "TEMPO_ASSISTANT_MODEL", `"gemini flash"`)
}

func TestMonthlyBudget(t *testing.T) {
	for in, want := range map[string]float64{
		"": 5, "  ": 5, "5": 5, "12.50": 12.5, "0": 0, " 20 ": 20, "0.99": 0.99, "100.5": 100.5,
	} {
		cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD": in}))
		if err != nil || cfg.Assistant.MonthlyBudgetUSD != want {
			t.Errorf("budget %q: got %v, %v; want %v", in, cfg.Assistant.MonthlyBudgetUSD, err, want)
		}
	}
	for _, in := range []string{"-1", "abc", "$5", "5 dollars", "1e3", "NaN", "Inf", "5.123", "1,5", "+5", ".5", "5.", "1234567890"} {
		t.Run(in, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD": in}))
			mustContain(t, err, "TEMPO_ASSISTANT_MONTHLY_BUDGET_USD", fmt.Sprintf("%q", in))
		})
	}
}

func TestDailyCallLimit(t *testing.T) {
	for in, want := range map[string]int{"": 0, " ": 0, "250": 250, " 1 ": 1} {
		cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_DAILY_CALL_LIMIT": in}))
		if err != nil || cfg.Assistant.DailyCallLimit != want {
			t.Errorf("limit %q: got %v, %v; want %v", in, cfg.Assistant.DailyCallLimit, err, want)
		}
	}
	for _, in := range []string{"0", "-5", "many", "1.5", "99999999999999999999", "1e3"} {
		t.Run(in, func(t *testing.T) {
			_, err := Load(assistantEnv(t, map[string]string{"TEMPO_ASSISTANT_DAILY_CALL_LIMIT": in}))
			mustContain(t, err, "TEMPO_ASSISTANT_DAILY_CALL_LIMIT", fmt.Sprintf("%q", in))
		})
	}
}

// A value is checked even while the assistant is off, so a typo shows up when
// it is made and not on the day the assistant is switched on.
func TestAssistantValuesAreCheckedWhileOff(t *testing.T) {
	for name, kv := range map[string]map[string]string{
		"budget":   {"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD": "lots"},
		"limit":    {"TEMPO_ASSISTANT_DAILY_CALL_LIMIT": "lots"},
		"base url": {"TEMPO_ASSISTANT_BASE_URL": "nope"},
		"model":    {"TEMPO_ASSISTANT_MODEL": "two words"},
		"provider": {"TEMPO_ASSISTANT_PROVIDER": "nope"},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := Load(assistantEnv(t, kv)); err == nil {
				t.Fatal("Load succeeded, want an error")
			}
		})
	}
}

// Every problem comes out together, with the older settings' problems too.
func TestAssistantErrorsAreReportedTogether(t *testing.T) {
	_, err := Load(env(map[string]string{
		"TEMPO_PORT": "x", "TEMPO_ASSISTANT_PROVIDER": "nope",
		"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD": "y", "TEMPO_ASSISTANT_DAILY_CALL_LIMIT": "z", "TEMPO_ASSISTANT_BASE_URL": "w",
	}))
	mustContain(t, err, "MUSIC_DIR", "TEMPO_PORT", "TEMPO_ASSISTANT_PROVIDER",
		"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD", "TEMPO_ASSISTANT_DAILY_CALL_LIMIT", "TEMPO_ASSISTANT_BASE_URL")
}

// The key must not reach a log line or a debug dump by accident, however the
// settings are printed.
func TestSecretNeverPrints(t *testing.T) {
	cfg, err := Load(assistantEnv(t, map[string]string{
		"TEMPO_ASSISTANT_PROVIDER": "gemini", "TEMPO_ASSISTANT_API_KEY_FILE": writeSecretFile(t, secretValue+"\n"),
	}))
	if err != nil {
		t.Fatal(err)
	}
	key := cfg.Assistant.APIKey

	var out []string
	for _, v := range []any{key, &key, cfg.Assistant, &cfg.Assistant, cfg, &cfg} {
		for _, verb := range []string{"%v", "%+v", "%#v", "%s", "%q", "%x"} {
			out = append(out, fmt.Sprintf(verb, v))
		}
	}
	out = append(out, fmt.Sprint(key), fmt.Sprintln(cfg))

	for _, mk := range []func(*bytes.Buffer) *slog.Logger{
		func(b *bytes.Buffer) *slog.Logger { return slog.New(slog.NewTextHandler(b, nil)) },
		func(b *bytes.Buffer) *slog.Logger { return slog.New(slog.NewJSONHandler(b, nil)) },
	} {
		var b bytes.Buffer
		l := mk(&b)
		l.Info("settings", "key", key, "assistant", cfg.Assistant, "config", cfg, slog.Group("g", "key", key))
		out = append(out, b.String())
	}

	j, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	out = append(out, string(j))

	for i, s := range out {
		if strings.Contains(s, secretValue) {
			t.Errorf("output %d reveals the key: %s", i, s)
		}
		// %x would print the hex of the bytes
		if strings.Contains(s, fmt.Sprintf("%x", secretValue)) {
			t.Errorf("output %d reveals the key as hex: %s", i, s)
		}
	}
	if key.String() != "[redacted]" {
		t.Errorf("String = %q, want [redacted]", key.String())
	}
	var unset Secret
	if unset.String() != "" || unset.IsSet() {
		t.Errorf("an unset secret prints %q and IsSet = %v; want empty and false", unset.String(), unset.IsSet())
	}
	if key.Reveal() != secretValue {
		t.Errorf("Reveal = %q", key.Reveal())
	}
}
