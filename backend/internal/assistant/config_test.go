package assistant

import (
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
)

func gemini(model string) config.Assistant {
	return config.Assistant{
		Provider: config.ProviderGemini, Model: model, APIKey: "sk-test-key",
		BaseURL: config.DefaultGeminiBaseURL,
	}
}

// Criterion: the assistant is reported off when no key is set. The server
// settings leave the key empty while the provider is off.
func TestTheAssistantIsOffUntilTheProviderHasAKeyAndAnAdapter(t *testing.T) {
	tests := []struct {
		name string
		in   config.Assistant
		want bool
	}{
		{"provider off", config.Assistant{Provider: config.ProviderOff}, false},
		{"gemini without a key", config.Assistant{Provider: config.ProviderGemini, Model: "m"}, false},
		{"gemini with a key", gemini("gemini-3.5-flash-lite"), true},
		// The Claude and Ollama adapters come later: their settings are valid, and
		// the assistant stays off rather than pretending.
		{"claude has no adapter yet", config.Assistant{Provider: config.ProviderClaude, Model: "m", APIKey: "k"}, false},
		{"ollama has no adapter yet", config.Assistant{Provider: config.ProviderOllama, Model: "m", BaseURL: "http://x/v1"}, false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := FromSettings(tc.in).Enabled(); got != tc.want {
				t.Errorf("Enabled() = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestSettingsCarryOverToTheServiceConfig(t *testing.T) {
	in := gemini("gemini-3.5-flash-lite")
	got := FromSettings(in)
	if got.Provider != "gemini" || got.Model != "gemini-3.5-flash-lite" || got.BaseURL != config.DefaultGeminiBaseURL || got.APIKey != "sk-test-key" {
		t.Errorf("config = %+v", got)
	}
}

// Criterion: a per-model daily counter with a cap below the free limit, and a
// per-minute pacer, from what the spike measured on the free tier.
func TestDailyCapAndPaceFollowTheModel(t *testing.T) {
	tests := []struct {
		model             string
		wantCap, wantRate int
	}{
		{"gemini-3.5-flash-lite", 450, 15},
		{"gemini-3.5-flash", 18, 5},
		{"gemini-3.8-flash", 18, 5},
		{"gemini-9-unknown", 18, 5}, // an unknown model gets the strictest limits seen
	}
	for _, tc := range tests {
		t.Run(tc.model, func(t *testing.T) {
			got := FromSettings(gemini(tc.model))
			if got.DailyCap != tc.wantCap || got.CallsPerMinute != tc.wantRate {
				t.Errorf("cap %d, pace %d; want %d and %d", got.DailyCap, got.CallsPerMinute, tc.wantCap, tc.wantRate)
			}
		})
	}
}

func TestTheDailyCallLimitSettingOverridesTheBuiltInCap(t *testing.T) {
	in := gemini("gemini-3.5-flash-lite")
	in.DailyCallLimit = 100
	if got := FromSettings(in); got.DailyCap != 100 || got.CallsPerMinute != 15 {
		t.Errorf("cap %d, pace %d; want 100 and the model's 15", got.DailyCap, got.CallsPerMinute)
	}
}

func TestOtherProvidersHaveNoBuiltInCap(t *testing.T) {
	in := config.Assistant{Provider: config.ProviderOllama, Model: "llama3.2", BaseURL: "http://localhost:11434/v1"}
	if got := FromSettings(in); got.DailyCap != 0 || got.CallsPerMinute != 0 {
		t.Errorf("cap %d, pace %d; want none", got.DailyCap, got.CallsPerMinute)
	}
	in.DailyCallLimit = 50
	if got := FromSettings(in); got.DailyCap != 50 {
		t.Errorf("cap %d, want the configured 50", got.DailyCap)
	}
}

// Criterion: a first-use consent text naming who receives the data.
func TestRecipientNamesWhoGetsTheData(t *testing.T) {
	if got := FromSettings(gemini("m")).Recipient(); got != "Google" {
		t.Errorf("gemini recipient = %q, want Google", got)
	}
	got := FromSettings(config.Assistant{Provider: config.ProviderOllama, BaseURL: "http://nas.local:11434/v1"}).Recipient()
	if got != "nas.local" {
		t.Errorf("ollama recipient = %q, want the host of the base URL", got)
	}
}
