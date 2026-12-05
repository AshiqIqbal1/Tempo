package models

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func ptr(n int) *int { return &n }

func TestSmartRulesValidate(t *testing.T) {
	tests := []struct {
		name  string
		rules SmartRules
		want  string // part of the message; empty when the rules are fine
	}{
		{"no rules at all", SmartRules{}, ""},
		{"every rule at once", SmartRules{
			Artist: "Radiohead", Album: "OK Computer", Genre: "rock", Year: 1997, YearMin: 1990, YearMax: 1999, Decade: 1990,
			PlayedWithinDays: 7, MinPlays: 1, MaxPlays: ptr(10), Liked: true, AddedWithinDays: 30,
			Order: SmartOrderMostPlayed, Limit: 50,
		}, ""},
		{"never played is max_plays 0", SmartRules{MaxPlays: ptr(0)}, ""},
		{"each order", SmartRules{Order: SmartOrderRecentlyAdded}, ""},
		{"random order", SmartRules{Order: SmartOrderRandom}, ""},

		{"year 0 is not set", SmartRules{Year: 0}, ""},
		{"year too small", SmartRules{Year: -1}, "year rule"},
		{"year too large", SmartRules{Year: 10000}, "year rule"},
		{"year_min too large", SmartRules{YearMin: 10000}, "year_min rule"},
		{"year_max negative", SmartRules{YearMax: -5}, "year_max rule"},
		{"decade too large", SmartRules{Decade: 20000}, "decade rule"},
		{"range backwards", SmartRules{YearMin: 2000, YearMax: 1990}, "year_min rule must not be later than year_max"},

		{"days negative", SmartRules{PlayedWithinDays: -1}, "played_within_days"},
		{"days too many", SmartRules{PlayedWithinDays: MaxSmartDays + 1}, "played_within_days"},
		{"added days too many", SmartRules{AddedWithinDays: MaxSmartDays + 1}, "added_within_days"},
		{"min plays negative", SmartRules{MinPlays: -1}, "min_plays"},
		{"min plays too many", SmartRules{MinPlays: MaxSmartPlays + 1}, "min_plays"},
		{"max plays negative", SmartRules{MaxPlays: ptr(-1)}, "max_plays"},
		{"max plays too many", SmartRules{MaxPlays: ptr(MaxSmartPlays + 1)}, "max_plays"},
		{"min above max", SmartRules{MinPlays: 5, MaxPlays: ptr(2)}, "min_plays rule must not be more than max_plays"},
		{"limit negative", SmartRules{Limit: -1}, "limit"},
		{"limit too large", SmartRules{Limit: MaxSmartLimit + 1}, "limit"},
		{"unknown order", SmartRules{Order: "loudest"}, "order rule"},
		{"the path order is for built-ins", SmartRules{Order: SmartOrderPath}, "order rule"},

		{"NUL in an artist", SmartRules{Artist: "a\x00b"}, "artist rule"},
		{"invalid UTF-8 in a genre", SmartRules{Genre: "\xff\xfe"}, "genre rule"},
		{"album too long", SmartRules{Album: strings.Repeat("x", MaxSmartTextLen+1)}, "album rule"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := tt.rules.Validate()
			if tt.want == "" {
				if err != nil {
					t.Fatalf("Validate() = %v, want nil", err)
				}
				return
			}
			var bad *InvalidRulesError
			if !errors.As(err, &bad) || !strings.Contains(bad.Message, tt.want) {
				t.Fatalf("Validate() = %v, want an InvalidRulesError mentioning %q", err, tt.want)
			}
			if !strings.HasSuffix(bad.Message, ".") || !strings.Contains(bad.Message, " ") {
				t.Errorf("message %q is not a sentence", bad.Message)
			}
		})
	}
}

func TestValidateSmartName(t *testing.T) {
	for name, ok := range map[string]bool{
		"90s rock": true, "  padded  ": true, "": false, "   ": false, "a\x00b": false, "\xff": false,
		strings.Repeat("x", MaxSmartNameLen):   true,
		strings.Repeat("x", MaxSmartNameLen+1): false,
		strings.Repeat("é", MaxSmartNameLen):   true,
	} {
		if err := ValidateSmartName(name); (err == nil) != ok {
			t.Errorf("ValidateSmartName(%q) = %v, want ok=%v", name, err, ok)
		}
	}
}

// A rule left out and a rule set to zero are different for max_plays only, and
// the stored JSON keeps that difference.
func TestSmartRulesJSONKeepsMaxPlaysZero(t *testing.T) {
	raw, err := json.Marshal(SmartRules{MaxPlays: ptr(0), Decade: 1990})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := string(raw), `{"decade":1990,"max_plays":0}`; got != want {
		t.Fatalf("marshal = %s, want %s", got, want)
	}
	var back SmartRules
	if err := json.Unmarshal(raw, &back); err != nil || back.MaxPlays == nil || *back.MaxPlays != 0 || back.Decade != 1990 {
		t.Fatalf("unmarshal = %+v, %v", back, err)
	}
	raw, _ = json.Marshal(SmartRules{})
	if string(raw) != "{}" {
		t.Errorf("empty rules marshal to %s, want {}", raw)
	}
}
