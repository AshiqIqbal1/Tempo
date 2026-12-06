package assistant

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const (
	// maxTurnsPerConversation stops one conversation from growing without end.
	maxTurnsPerConversation = 100
	// Retention of a user's conversations: this long, or this many, whichever
	// removes more.
	conversationRetention = 30 * 24 * time.Hour
	maxConversations      = 20
	purgeEvery            = 6 * time.Hour
	// consentVersion changes whenever the consent text or its short form
	// changes, so the app asks every user again once. 2 added the short form.
	consentVersion = 2
)

// Options build a Service.
type Options struct {
	Config  Config
	Model   ModelClient
	Library LibraryQuery
	Store   *db.DB
	Logger  *slog.Logger
	// Now and Sleep are the clock and the wait, replaceable in tests.
	Now   func() time.Time
	Sleep func(context.Context, time.Duration) error
	// Limits default field by field.
	Limits Limits
}

// Service runs conversations. It is safe for concurrent use.
type Service struct {
	cfg     Config
	model   ModelClient
	lib     LibraryQuery
	store   *db.DB
	logger  *slog.Logger
	now     func() time.Time
	sleep   func(context.Context, time.Duration) error
	limits  Limits
	limiter *limiter
	quota   *quota
	pacer   *pacer
	slots   chan struct{}

	stop      context.CancelFunc
	stopped   sync.WaitGroup
	closeOnce sync.Once
}

