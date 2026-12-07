package auth

import (
	"fmt"
	"net/http/httptest"
	"net/netip"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func newFakeClock() *fakeClock {
	return &fakeClock{t: time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)}
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

func TestLimiterAllowsLimitAttemptsThenBlocks(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(3, time.Minute, clock.Now)

	for i := range 3 {
		if d := l.Allow("alice"); d != 0 {
			t.Fatalf("attempt %d of 3 was blocked for %v", i+1, d)
		}
	}
	if d := l.Allow("alice"); d <= 0 || d > time.Minute {
		t.Fatalf("attempt 4 of 3: retry after %v, want within (0, 1m]", d)
	}
}

func TestLimiterRetryAfterIsWhenTheOldestAttemptLeavesTheWindow(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(3, time.Minute, clock.Now)

	l.Allow("alice") // t+0
	clock.Advance(10 * time.Second)
	l.Allow("alice") // t+10
	clock.Advance(10 * time.Second)
	l.Allow("alice") // t+20

	if d := l.Allow("alice"); d != 40*time.Second {
		t.Errorf("retry after %v, want 40s (the first attempt leaves the window at t+60s)", d)
	}
	clock.Advance(39 * time.Second)
	if d := l.Allow("alice"); d != time.Second {
		t.Errorf("retry after %v, want 1s", d)
	}
	clock.Advance(time.Second)
	if d := l.Allow("alice"); d != 0 {
		t.Errorf("window passed: still blocked for %v", d)
	}
}

// A refused attempt must not extend the lock, or a locked user could never
// get back in while someone keeps guessing.
func TestLimiterRefusedAttemptsAreNotRecorded(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(2, time.Minute, clock.Now)
	l.Allow("alice")
	l.Allow("alice")
	for range 20 {
		clock.Advance(2 * time.Second)
		if d := l.Allow("alice"); d == 0 {
			t.Fatal("blocked key was released early")
		}
	}
	clock.Advance(21 * time.Second) // 61 s after the first attempts
	if d := l.Allow("alice"); d != 0 {
		t.Errorf("still blocked for %v although the window passed", d)
	}
}

func TestLimiterRefundFreesTheSlot(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(2, time.Minute, clock.Now)
	l.Allow("alice")
	l.Allow("alice")
	if d := l.Allow("alice"); d == 0 {
		t.Fatal("not blocked at the limit")
	}
	l.Refund("alice") // one attempt turned out to be a success
	if d := l.Allow("alice"); d != 0 {
		t.Errorf("blocked for %v after a refund", d)
	}
	l.Refund("nobody") // refunding an unknown key is harmless
}

func TestLimiterKeysAreIndependent(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(2, time.Minute, clock.Now)
	l.Allow("alice")
	l.Allow("alice")
	if d := l.Allow("alice"); d == 0 {
		t.Fatal("alice is not blocked")
	}
	if d := l.Allow("bob"); d != 0 {
		t.Errorf("bob is blocked for %v by alice's attempts", d)
	}
}

// Parallel guesses must not all pass a check that only counts finished failures.
func TestLimiterAdmitsExactlyLimitParallelAttempts(t *testing.T) {
	l := NewLimiter(10, time.Minute, time.Now)
	var admitted atomic.Int32
	var wg sync.WaitGroup
	for range 200 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if l.Allow("alice") == 0 {
				admitted.Add(1)
			}
		}()
	}
	wg.Wait()
	if admitted.Load() != 10 {
		t.Errorf("%d of 200 parallel attempts were admitted, want exactly 10", admitted.Load())
	}
}

func TestLimiterMemoryIsBounded(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(3, time.Minute, clock.Now)
	l.maxKeys = 100
	for i := range 1000 {
		l.Allow(fmt.Sprintf("user-%d", i))
	}
	if n := l.size(); n > 100 {
		t.Errorf("limiter tracks %d keys, want at most 100", n)
	}

	clock.Advance(2 * time.Minute)
	l.Allow("fresh")
	if n := l.size(); n != 1 {
		t.Errorf("limiter tracks %d keys after every attempt expired, want 1", n)
	}
}

func TestLimiterIsSafeForConcurrentUse(t *testing.T) {
	l := NewLimiter(10, time.Minute, time.Now)
	var wg sync.WaitGroup
	for i := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			key := fmt.Sprintf("k%d", i%3)
			for range 200 {
				if l.Allow(key) == 0 {
					l.Refund(key)
				}
			}
		}()
	}
	wg.Wait()
}

