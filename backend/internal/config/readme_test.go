package config

import (
	"errors"
	"os"
	"strings"
	"testing"
)

// The README configuration table is where an operator learns the variable
// names, so every variable the server reads for the assistant is listed there.
func TestREADMEConfigurationTableListsTheAssistantVariables(t *testing.T) {
	b, err := os.ReadFile("../../../README.md")
	if errors.Is(err, os.ErrNotExist) {
		t.Skip("README.md is not next to the backend folder")
	}
	if err != nil {
		t.Fatal(err)
	}
	_, rest, ok := strings.Cut(string(b), "\n### Configuration\n")
	if !ok {
		t.Fatal("README.md has no Configuration section")
	}
	section, _, _ := strings.Cut(rest, "\n### ")

	for _, name := range []string{
		"TEMPO_ASSISTANT_PROVIDER", "TEMPO_ASSISTANT_BASE_URL", "TEMPO_ASSISTANT_MODEL",
		"TEMPO_ASSISTANT_API_KEY", "TEMPO_ASSISTANT_API_KEY_FILE",
		"TEMPO_ASSISTANT_MONTHLY_BUDGET_USD", "TEMPO_ASSISTANT_DAILY_CALL_LIMIT",
	} {
		if !strings.Contains(section, "| `"+name+"` |") {
			t.Errorf("the README configuration table has no row for %s", name)
		}
	}
}
