package config

import (
	"strings"
	"testing"
)

// TEMPO_MFA_REQUIRE_ADMIN is the operator's switch for "administrators must use
// two-step verification". It is read once at startup, so it is constant for the
// life of the process. It must fail closed: a value the server cannot read is an
// error that stops it, never a policy that silently stays off.

func TestTheAdminPolicyIsOffByDefault(t *testing.T) {
	cfg, err := Load(assistantEnv(t, nil))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MFARequireAdmin {
		t.Errorf("MFARequireAdmin is on with nothing in the environment")
	}
}

func TestTheAdminPolicyAcceptsTheUsualSpellingsOfYesAndNo(t *testing.T) {
	for value, want := range map[string]bool{
		"true": true, "TRUE": true, "True": true, "1": true, "yes": true, "on": true, "  true  ": true,
		"false": false, "FALSE": false, "0": false, "no": false, "off": false, "": false, "   ": false,
	} {
		cfg, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_REQUIRE_ADMIN": value}))
		if err != nil {
			t.Errorf("%q: %v", value, err)
			continue
		}
		if cfg.MFARequireAdmin != want {
			t.Errorf("%q: MFARequireAdmin = %v, want %v", value, cfg.MFARequireAdmin, want)
		}
	}
}

// A typo must not turn the policy off without anyone noticing: the server
// refuses to start and the message names the variable and what it accepts.
func TestAnUnreadableAdminPolicyStopsTheServerInsteadOfTurningItOff(t *testing.T) {
	for _, value := range []string{"ture", "enabled", "2", "yes please", "required", "tru"} {
		_, err := Load(assistantEnv(t, map[string]string{"TEMPO_MFA_REQUIRE_ADMIN": value}))
		if err == nil {
			t.Errorf("%q was accepted", value)
			continue
		}
		mustContain(t, err, "TEMPO_MFA_REQUIRE_ADMIN", "true", "false")
		if !strings.Contains(err.Error(), value) {
			t.Errorf("%q: the message does not show the value that was refused: %v", value, err)
		}
	}
}