func TestClientKey(t *testing.T) {
	for _, tc := range []struct{ remote, want string }{
		{"192.0.2.10:51234", "192.0.2.10"},
		{"192.0.2.10", "192.0.2.10"},
		{"[::ffff:192.0.2.10]:51234", "192.0.2.10"},
		// A client with IPv6 owns a whole /64, so addresses in it share one key.
		{"[2001:db8:1:2:aaaa:bbbb:cccc:dddd]:51234", "2001:db8:1:2::/64"},
		{"[2001:db8:1:2:1111:2222:3333:4444]:80", "2001:db8:1:2::/64"},
		{"[fe80::1%eth0]:80", "fe80::/64"},
		{"not an address", "not an address"},
		{"", ""},
	} {
		if got := ClientKey(tc.remote); got != tc.want {
			t.Errorf("ClientKey(%q) = %q, want %q", tc.remote, got, tc.want)
		}
	}
}

func TestRequestKeyBelievesForwardedForOnlyFromATrustedProxy(t *testing.T) {
	proxy := []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32"), netip.MustParsePrefix("10.0.0.0/8")}
	for _, tc := range []struct {
		name      string
		remote    string
		forwarded []string
		trusted   []netip.Prefix
		want      string
	}{
		{"untrusted peer, forged header ignored", "192.0.2.50:40000", []string{"203.0.113.9"}, proxy, "192.0.2.50"},
		{"no trusted proxies configured", "192.0.2.50:40000", []string{"203.0.113.9"}, nil, "192.0.2.50"},
		{"trusted proxy, client from header", "127.0.0.1:40000", []string{"198.51.100.7"}, proxy, "198.51.100.7"},
		{"a forged leftmost entry does not beat the proxy's appended client", "127.0.0.1:40000", []string{"203.0.113.9, 198.51.100.7"}, proxy, "198.51.100.7"},
		{"chain of trusted proxies is skipped right to left", "127.0.0.1:40000", []string{"203.0.113.9, 10.0.0.2"}, proxy, "203.0.113.9"},
		{"IPv6 client takes its /64", "127.0.0.1:40000", []string{"2001:db8:1:2:aaaa:bbbb:cccc:dddd"}, proxy, "2001:db8:1:2::/64"},
		{"header split over two lines", "127.0.0.1:40000", []string{"203.0.113.9", "198.51.100.7"}, proxy, "198.51.100.7"},
		{"trusted proxy without a header uses the proxy", "127.0.0.1:40000", nil, proxy, "127.0.0.1"},
		{"unreadable header falls back to the proxy", "127.0.0.1:40000", []string{"not an address"}, proxy, "127.0.0.1"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest("POST", "/login", nil)
			req.RemoteAddr = tc.remote
			for _, v := range tc.forwarded {
				req.Header.Add("X-Forwarded-For", v)
			}
			if got := RequestKey(req, tc.trusted); got != tc.want {
				t.Errorf("RequestKey = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestLimiterFullOfLiveKeysStillAdmitsANewClient(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(3, time.Minute, clock.Now)
	l.maxKeys = 100
	l.Allow("quiet")
	clock.Advance(time.Second)
	for i := range 99 {
		l.Allow(fmt.Sprintf("flood-%d", i))
	}
	clock.Advance(time.Second)
	if wait := l.Allow("newcomer"); wait != 0 {
		t.Fatalf("a new client was refused for %v while the limiter was full of other keys", wait)
	}
	if n := l.size(); n > 100 {
		t.Errorf("limiter tracks %d keys, want at most 100", n)
	}
	for range 3 {
		l.Allow("flood-98")
	}
	if wait := l.Allow("flood-98"); wait == 0 {
		t.Error("a key that used up its attempts was let through after a new key was admitted")
	}
}

func TestLimiterFloodOfNewKeysDoesNotLiftALockout(t *testing.T) {
	clock := newFakeClock()
	l := NewLimiter(3, time.Minute, clock.Now)
	l.maxKeys = 100
	for range 3 {
		l.Allow("victim")
	}
	clock.Advance(time.Second)
	for i := range 500 {
		l.Allow(fmt.Sprintf("flood-%d", i))
	}
	if wait := l.Allow("victim"); wait == 0 {
		t.Fatal("a flood of new keys lifted the victim's lockout")
	}
	if n := l.size(); n > 100 {
		t.Errorf("limiter tracks %d keys, want at most 100", n)
	}
}
