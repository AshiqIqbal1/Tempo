package main

import (
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Two-step verification required for administrators, from the operator's side:
// what the server says when it starts with the switch on, and that the way back
// in (tempo admin reset-mfa) keeps working while it is on.

func TestTheServerSaysAtStartupWhenAdminsMustUseTwoStepAndHowManyHaveNotYet(t *testing.T) {
	w := newMFAWorld(t)
	w.account("root", models.RoleAdmin, true)
	w.account("bea", models.RoleAdmin, false)
	w.account("cy", models.RoleAdmin, false)
	w.account("dee", models.RoleUser, false)
	logger, logs := mfaLogger()

	logAdminPolicy(config.Config{MFARequireAdmin: true}, w.d, logger)

	out := logs.String()
	for _, want := range []string{"required for administrators", "admins_without_it=2"} {
		if !strings.Contains(out, want) {
			t.Errorf("the startup line lacks %q: %s", want, out)
		}
	}
	for _, name := range []string{"root", "bea", "cy", "dee"} {
		if strings.Contains(out, name) {
			t.Errorf("the startup line names the account %q: %s", name, out)
		}
	}
}

func TestTheServerSaysNothingAboutTheAdminPolicyWhenItIsOff(t *testing.T) {
	w := newMFAWorld(t)
	w.account("bea", models.RoleAdmin, false)
	logger, logs := mfaLogger()
	logAdminPolicy(config.Config{}, w.d, logger)
	if logs.Len() != 0 {
		t.Errorf("a server without the policy logged: %s", logs.String())
	}
}

// A disabled admin cannot sign in, so it is not one who has yet to set it up.
func TestTheStartupCountIgnoresDisabledAdmins(t *testing.T) {
	w := newMFAWorld(t)
	w.account("root", models.RoleAdmin, true)
	gone := w.account("gone", models.RoleAdmin, false)
	if err := w.d.SetUserDisabled(gone.user.ID, true, w.now); err != nil {
		t.Fatal(err)
	}
	logger, logs := mfaLogger()
	logAdminPolicy(config.Config{MFARequireAdmin: true}, w.d, logger)
	if !strings.Contains(logs.String(), "admins_without_it=0") {
		t.Errorf("log = %s, want admins_without_it=0", logs.String())
	}
}

// The way back in for an admin who lost everything is the server's command, and
// the policy does not get in its way: it needs no session and no code.
func TestResetMFAWorksWhileTheAdminPolicyIsOnAndSaysTheAdminMustSetItUpAgain(t *testing.T) {
	w := newMFAWorld(t)
	root := w.account("root", models.RoleAdmin, true)
	carl := w.account("carl", models.RoleUser, true)
	w.close()

	r := runAdminWith(t, w.dbPath, "", false, map[string]string{"TEMPO_MFA_REQUIRE_ADMIN": "true"}, "reset-mfa", "root")
	if r.code != 0 {
		t.Fatalf("exit %d: %s", r.code, r.errOut.String())
	}
	if out := r.out.String(); !strings.Contains(out, "required for administrators") || !strings.Contains(out, "set it up again") {
		t.Errorf("stdout = %q, want it to say that root must set it up again before doing anything else", out)
	}
	noSecrets(t, r.out.String()+r.errOut.String(), root, carl)

	// A regular user is told no such thing.
	r = runAdminWith(t, w.dbPath, "", false, map[string]string{"TEMPO_MFA_REQUIRE_ADMIN": "true"}, "reset-mfa", "carl")
	if r.code != 0 || strings.Contains(r.out.String(), "required for administrators") {
		t.Errorf("a regular user: exit %d, stdout %q", r.code, r.out.String())
	}

	w.reopen()
	if st := w.status(root); st.Enabled {
		t.Errorf("root still has two-step verification: %+v", st)
	}
}

func TestResetMFAWithoutThePolicyDoesNotMentionIt(t *testing.T) {
	w := newMFAWorld(t)
	w.account("root", models.RoleAdmin, true)
	w.close()
	r := runAdminWith(t, w.dbPath, "", false, nil, "reset-mfa", "root")
	if r.code != 0 || strings.Contains(r.out.String(), "required for administrators") {
		t.Errorf("exit %d, stdout %q", r.code, r.out.String())
	}
}

// An unreadable policy value stops the server, and it stops the admin command
// too, because they read the same configuration. The fix is the same for both.
func TestAnUnreadableAdminPolicyStopsTheAdminCommandLikeTheServer(t *testing.T) {
	w := newMFAWorld(t)
	root := w.account("root", models.RoleAdmin, true)
	w.close()
	r := runAdminWith(t, w.dbPath, "", false, map[string]string{"TEMPO_MFA_REQUIRE_ADMIN": "ture"}, "reset-mfa", "root")
	if r.code != 2 || !strings.Contains(r.errOut.String(), "TEMPO_MFA_REQUIRE_ADMIN") {
		t.Errorf("exit %d stderr %q, want 2 naming TEMPO_MFA_REQUIRE_ADMIN", r.code, r.errOut.String())
	}
	w.reopen()
	w.stillEnrolled(root)
}