// New returns a service. With no API key in the config it is off: Begin
// refuses every message and no call is ever made to the model.
func New(o Options) *Service {
	if o.Logger == nil {
		o.Logger = slog.Default()
	}
	if o.Now == nil {
		o.Now = time.Now
	}
	if o.Sleep == nil {
		o.Sleep = realSleep
	}
	limits := o.Limits.withDefaults()
	s := &Service{
		cfg: o.Config, model: o.Model, lib: o.Library, store: o.Store, logger: o.Logger,
		now: o.Now, sleep: o.Sleep, limits: limits,
		limiter: newLimiter(limits, o.Now),
		quota:   newQuota(o.Store, o.Config.Model, o.Config.DailyCap, o.Now, o.Logger),
		pacer:   newPacer(o.Config.CallsPerMinute, o.Now, o.Sleep),
		slots:   make(chan struct{}, limits.GlobalCalls),
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.stop = cancel
	if s.Enabled() && s.store != nil {
		s.stopped.Add(1)
		go s.purgeLoop(ctx)
	}
	return s
}

// Close stops the background work. Turns that are running end when their own
// contexts do.
func (s *Service) Close() {
	s.closeOnce.Do(func() {
		s.stop()
		s.stopped.Wait()
	})
}

// Enabled reports whether the assistant is on, which it is once a key is set.
func (s *Service) Enabled() bool { return s.cfg.Enabled() }

// purgeLoop removes conversations that retention no longer keeps, once at
// start and then every few hours. Conversations are also trimmed whenever a
// user starts a new one.
func (s *Service) purgeLoop(ctx context.Context) {
	defer s.stopped.Done()
	t := time.NewTicker(purgeEvery)
	defer t.Stop()
	for {
		if n, err := s.store.PurgeAssistantConversations(ctx, s.now().Add(-conversationRetention)); err != nil {
			if ctx.Err() != nil {
				return
			}
			s.logger.Warn("assistant purge failed")
		} else if n > 0 {
			s.logger.Info("assistant conversations purged", "conversations", n)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// Status is what the app shows about the assistant.
type Status struct {
	Enabled  bool   `json:"enabled"`
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model,omitempty"`
	// Health is ok, quota_exhausted (the day's calls are used up) or off.
	Health  string     `json:"health"`
	ResetAt *time.Time `json:"reset_at,omitempty"`
	// MessagesLeftToday is what the user may still send in the next 24 hours.
	MessagesLeftToday int          `json:"messages_left_today"`
	Limits            StatusLimits `json:"limits"`
}

// StatusLimits are the per-user limits.
type StatusLimits struct {
	MessagesPerMinute int `json:"messages_per_minute"`
	MessagesPerDay    int `json:"messages_per_day"`
	MessageChars      int `json:"message_chars"`
}

// Status reports the assistant's state for one user. It never includes the key.
func (s *Service) Status(userID int64) Status {
	st := Status{
		Health: "off",
		Limits: StatusLimits{
			MessagesPerMinute: s.limits.PerMinute, MessagesPerDay: s.limits.PerDay, MessageChars: s.limits.MessageChars,
		},
	}
	if !s.Enabled() {
		return st
	}
	st.Enabled, st.Provider, st.Model, st.Health = true, s.cfg.Provider, s.cfg.Model, "ok"
	st.MessagesLeftToday = s.limiter.LeftToday(userID)
	if err := s.quota.Check(context.Background()); err != nil {
		var ae *Error
		if errors.As(err, &ae) && ae.Code == "quota_exhausted" {
			st.Health = "quota_exhausted"
			reset := ae.ResetAt
			st.ResetAt = &reset
		}
	}
	return st
}

// Consent is the text the app shows before the first use. It says who gets what
// the user types and what is sent along.
//
// The short form (Summary, SentShort, NotSentShort and Warning) is what the
// app shows first, on one screen. Text and the two lists are the full note,
// one tap further, in the server's own words.
type Consent struct {
	Version   int    `json:"version"`
	Recipient string `json:"recipient"`
	// Summary is two plain sentences: who gets the messages, and what stays
	// on the server.
	Summary string `json:"summary"`
	// Warning is what the person should know before typing, or nil when there
	// is nothing to add.
	Warning      *string  `json:"warning"`
	SentShort    string   `json:"sent_short"`
	NotSentShort string   `json:"not_sent_short"`
	Text         string   `json:"text"`
	Sent         []string `json:"sent"`
	NotSent      []string `json:"not_sent"`
}

// Consent returns the consent text, or an error when the assistant is off.
func (s *Service) Consent() (Consent, error) {
	if !s.Enabled() {
		return Consent{}, errOff()
	}
	to := s.cfg.Recipient()
	c := Consent{
		Version:      consentVersion,
		Recipient:    to,
		SentShort:    "Your messages, details of tracks it looks up, what is playing, and your listening history when you ask.",
		NotSentShort: "Music files or audio, cover art, file names and folders, passwords, keys, other people's chats.",
		Sent: []string{
			"What you type to the assistant, and its earlier messages in the same conversation.",
			"Details of tracks it looks up for you: title, artist, album, year and length.",
			"What is playing now and what is queued, when you ask about it.",
			"Your listening history, when you ask for it.",
		},
		NotSent: []string{
			"Your music files or any audio.",
			"Cover art.",
			"File names, folders or paths on your server.",
			"Your password, your session or any account details.",
			"The server's API key or any other secret.",
			"Other people's accounts or conversations.",
		},
	}
	const staysHome = " Your music, covers, files and account stay on your server."
	if s.cfg.Provider == "gemini" {
		c.Summary = "Your messages go to Google's Gemini model to get an answer." + staysHome
		warning := "On Google's free tier, Google may use what it receives, and people at Google may read it. " +
			"Do not type anything you would not want Google to read."
		c.Warning = &warning
		c.Text = "To answer, the assistant sends your messages to Google's Gemini model. " +
			"On Google's free tier, Google may use what it receives to improve its products, and people at Google may read it. " +
			"Tempo sends only what is listed below: your messages, details of the tracks it looks up, what is playing, and your listening history when you ask about it. " +
			"Do not type anything into the assistant that you would not want Google to read."
	} else {
		c.Summary = "Your messages go to " + to + ", the model service this server is set up to use, to get an answer." + staysHome
		warning := "That service has its own rules for keeping and using what it receives, and its staff may be able to read it. " +
			"Do not type anything you would not want it to read."
		c.Warning = &warning
		c.Text = "To answer, the assistant sends your messages to " + to + ", the model service this server is set up to use. " +
			"That service has its own rules for keeping and using what it receives, and its staff may be able to read it. " +
			"Tempo sends only what is listed below: your messages, details of the tracks it looks up, what is playing, and your listening history when you ask about it."
	}
	return c, nil
}

func errOff() *Error {
	return &Error{Status: http.StatusServiceUnavailable, Code: "assistant_unavailable", Message: "The assistant is turned off on this server."}
}

// Turn is one admitted message. Run it once, and Close it when done.
type Turn struct {
	s       *Service
	userID  int64
	req     ChatRequest
	release func()

	history models.AssistantContext
	seen    map[int64]bool
	// albums are the album ids that tools returned earlier in the conversation.
	albums map[int64]bool
	now    *nowPlaying
}

// Begin admits a message: it checks the message, the user's limits, the day's
// quota and the conversation, and returns a Turn to run. Its errors are
// *Error values meant for the app. The caller must Close the turn.
func (s *Service) Begin(ctx context.Context, userID int64, req ChatRequest) (*Turn, error) {
	if !s.Enabled() {
		return nil, errOff()
	}
	req, err := req.validate(s.limits.MessageChars)
	if err != nil {
		return nil, err
	}
	release, refund, err := s.limiter.Admit(userID)
	if err != nil {
		s.refused(userID, req, err)
		return nil, err
	}
	t, err := s.admit(ctx, userID, req, release)
	if err != nil {
		refund()
		s.refused(userID, req, err)
		return nil, err
	}
	return t, nil
}

func (s *Service) admit(ctx context.Context, userID int64, req ChatRequest, release func()) (*Turn, error) {
	if err := s.quota.Check(ctx); err != nil {
		return nil, err
	}
	t := &Turn{s: s, userID: userID, req: req, release: release, seen: map[int64]bool{}, albums: map[int64]bool{}}
	if req.ConversationID != 0 {
		h, err := s.store.LoadAssistantConversation(ctx, userID, req.ConversationID, s.limits.HistoryTurns)
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return nil, errChatNotFound()
		case err != nil:
			return nil, internalError(s.logger, "load the conversation", err)
		}
		if h.TurnCount >= maxTurnsPerConversation {
			return nil, &Error{Status: http.StatusConflict, Code: "conflict",
				Message: "That conversation is full. Start a new one."}
		}
		t.history = h
		for _, summary := range h.ToolSummaries {
			for _, rec := range parseSummary(summary) {
				for _, id := range rec.IDs {
					t.seen[id] = true
				}
				for _, id := range rec.Albums {
					t.albums[id] = true
				}
			}
		}
	}
	t.now = s.resolveNowPlaying(ctx, req.NowPlaying)
	if t.now != nil {
		if t.now.track != nil {
			t.seen[t.now.track.ID] = true
			t.albums[t.now.track.AlbumID] = true
		}
		for _, q := range t.now.queue {
			t.seen[q.ID] = true
			t.albums[q.AlbumID] = true
		}
	}
	return t, nil
}

// refused logs a message that was not admitted. It holds the user and the
// reason, never the text.
func (s *Service) refused(userID int64, req ChatRequest, err error) {
	var ae *Error
	code := "internal"
	if errors.As(err, &ae) {
		code = ae.Code
	}
	s.logger.Info("assistant message refused", "request_id", req.RequestID, "user_id", userID, "reason", code)
}

// resolveNowPlaying looks the app's snapshot up in the library. Only ids that
// exist are kept, and none of the app's text is used.
func (s *Service) resolveNowPlaying(ctx context.Context, np *NowPlaying) *nowPlaying {
	if np == nil {
		return nil
	}
	out := &nowPlaying{NowPlaying: *np}
	var ids []int64
	if np.TrackID > 0 {
		ids = append(ids, np.TrackID)
	}
	for _, id := range np.QueueIDs {
		if id > 0 {
			ids = append(ids, id)
		}
	}
	if len(ids) == 0 {
		return out
	}
	tracks, err := s.lib.Tracks(ctx, dedupe(ids))
	if err != nil {
		s.logger.Warn("assistant library call failed", "tool", "now_playing")
		return out
	}
	byID := make(map[int64]Track, len(tracks))
	for _, t := range tracks {
		byID[t.ID] = t
	}
	if t, ok := byID[np.TrackID]; ok {
		out.track = &t
	}
	for _, id := range np.QueueIDs {
		if t, ok := byID[id]; ok {
			out.queue = append(out.queue, t)
		}
	}
	return out
}

// Close frees the user's in-flight slot. It is safe to call more than once.
func (t *Turn) Close() { t.release() }

// turnState collects what a turn used, for its log record.
type turnState struct {
	conversationID int64
	modelCalls     int
	toolRounds     int
	toolCalls      int
	usage          Usage
	droppedLines   int
}

func (st turnState) summary() UsageSummary {
	return UsageSummary{
		InputTokens: st.usage.InputTokens, OutputTokens: st.usage.OutputTokens, ReasoningTokens: st.usage.ReasoningTokens,
		ModelCalls: st.modelCalls, ToolRounds: st.toolRounds,
	}
}

// reply writes the reply to the sink as it streams and remembers it.
type reply struct {
	sink Sink
	err  error
	text strings.Builder
}

func (r *reply) emit(s string) {
	if s == "" || r.err != nil {
		return
	}
	r.text.WriteString(s)
	r.err = r.sink.Send(DeltaEvent{Text: s})
}

func (r *reply) final() string { return strings.TrimSpace(r.text.String()) }

// Run answers the message: it calls the model, runs the tools the model asks
// for, and streams the events to sink. It returns nil after the done event and
// otherwise the error, which it has also sent as an error event, except when
// the client left (ctx was canceled or the sink failed), when nothing more is
// sent.
func (t *Turn) Run(ctx context.Context, sink Sink) (err error) {
	s := t.s
	began := s.now()
	st := &turnState{conversationID: t.history.ConversationID}
	defer t.release()
	defer func() { s.logTurn(t, st, err, s.now().Sub(began)) }()

	parent := ctx
	ctx, cancel := context.WithTimeout(ctx, s.limits.TurnTimeout)
	defer cancel()

	fail := func(err error) error {
		err = s.classify(parent, ctx, err)
		var ae *Error
		if errors.As(err, &ae) {
			_ = sink.Send(errorEvent(ae))
		}
		return err
	}

	if err := sink.Send(StatusEvent{Step: "thinking", Text: "Thinking"}); err != nil {
		return err
	}
	msgs, err := t.messages(ctx)
	if err != nil {
		return fail(err)
	}
	rn := newRunner(s.lib, t.userID, t.seen, t.albums, t.now, newID, func(msg string, args ...any) { s.logger.Warn(msg, args...) })
	tools := ToolDefs(rn.caps)
	out := &reply{sink: sink}

	for {
		resp, err := t.callModel(ctx, Request{Model: s.cfg.Model, Messages: msgs, Tools: tools, MaxTokens: s.limits.MaxTokens}, out, st)
		if err != nil {
			return fail(err)
		}
		if out.err != nil {
			return out.err
		}
		if len(resp.ToolCalls) == 0 {
			break
		}
		if st.toolRounds >= s.limits.ToolRounds {
			return fail(&Error{Status: http.StatusBadGateway, Code: "too_many_steps",
				Message: "The assistant took too many steps to answer. Try asking in a simpler way.", Retryable: true})
		}
		msgs = append(msgs, Message{Role: "assistant", Content: resp.Text, ToolCalls: resp.ToolCalls})
		acting, anyFailed := true, false
		for i, tc := range resp.ToolCalls {
			if err := sink.Send(StatusEvent{Step: "tool", Tool: tc.Name, Text: rn.status(tc.Name)}); err != nil {
				return err
			}
			res := rn.run(ctx, tc, i)
			st.toolCalls++
			if err := ctx.Err(); err != nil {
				return fail(err)
			}
			if res.action != nil {
				if err := sink.Send(*res.action); err != nil {
					return err
				}
			}
			if res.confirm != nil {
				if err := sink.Send(*res.confirm); err != nil {
					return err
				}
			}
			if res.choices != nil {
				if err := sink.Send(*res.choices); err != nil {
					return err
				}
			}
			msgs = append(msgs, Message{Role: "tool", ToolCallID: tc.ID, Name: tc.Name, Content: jsonString(res.body)})
			if tc.Name != "play" && tc.Name != "control_playback" {
				acting = false
			}
			anyFailed = anyFailed || res.failed
		}
		st.toolRounds++
		if acting && !anyFailed {
			// Starting or controlling playback needs no second model call: the
			// reply is the model's own words if it wrote any, else a line made
			// from what was done.
			if out.final() == "" {
				out.emit(rn.templateReply())
			}
			break
		}
	}
	if out.err != nil {
		return out.err
	}

	text := out.final()
	if text == "" {
		// A model that asked or found nothing and then wrote nothing still owes the
		// user the sentence, which is the same every time.
		out.emit(rn.fallbackReply())
		if out.err != nil {
			return out.err
		}
		text = out.final()
	}
	if text == "" {
		return fail(&Error{Status: http.StatusBadGateway, Code: "empty_reply", Retryable: true,
			Message: "The assistant did not answer. Try again."})
	}
	id, err := t.save(ctx, rn, text, st)
	if err != nil {
		return fail(err)
	}
	st.conversationID = id
	if cards := rn.finalCards(); cards != nil {
		if err := sink.Send(*cards); err != nil {
			return err
		}
	}
	if miss := rn.missingEvent(); miss != nil {
		if err := sink.Send(*miss); err != nil {
			return err
		}
	}
	return sink.Send(DoneEvent{ConversationID: id, Turns: t.history.TurnCount + 1, Usage: st.summary()})
}

// messages is the conversation as the model sees it: the system prompt, the
// last turns as plain user and assistant text, and the new message. Tool
// results of earlier turns are never sent again.
func (t *Turn) messages(ctx context.Context) ([]Message, error) {
	s := t.s
	sum, err := s.lib.Summary(ctx)
	if err != nil {
		return nil, internalError(s.logger, "summarise the library", err)
	}
	system := buildSystemPrompt(promptInput{
		caps: s.lib.Capabilities(), summary: sum, now: t.now, voice: t.req.Voice,
		failed: t.req.FailedActions, toolLog: s.toolLog(ctx, t.history.Turns),
	})
	msgs := []Message{{Role: "system", Content: system}}
	for _, turn := range t.history.Turns {
		msgs = append(msgs,
			Message{Role: "user", Content: turn.UserText},
			Message{Role: "assistant", Content: dropToolsUsed(turn.AssistantText)})
	}
	return append(msgs, Message{Role: "user", Content: t.req.Message}), nil
}

// dropToolsUsed removes log lines from text.
func dropToolsUsed(text string) string {
	var b strings.Builder
	f := newReplyFilter(func(s string) { b.WriteString(s) })
	f.Write(text)
	f.Flush()
	return strings.TrimSpace(b.String())
}

// save stores the finished turn and returns its conversation id.
func (t *Turn) save(ctx context.Context, rn *runner, text string, st *turnState) (int64, error) {
	s := t.s
	// The client may leave as the reply ends. The turn is still worth keeping.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
	defer cancel()
	id, err := s.store.AppendAssistantTurn(ctx, models.AssistantTurn{
		UserID: t.userID, ConversationID: t.history.ConversationID,
		Title: Clean(t.req.Message, 60), UserText: t.req.Message, AssistantText: text,
		ToolSummary: summarize(rn.records), TokensIn: st.usage.InputTokens, TokensOut: st.usage.OutputTokens,
		At: s.now(), MaxConversations: maxConversations, Retention: conversationRetention,
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return 0, errChatNotFound()
	case err != nil:
		return 0, internalError(s.logger, "save the turn", err)
	}
	return id, nil
}

// callModel makes one call to the model, with the retry on 503. It streams the
// reply into out as it arrives and adds the call to the turn's totals.
func (t *Turn) callModel(ctx context.Context, req Request, out *reply, st *turnState) (Response, error) {
	s := t.s
	for attempt := 1; ; attempt++ {
		var started atomic.Bool
		hadText := out.final() != ""
		f := newReplyFilter(out.emit)
		emit := func(ev StreamEvent) {
			if ev.Text == "" {
				return
			}
			if hadText && !started.Load() {
				if prev := out.text.String(); !strings.HasSuffix(prev, " ") && !strings.HasSuffix(prev, "\n") {
					out.emit(" ")
				}
			}
			started.Store(true)
			f.Write(ev.Text)
		}
		resp, reserved, err := s.attempt(ctx, req, emit)
		f.Flush()
		if reserved {
			st.modelCalls++
		}
		st.droppedLines += btoi(f.Dropped())
		if err == nil {
			st.usage.InputTokens += resp.Usage.InputTokens
			st.usage.OutputTokens += resp.Usage.OutputTokens
			st.usage.ReasoningTokens += resp.Usage.ReasoningTokens
			s.countTokens(ctx, resp.Usage)
			resp.Text = f.Text()
			return resp, nil
		}
		var unavailable *UnavailableError
		if errors.As(err, &unavailable) && attempt == 1 {
			if serr := s.sleep(ctx, s.limits.RetryDelay); serr != nil {
				return Response{}, serr
			}
			continue
		}
		return Response{}, err
	}
}

func btoi(b bool) int {
	if b {
		return 1
	}
	return 0
}

// attempt waits for a model slot and the pace, counts the call, and makes it.
// reserved says whether the call reached the model, and so was counted.
func (s *Service) attempt(ctx context.Context, req Request, emit func(StreamEvent)) (resp Response, reserved bool, err error) {
	if err := s.acquire(ctx); err != nil {
		return Response{}, false, err
	}
	defer func() { <-s.slots }()
	if err := s.pacer.Wait(ctx, s.limits.PacerMaxWait); err != nil {
		return Response{}, false, err
	}
	if err := s.quota.Reserve(ctx); err != nil {
		return Response{}, false, err
	}

	callCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	var answered, timedOut atomic.Bool
	timer := time.AfterFunc(s.limits.FirstTextTimeout, func() {
		if !answered.Load() {
			timedOut.Store(true)
			cancel()
		}
	})
	defer timer.Stop()
	resp, err = s.model.Chat(callCtx, req, func(ev StreamEvent) {
		// Any first output, text or the start of a tool call, ends the wait.
		if answered.CompareAndSwap(false, true) {
			timer.Stop()
		}
		emit(ev)
	})
	if err != nil && timedOut.Load() && ctx.Err() == nil {
		return Response{}, true, &Error{Status: http.StatusGatewayTimeout, Code: "model_timeout", Retryable: true,
			RetryAfter: 5 * time.Second, Message: "The assistant took too long to start answering. Try again."}
	}
	return resp, true, err
}

// acquire takes one of the slots for concurrent model calls.
func (s *Service) acquire(ctx context.Context) error {
	select {
	case s.slots <- struct{}{}:
		return nil
	default:
	}
	timer := time.NewTimer(s.limits.GlobalWait)
	defer timer.Stop()
	select {
	case s.slots <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return busy(5 * time.Second)
	}
}

func (s *Service) countTokens(ctx context.Context, u Usage) {
	day, _ := pacificDay(s.now())
	ctx = context.WithoutCancel(ctx)
	if err := s.store.AddAssistantTokens(ctx, day, s.cfg.Model, u.InputTokens, u.OutputTokens+u.ReasoningTokens); err != nil {
		s.logger.Warn("assistant token count failed")
	}
}

// classify turns whatever went wrong into the error the app is told about.
// parent is the caller's context and turn is the turn's own, which also ends at
// the turn's deadline.
func (s *Service) classify(parent, turn context.Context, err error) error {
	var ae *Error
	var limited *RateLimitedError
	var unavailable *UnavailableError
	switch {
	case parent.Err() != nil:
		return parent.Err()
	case errors.As(err, &ae):
		return ae
	case errors.As(err, &limited):
		// A provider that says when to try again hit a short limit; one that does
		// not is taken to have used up the day's quota.
		now := s.now()
		_, reset := pacificDay(now)
		if limited.RetryAfter > 0 && now.Add(limited.RetryAfter).Before(reset) {
			return &Error{Status: http.StatusTooManyRequests, Code: "rate_limited", Retryable: true,
				RetryAfter: limited.RetryAfter, Message: "The assistant's model is getting too many requests. Try again in a moment."}
		}
		return exhausted(now, reset)
	case errors.As(err, &unavailable):
		return &Error{Status: http.StatusServiceUnavailable, Code: "model_unavailable", Retryable: true,
			RetryAfter: 10 * time.Second, Message: "The assistant's model is unavailable right now. Try again in a moment."}
	case errors.Is(err, context.DeadlineExceeded) || turn.Err() != nil:
		return &Error{Status: http.StatusGatewayTimeout, Code: "model_timeout", Retryable: true,
			RetryAfter: 5 * time.Second, Message: "The assistant took too long. Try again."}
	}
	// Nothing about the provider's answer is kept: it may echo the user's text.
	return &Error{Status: http.StatusBadGateway, Code: "model_error", Message: "The assistant could not get an answer from its model."}
}

func errorEvent(e *Error) ErrorEvent {
	ev := ErrorEvent{Code: e.Code, Message: e.Message, Retryable: e.Retryable}
	if e.RetryAfter > 0 {
		ev.RetryAfterSeconds = int(math.Ceil(e.RetryAfter.Seconds()))
	}
	if !e.ResetAt.IsZero() {
		reset := e.ResetAt.UTC()
		ev.ResetAt = &reset
	}
	return ev
}

// logTurn writes the one record of a turn: counts, token totals and the
// outcome. It never holds what was asked, answered or found.
func (s *Service) logTurn(t *Turn, st *turnState, err error, took time.Duration) {
	outcome := "ok"
	if err != nil {
		var ae *Error
		switch {
		case errors.As(err, &ae):
			outcome = ae.Code
		case errors.Is(err, context.Canceled):
			outcome = "canceled"
		default:
			outcome = "client_gone"
		}
	}
	s.logger.Info("assistant turn",
		"request_id", t.req.RequestID,
		"user_id", t.userID,
		"conversation_id", st.conversationID,
		"outcome", outcome,
		"model", s.cfg.Model,
		"model_calls", st.modelCalls,
		"tool_rounds", st.toolRounds,
		"tool_calls", st.toolCalls,
		"tokens_in", st.usage.InputTokens,
		"tokens_out", st.usage.OutputTokens,
		"reasoning_tokens", st.usage.ReasoningTokens,
		"reply_lines_dropped", st.droppedLines,
		"duration_ms", took.Milliseconds(),
	)
}

// ---- end of turn ----

func (r *runner) finalCards() *CardsEvent {
	switch {
	case len(r.played) > 0:
		return &CardsEvent{Kind: "played", Items: cardsOf(r.played), Total: len(r.played)}
	case r.drafted, r.asked:
		// A draft or a question has its own cards. The rows of the lookup that came
		// before them would only repeat what the user is asked to pick from.
		return nil
	case len(r.lastRows) > 0:
		return &CardsEvent{Kind: "results", Items: cardsOf(r.lastRows), Total: max(r.lastTotal, len(r.lastRows))}
	}
	return nil
}

// missingEvent says that what the turn looked for is not in the library, with
// the closest tracks it offered. It is nil when nothing was missing.
func (r *runner) missingEvent() *MissingEvent {
	if r.miss == nil {
		return nil
	}
	closest := make([]Card, 0, len(r.miss.closest))
	for _, t := range r.miss.closest {
		closest = append(closest, trackCard(t))
	}
	return &MissingEvent{Query: r.miss.query, Closest: closest}
}

// fallbackReply is the sentence for a turn in which the model asked the user
// which one they mean, or found nothing, and then said nothing.
func (r *runner) fallbackReply() string {
	switch {
	case r.asked:
		return "Which one do you mean?"
	case r.miss != nil && r.miss.query != "":
		return fmt.Sprintf("I could not find %s in your library.", r.miss.query)
	}
	return ""
}

const maxCards = 10

func cardsOf(ts []Track) []Card {
	ts = ts[:min(len(ts), maxCards)]
	cards := make([]Card, len(ts))
	for i, t := range ts {
		cards[i] = trackCard(t)
	}
	return cards
}

// templateReply says what the turn did, for a turn that only played or
// controlled music and in which the model wrote nothing.
func (r *runner) templateReply() string {
	var parts []string
	if n := len(r.played); n > 0 {
		first := r.played[0]
		what := fmt.Sprintf("%s by %s", Field(first.Title, 60), Field(first.Artist, 60))
		if n > 1 {
			what += fmt.Sprintf(" and %d more", n-1)
		}
		switch r.playMode {
		case "next":
			parts = append(parts, "Playing "+what+" next.")
		case "append":
			parts = append(parts, "Added "+what+" to the queue.")
		default:
			parts = append(parts, "Playing "+what+".")
		}
	}
	for _, c := range r.controls {
		parts = append(parts, controlLine(c))
	}
	return strings.Join(parts, " ")
}

func controlLine(c controlDone) string {
	switch c.action {
	case "pause":
		return "Paused."
	case "resume":
		return "Resuming."
	case "next":
		return "Skipping to the next track."
	case "previous":
		return "Going back to the previous track."
	case "stop":
		return "Stopped."
	case "seek":
		sec := int(c.value)
		return fmt.Sprintf("Jumped to %d:%02d.", sec/60, sec%60)
	case "volume_up":
		return "Turning it up."
	case "volume_down":
		return "Turning it down."
	case "set_volume":
		return fmt.Sprintf("Volume set to %d.", int(c.value))
	case "shuffle_on":
		return "Shuffle is on."
	case "shuffle_off":
		return "Shuffle is off."
	case "repeat_off":
		return "Repeat is off."
	case "repeat_all":
		return "Repeating everything."
	case "repeat_one":
		return "Repeating this track."
	}
	return "Done."
}

// ---- stored tool summaries ----

// summarize writes the tool calls of a turn as the JSON that is stored.
func summarize(recs []toolCallRecord) string {
	if len(recs) == 0 {
		return ""
	}
	b, err := json.Marshal(recs)
	if err != nil || len(b) > 16<<10 {
		for i := range recs {
			recs[i].Args = nil
		}
		b, _ = json.Marshal(recs)
	}
	return string(b)
}

// parseSummary reads what summarize wrote. Anything else gives no records.
func parseSummary(s string) []toolCallRecord {
	if s == "" {
		return nil
	}
	var recs []toolCallRecord
	if err := json.Unmarshal([]byte(s), &recs); err != nil {
		return nil
	}
	return recs
}

func jsonString(v any) string {
	b, err := json.Marshal(v)
	if err != nil {
		return `{"error":"the result could not be written"}`
	}
	return string(b)
}

func newID() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err) // crypto/rand does not fail on the supported systems
	}
	return hex.EncodeToString(b[:])
}
