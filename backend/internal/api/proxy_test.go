package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
)

func withTrustedProxies(prefixes ...string) envOption {
	return func(c *envConfig) {
		for _, p := range prefixes {
			c.TrustedProxies = append(c.TrustedProxies, netip.MustParsePrefix(p))
		}
	}
}

// loginVia posts a wrong or right password as a client that reaches the server
// from peer, with the given X-Forwarded-For header (empty for none).
func loginVia(e *testEnv, peer, forwardedFor, username, password string) *httptest.ResponseRecorder {
	e.t.Helper()
	req := httptest.NewRequest(http.MethodPost, "/login", strings.NewReader(loginBody(username, password)))
	req.Header.Set("Content-Type", "application/json")
	req.RemoteAddr = peer
	if forwardedFor != "" {
		req.Header.Set("X-Forwarded-For", forwardedFor)
	}
	return e.serve(req)
}

// A client that is not a trusted proxy cannot pick its address by sending
// X-Forwarded-For, so forged addresses share one sign-in limit.
func TestForwardedForFromAnUntrustedPeerIsIgnored(t *testing.T) {
	e := newEnv(t, withTrustedProxies("127.0.0.1/32"))
	const attacker = "192.0.2.50:40000"
	for i := 1; i <= 30; i++ {
		rec := loginVia(e, attacker, fmt.Sprintf("203.0.113.%d", i), fmt.Sprintf("ghost%d", i), "wrong password")
		assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	}
	rec := loginVia(e, attacker, "203.0.113.99", adminName, adminPassword)
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")
}

// Behind a trusted proxy the client is the address the proxy reports, so one
// client that runs out of attempts does not lock out another.
func TestBehindATrustedProxyEachClientHasItsOwnLimit(t *testing.T) {
	e := newEnv(t, withTrustedProxies("127.0.0.1/32"))
	const proxy = "127.0.0.1:40000"
	for i := 1; i <= 30; i++ {
		rec := loginVia(e, proxy, "198.51.100.1", fmt.Sprintf("ghost%d", i), "wrong password")
		assertError(t, rec, http.StatusUnauthorized, "invalid_credentials")
	}
	rec := loginVia(e, proxy, "198.51.100.1", adminName, adminPassword)
	assertError(t, rec, http.StatusTooManyRequests, "rate_limited")

	decodeSession(t, loginVia(e, proxy, "198.51.100.2", adminName, adminPassword), http.StatusOK)
}
