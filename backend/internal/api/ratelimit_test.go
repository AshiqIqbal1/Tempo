package api

import (
	"fmt"
	"net/http"
	"testing"
)

// A flood of other usernames within the window must not reset alice's
// lockout. The flood goes straight to the username limiter, which is the
// boundary every sign-in passes through, because 10,000 HTTP logins would be
// slow and the address limit would stop them first.
func TestUsernameLockoutSurvivesAFloodOfOtherNames(t *testing.T) {
	e := newEnv(t)
	for i := 1; i <= 10; i++ {
		assertError(t, e.tryLogin("alice", "wrong password"), http.StatusUnauthorized, "invalid_credentials")
	}
	for i := range 10000 {
		e.handler.userLimiter.Allow(fmt.Sprintf("flood-%d", i))
	}
	rec := e.tryLogin("alice", "wrong password")
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
}

// The same holds for a client address: its 30 used attempts survive a flood
// of other addresses within the window.
func TestAddressLockoutSurvivesAFloodOfOtherAddresses(t *testing.T) {
	e := newEnv(t)
	const attacker = "203.0.113.7:40000"
	for i := 1; i <= 30; i++ {
		assertError(t, loginVia(e, attacker, "", fmt.Sprintf("ghost%d", i), "wrong password"), http.StatusUnauthorized, "invalid_credentials")
	}
	for i := range 10000 {
		e.handler.ipLimiter.Allow(fmt.Sprintf("10.%d.%d.1", i/256, i%256))
	}
	rec := loginVia(e, attacker, "", adminName, adminPassword)
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
}
