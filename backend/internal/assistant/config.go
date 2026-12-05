package assistant

import (
	"net/url"
	"strings"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
)

// Config is what the service runs with. It is made from the server settings by
// FromSettings, which is the only place the TEMPO_ASSISTANT_* variables reach
// this package: they are read and checked in the config package.
type Config struct {
	// Provider is the model service: gemini today. The settings also accept
	// claude and ollama, which have no adapter yet, and off.
	Provider string
	BaseURL  string
	Model    string
	// APIKey is the provider's key. It never leaves the server, and never goes
	// into a log line, an error or a response.
	APIKey string
	// DailyCap is how many calls to the model are made on one Pacific day at
	// most, counting every attempt. It is set below the provider's free limit.
	// 0 sets no cap.
	DailyCap int
	// CallsPerMinute paces calls so a burst cannot trip the provider's
	// per-minute limit. 0 sets no pace.
	CallsPerMinute int
}

// Enabled reports whether the assistant is on: its provider has an adapter and
// a key is set.
func (c Config) Enabled() bool {
	return c.Provider == config.ProviderGemini && strings.TrimSpace(c.APIKey) != ""
}

// Recipient names who receives what the assistant sends: Google for the Gemini
// provider and the host name of the base URL otherwise.
func (c Config) Recipient() string {
	if c.Provider == config.ProviderGemini {
		return "Google"
	}
	if u, err := url.Parse(c.BaseURL); err == nil && u.Hostname() != "" {
		return u.Hostname()
	}
	return "the model provider"
}

type callLimits struct{ dailyCap, perMinute int }

// freeLimits are caps that sit below what Google's free tier gave this project
// when it was measured on 2026-12-04: gemini-3.5-flash and gemini-3.8-flash each
// stopped at 20 calls a day (3.5 Flash also at 5 a minute), and
// gemini-3.5-flash-lite made 138 calls in a day without a 429. Its higher limit
// is not verified, so the cap leaves a wide margin.
var freeLimits = map[string]callLimits{
	"gemini-3.5-flash-lite": {450, 15},
	"gemini-3.1-flash-lite": {450, 15},
	"gemini-3.5-flash":      {18, 5},
	"gemini-3.8-flash":      {18, 5},
}

// unknownGeminiModel gets the strictest limits that were seen.
var unknownGeminiModel = callLimits{18, 5}

// FromSettings builds the service configuration from the server settings. The
// settings were validated when the server loaded them. A Gemini model gets its
// built-in cap and pace, and TEMPO_ASSISTANT_DAILY_CALL_LIMIT replaces the cap
// when it is set. Other providers have no built-in limits.
func FromSettings(s config.Assistant) Config {
	c := Config{Provider: s.Provider, BaseURL: s.BaseURL, Model: s.Model, APIKey: s.APIKey.Reveal()}
	if s.Provider == config.ProviderGemini {
		limits, known := freeLimits[s.Model]
		if !known {
			limits = unknownGeminiModel
		}
		c.DailyCap, c.CallsPerMinute = limits.dailyCap, limits.perMinute
	}
	if s.DailyCallLimit > 0 {
		c.DailyCap = s.DailyCallLimit
	}
	return c
}
