package auth

import (
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"
)

// Limiter allows each key at most limit attempts in any sliding window. It is
// built for login: Allow reserves an attempt before the slow password check
// runs, so a burst of parallel guesses cannot all pass a check that only
// counts the ones already finished, and Refund returns the attempt when it
// turns out to have succeeded. Attempts that are refused are not recorded, so
// guessing cannot keep a user locked out beyond the window.
type Limiter struct {
	mu       sync.Mutex
	limit    int
	window   time.Duration
	now      func() time.Time
	maxKeys  int
	attempts map[string][]time.Time
}

// NewLimiter returns a Limiter that allows limit attempts per key in window.
// It remembers at most 10,000 keys. When that many are inside their window, a
// new key takes the place of the one under its limit whose last attempt is the
// oldest, so a flood of new keys can neither refuse a client that has made no
// attempt nor lift a lockout.
func NewLimiter(limit int, window time.Duration, now func() time.Time) *Limiter {
	return &Limiter{limit: limit, window: window, now: now, maxKeys: 10000, attempts: map[string][]time.Time{}}
}

// Allow records an attempt for key and returns 0, or, when key already has
// limit attempts in the window, records nothing and returns how long until the
// oldest attempt leaves the window.
func (l *Limiter) Allow(key string) time.Duration {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	ts, known := l.attempts[key]
	ts = dropOlderThan(ts, now.Add(-l.window))
	if len(ts) >= l.limit {
		l.attempts[key] = ts
		return ts[0].Add(l.window).Sub(now)
	}
	if !known {
		l.makeRoom(now)
	}
	l.attempts[key] = append(ts, now)
	return 0
}

// Refund removes the most recent attempt recorded for key.
func (l *Limiter) Refund(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	ts := l.attempts[key]
	switch {
	case len(ts) > 1:
		l.attempts[key] = ts[:len(ts)-1]
	case len(ts) == 1:
		delete(l.attempts, key)
	}
}

func dropOlderThan(ts []time.Time, cutoff time.Time) []time.Time {
	i := 0
	for i < len(ts) && !ts[i].After(cutoff) {
		i++
	}
	return ts[i:]
}

// makeRoom drops keys whose attempts have all left the window and, when that
// leaves no room for a new key, the key whose last attempt is the oldest among
// those under their limit, so a flood of new keys cannot lift a lockout. Only
// when every key is locked out does the oldest locked key go.
func (l *Limiter) makeRoom(now time.Time) {
	if len(l.attempts) < l.maxKeys {
		return
	}
	cutoff := now.Add(-l.window)
	var open, locked string
	var openAt, lockedAt time.Time
	for k, ts := range l.attempts {
		live := dropOlderThan(ts, cutoff)
		if len(live) == 0 {
			delete(l.attempts, k)
			continue
		}
		last := live[len(live)-1]
		if len(live) < l.limit {
			if open == "" || last.Before(openAt) {
				open, openAt = k, last
			}
		} else if locked == "" || last.Before(lockedAt) {
			locked, lockedAt = k, last
		}
	}
	if len(l.attempts) < l.maxKeys {
		return
	}
	if open != "" {
		delete(l.attempts, open)
	} else {
		delete(l.attempts, locked)
	}
}

func (l *Limiter) size() int {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.attempts)
}

// ClientKey turns a request's remote address into a rate limit key: the IP
// without its port, with IPv4-mapped IPv6 addresses reduced to IPv4, and any
// IPv6 address reduced to its /64, because one client holds a whole /64 and
// could otherwise rotate through addresses at will. An unparsable address is
// returned as it is.
func ClientKey(remoteAddr string) string {
	addr, ok := parseRemote(remoteAddr)
	if !ok {
		return remoteAddr
	}
	if addr.Is6() {
		return netip.PrefixFrom(addr, 64).Masked().String()
	}
	return addr.String()
}

// RequestKey is the rate limit key for a request's client. The X-Forwarded-For
// header is believed only when the direct peer is one of trusted, a reverse
// proxy; then the client is the right-most entry that is not trusted, so a
// client cannot choose its own address by sending the header. Otherwise, or
// when the header cannot be read, the key is the peer's address, as ClientKey gives it.
func RequestKey(r *http.Request, trusted []netip.Prefix) string {
	peer, ok := parseRemote(r.RemoteAddr)
	if !ok || !isTrusted(peer, trusted) {
		return ClientKey(r.RemoteAddr)
	}
	hops := strings.Split(strings.Join(r.Header.Values("X-Forwarded-For"), ","), ",")
	for i := len(hops) - 1; i >= 0; i-- {
		hop, err := netip.ParseAddr(strings.TrimSpace(hops[i]))
		if err != nil {
			break
		}
		if hop = hop.Unmap(); !isTrusted(hop, trusted) {
			return ClientKey(hop.String())
		}
	}
	return ClientKey(r.RemoteAddr)
}

// parseRemote returns the address of a remote address such as "192.0.2.1:443"
// or "[2001:db8::1]:443", with IPv4-mapped IPv6 reduced to IPv4 and the zone removed.
func parseRemote(remoteAddr string) (netip.Addr, bool) {
	host := remoteAddr
	if h, _, err := net.SplitHostPort(remoteAddr); err == nil {
		host = h
	}
	addr, err := netip.ParseAddr(host)
	if err != nil {
		return netip.Addr{}, false
	}
	return addr.Unmap().WithZone(""), true
}

func isTrusted(addr netip.Addr, trusted []netip.Prefix) bool {
	for _, p := range trusted {
		if p.Contains(addr) {
			return true
		}
	}
	return false
}
