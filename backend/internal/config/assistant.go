package config

import (
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

// The providers TEMPO_ASSISTANT_PROVIDER accepts.
const (
	ProviderOff    = "off"
	ProviderGemini = "gemini"
	ProviderClaude = "claude"
	ProviderOllama = "ollama"
)

const (
	// DefaultGeminiBaseURL is Gemini's OpenAI-compatible endpoint.
	DefaultGeminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/openai/"
	// DefaultGeminiModel is the Gemini model used when TEMPO_ASSISTANT_MODEL is unset.
	// It is the one that serves a few hundred calls a day on Google's free tier;
	// gemini-3.8-flash and gemini-3.5-flash stop at 20 a day.
	DefaultGeminiModel = "gemini-3.5-flash-lite"
	// DefaultClaudeModel is the Claude model used when TEMPO_ASSISTANT_MODEL is unset.
	DefaultClaudeModel = "claude-haiku-5-5"
	// DefaultMonthlyBudgetUSD is the monthly spend cap when
	// TEMPO_ASSISTANT_MONTHLY_BUDGET_USD is unset.
	DefaultMonthlyBudgetUSD = 5
)

// Assistant holds the validated settings for the chat assistant: which model
// service it talks to, the key for it and its spending limits. The server logs
// them at startup and hands them to the assistant service, which runs only when
// the provider is not off and has an adapter and a key.
type Assistant struct {
	// Provider is TEMPO_ASSISTANT_PROVIDER: off (the default), gemini, claude
	// or ollama.
	Provider string
	// BaseURL is TEMPO_ASSISTANT_BASE_URL. Gemini has a default; ollama needs
	// one; claude uses its own address unless one is set.
	BaseURL string
	// Model is TEMPO_ASSISTANT_MODEL. Gemini and claude have defaults; ollama
	// needs one.
	Model string
	// APIKey is TEMPO_ASSISTANT_API_KEY or the file named by
	// TEMPO_ASSISTANT_API_KEY_FILE. It is empty while the assistant is off and
	// for ollama without a key.
	APIKey Secret
	// MonthlyBudgetUSD is TEMPO_ASSISTANT_MONTHLY_BUDGET_USD, the most the
	// assistant may spend on a paid provider in a month. Zero allows no spending.
	MonthlyBudgetUSD float64
	// DailyCallLimit is TEMPO_ASSISTANT_DAILY_CALL_LIMIT, a cap on model calls
	// a day that protects a free quota. Zero means no limit.
	DailyCallLimit int
}

// Enabled reports whether a provider is configured.
func (a Assistant) Enabled() bool { return a.Provider != ProviderOff }

var budgetPattern = regexp.MustCompile(`^[0-9]{1,9}(\.[0-9]{1,2})?$`)

// loadAssistant reads the TEMPO_ASSISTANT_* settings. Provider, address, model
// and the two limits are checked even while the assistant is off, so a typo
// shows up when it is made. The key is neither read nor checked while it is off,
// so a leftover key file that is gone does not stop the server.
func loadAssistant(getenv func(string) string) (Assistant, []error) {
	a := Assistant{Provider: ProviderOff, MonthlyBudgetUSD: DefaultMonthlyBudgetUSD}
	var errs []error

	if v := strings.TrimSpace(getenv("TEMPO_ASSISTANT_PROVIDER")); v != "" {
		switch p := strings.ToLower(v); p {
		case ProviderOff, ProviderGemini, ProviderClaude, ProviderOllama:
			a.Provider = p
		default:
			errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_PROVIDER %q is not valid: use one of off, gemini, claude, ollama", v))
		}
	}

	// The address is never repeated in a message: it could hold a password.
	baseURLBad := false
	if v := strings.TrimSpace(getenv("TEMPO_ASSISTANT_BASE_URL")); v != "" {
		if err := checkBaseURL(v); err != nil {
			errs = append(errs, err)
			baseURLBad = true
		} else {
			a.BaseURL = v
		}
	}

	modelBad := false
	if v := strings.TrimSpace(getenv("TEMPO_ASSISTANT_MODEL")); v != "" {
		if strings.IndexFunc(v, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
			errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_MODEL %q is not valid: a model name has no spaces or control characters", v))
			modelBad = true
		} else {
			a.Model = v
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_ASSISTANT_MONTHLY_BUDGET_USD")); v != "" {
		if !budgetPattern.MatchString(v) {
			errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_MONTHLY_BUDGET_USD %q is not valid: use a number of US dollars such as 5 or 12.50, with at most two decimals and no currency sign", v))
		} else if usd, err := strconv.ParseFloat(v, 64); err != nil {
			errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_MONTHLY_BUDGET_USD %q is not valid: %w", v, err))
		} else {
			a.MonthlyBudgetUSD = usd
		}
	}

	if v := strings.TrimSpace(getenv("TEMPO_ASSISTANT_DAILY_CALL_LIMIT")); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 {
			errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_DAILY_CALL_LIMIT %q is not valid: use a whole number of 1 or more, or leave it unset for no limit", v))
		} else {
			a.DailyCallLimit = n
		}
	}

	if !a.Enabled() {
		return a, errs
	}

	switch a.Provider {
	case ProviderGemini:
		if a.BaseURL == "" && !baseURLBad {
			a.BaseURL = DefaultGeminiBaseURL
		}
		if a.Model == "" && !modelBad {
			a.Model = DefaultGeminiModel
		}
	case ProviderClaude:
		if a.Model == "" && !modelBad {
			a.Model = DefaultClaudeModel
		}
	case ProviderOllama:
		if a.BaseURL == "" && !baseURLBad {
			errs = append(errs, errors.New("TEMPO_ASSISTANT_BASE_URL is not set: provider ollama needs the address of your Ollama server, for example http://localhost:11434/v1"))
		}
		if a.Model == "" && !modelBad {
			errs = append(errs, errors.New("TEMPO_ASSISTANT_MODEL is not set: provider ollama needs the name of a model you have pulled, for example llama3.2"))
		}
	}

	key, err := readSecret(getenv, "TEMPO_ASSISTANT_API_KEY")
	switch {
	case err != nil:
		errs = append(errs, err)
	case !key.IsSet() && a.Provider != ProviderOllama:
		errs = append(errs, fmt.Errorf("TEMPO_ASSISTANT_API_KEY_FILE is not set: provider %s needs an API key. Put the key in a file and set TEMPO_ASSISTANT_API_KEY_FILE to its path (TEMPO_ASSISTANT_API_KEY holds the key itself and is for testing)", a.Provider))
	default:
		a.APIKey = key
	}

	return a, errs
}

// checkBaseURL accepts a plain http or https address. The message never
// contains the address.
func checkBaseURL(v string) error {
	u, err := url.Parse(v)
	switch {
	case err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "":
		return errors.New("TEMPO_ASSISTANT_BASE_URL is not valid: use an http or https address such as https://host.example/v1")
	case u.User != nil:
		return errors.New("TEMPO_ASSISTANT_BASE_URL is not valid: it must not hold a user name or password; the key goes in TEMPO_ASSISTANT_API_KEY_FILE")
	case u.RawQuery != "" || u.ForceQuery || u.Fragment != "":
		return errors.New("TEMPO_ASSISTANT_BASE_URL is not valid: it must not have a query string or a fragment")
	}
	return nil
}
