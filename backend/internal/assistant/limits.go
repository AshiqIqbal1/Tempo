package assistant

import (
	"fmt"
	"net/http"
	"slices"
	"sync"
	"time"
	_ "time/tzdata" // the Pacific zone must exist on a server image without one
)

// Limits are the assistant's guard rails. A zero field takes its default, so a
// caller sets only what it means to change.
type Limits struct {
	// Per user.
	PerMinute    int // messages a minute
	PerDay       int // messages in any 24 hours
	InFlight     int // messages being answered at once
	MessageChars int // characters in a message

	// Across all users.
	GlobalCalls  int           // concurrent calls to the model
	GlobalWait   time.Duration // how long a call may queue for a slot
	PacerMaxWait time.Duration // how long the per-minute pacer may hold a call

	// One turn.
	ToolRounds       int           // rounds of tool calls
	HistoryTurns     int           // earlier turns the model sees
	MaxTokens        int           // reply budget of one model call
	FirstTextTimeout time.Duration // how long the model may take to start answering
	RetryDelay       time.Duration // pause before the one retry on a 503
	TurnTimeout      time.Duration // the whole turn
}

// DefaultLimits are the limits the server runs with.
func DefaultLimits() Limits {
	return Limits{
		PerMinute:        12,
		PerDay:           150,
		InFlight:         2,
		MessageChars:     2000,
		GlobalCalls:      4,
		GlobalWait:       20 * time.Second,
		PacerMaxWait:     20 * time.Second,
		ToolRounds:       6,
		HistoryTurns:     10,
		MaxTokens:        1024,
		FirstTextTimeout: 30 * time.Second,
		RetryDelay:       3 * time.Second,
		TurnTimeout:      3 * time.Minute,
	}
}

// withDefaults fills every zero field.
func (l Limits) withDefaults() Limits {
	d := DefaultLimits()
	fill := func(v *int, def int) {
		if *v == 0 {
			*v = def
		}
	}
	fillD := func(v *time.Duration, def time.Duration) {
		if *v == 0 {
			*v = def
		}
	}
	fill(&l.PerMinute, d.PerMinute)
	fill(&l.PerDay, d.PerDay)
	fill(&l.InFlight, d.InFlight)
	fill(&l.MessageChars, d.MessageChars)
	fill(&l.GlobalCalls, d.GlobalCalls)
	fill(&l.ToolRounds, d.ToolRounds)
	fill(&l.HistoryTurns, d.HistoryTurns)
	fill(&l.MaxTokens, d.MaxTokens)
	fillD(&l.GlobalWait, d.GlobalWait)
	fillD(&l.PacerMaxWait, d.PacerMaxWait)
	fillD(&l.FirstTextTimeout, d.FirstTextTimeout)
	fillD(&l.RetryDelay, d.RetryDelay)
	fillD(&l.TurnTimeout, d.TurnTimeout)
	return l
}

// limiter enforces the per-user limits. It keeps nothing but time stamps and a
// counter, in memory: a restart gives a user a fresh allowance, which the
// per-model daily counter (stored) keeps from being a way around the provider's
// limit.
type limiter struct {
	limits Limits
	now    func() time.Time

	mu    sync.Mutex
	users map[int64]*userUsage
}

type userUsage struct {
	inFlight int
	times    []time.Time // admitted requests in the last 24 hours, oldest first
}

func newLimiter(l Limits, now func() time.Time) *limiter {
	return &limiter{limits: l.withDefaults(), now: now, users: map[int64]*userUsage{}}
}

// Admit lets one message of the user in, or refuses it with a *Error that says
// when to try again. A refused message uses nothing up. The release function
// frees the in-flight slot, and calling it twice frees it once. The refund
// function also gives the message back to the user's allowance, for a message
// that was refused after it was admitted; it too counts once.
func (l *limiter) Admit(userID int64) (release, refund func(), err error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	l.sweep(now)
	u := l.users[userID]
	if u == nil {
		u = &userUsage{}
		l.users[userID] = u
	}
	u.prune(now)

	if u.inFlight >= l.limits.InFlight {
		return nil, nil, &Error{
			Status: http.StatusTooManyRequests, Code: "rate_limited", Retryable: true,
			RetryAfter: 3 * time.Second,
			Message:    fmt.Sprintf("You already have %d messages being answered. Wait for one to finish.", u.inFlight),
		}
	}
	if n := l.limits.PerMinute; len(u.times) >= n {
		first := u.times[len(u.times)-n]
		if wait := first.Add(time.Minute).Sub(now); wait > 0 {
			return nil, nil, &Error{
				Status: http.StatusTooManyRequests, Code: "rate_limited", Retryable: true,
				RetryAfter: wait,
				Message:    fmt.Sprintf("That is more than %d messages a minute. Try again in a moment.", n),
			}
		}
	}
	if n := l.limits.PerDay; len(u.times) >= n {
		first := u.times[len(u.times)-n]
		return nil, nil, &Error{
			Status: http.StatusTooManyRequests, Code: "rate_limited", Retryable: false,
			RetryAfter: first.Add(24 * time.Hour).Sub(now),
			Message:    fmt.Sprintf("You have used your %d assistant messages for the day.", n),
		}
	}

	u.times = append(u.times, now)
	u.inFlight++
	var once sync.Once
	finish := func(giveBack bool) {
		once.Do(func() {
			l.mu.Lock()
			defer l.mu.Unlock()
			u.inFlight--
			if giveBack {
				if i := slices.Index(u.times, now); i >= 0 {
					u.times = slices.Delete(u.times, i, i+1)
				}
			}
		})
	}
	return func() { finish(false) }, func() { finish(true) }, nil
}

// LeftToday is how many more messages the user may send in the next 24 hours.
func (l *limiter) LeftToday(userID int64) int {
	l.mu.Lock()
	defer l.mu.Unlock()
	u := l.users[userID]
	if u == nil {
		return l.limits.PerDay
	}
	u.prune(l.now())
	return max(l.limits.PerDay-len(u.times), 0)
}

// prune drops requests older than a day.
func (u *userUsage) prune(now time.Time) {
	cut := now.Add(-24 * time.Hour)
	i := 0
	for i < len(u.times) && !u.times[i].After(cut) {
		i++
	}
	if i > 0 {
		u.times = append(u.times[:0], u.times[i:]...)
	}
}

// sweep forgets users that have nothing in flight and nothing in the last day.
func (l *limiter) sweep(now time.Time) {
	if len(l.users) < 64 {
		return
	}
	for id, u := range l.users {
		u.prune(now)
		if u.inFlight == 0 && len(u.times) == 0 {
			delete(l.users, id)
		}
	}
}

var pacific = func() *time.Location {
	loc, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		// tzdata is embedded, so this does not happen. A fixed offset is a safe
		// fallback because it only moves the reset by an hour in summer.
		return time.FixedZone("PST", -8*60*60)
	}
	return loc
}()

// pacificDay is the Pacific calendar day t falls in, and the instant that day
// ends. The provider's free daily quota resets at that instant.
func pacificDay(t time.Time) (day string, resetAt time.Time) {
	p := t.In(pacific)
	y, m, d := p.Date()
	// Midnight of the next calendar day, so a day with 23 or 25 hours is right.
	reset := time.Date(y, m, d+1, 0, 0, 0, 0, pacific)
	return p.Format("2006-01-02"), reset.UTC()
}
