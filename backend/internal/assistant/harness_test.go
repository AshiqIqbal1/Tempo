package assistant_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log/slog"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	_ "modernc.org/sqlite"
)

// syncBuffer is a goroutine-safe sink for the JSON log.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *clock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

// collector is a Sink that keeps every event.
type collector struct {
	mu     sync.Mutex
	events []assistant.Event
}

func (c *collector) Send(ev assistant.Event) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.events = append(c.events, ev)
	return nil
}

func (c *collector) snapshot() events {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append(events(nil), c.events...)
}

type events []assistant.Event

func (e events) names() []string {
	var out []string
	for _, ev := range e {
		out = append(out, ev.EventName())
	}
	return out
}

func (e events) text() string {
	var b strings.Builder
	for _, ev := range e {
		if d, ok := ev.(assistant.DeltaEvent); ok {
			b.WriteString(d.Text)
		}
	}
	return b.String()
}

func (e events) count(name string) int {
	n := 0
	for _, ev := range e {
		if ev.EventName() == name {
			n++
		}
	}
	return n
}

func (e events) first(name string) assistant.Event {
	for _, ev := range e {
		if ev.EventName() == name {
			return ev
		}
	}
	return nil
}

func (e events) done() assistant.DoneEvent {
	ev, _ := e.first("done").(assistant.DoneEvent)
	return ev
}

func (e events) errorEvent() assistant.ErrorEvent {
	ev, _ := e.first("error").(assistant.ErrorEvent)
	return ev
}

type harness struct {
	t      *testing.T
	store  *db.DB
	dbPath string
	lib    *assistanttest.Library
	model  *assistanttest.Model
	svc    *assistant.Service
	clock  *clock
	logs   *syncBuffer
	sleeps []time.Duration
	users  map[string]int64
}

type setup struct {
	lib *assistanttest.Library
	// libq, when set, is the library the service uses instead of lib.
	libq assistant.LibraryQuery
	// client, when set, is the model the service calls instead of model.
	client assistant.ModelClient
	model  *assistanttest.Model
	cfg    assistant.Config
	limits assistant.Limits
}

type option func(*setup)

func withModel(m *assistanttest.Model) option     { return func(s *setup) { s.model = m } }
func withLibrary(l *assistanttest.Library) option { return func(s *setup) { s.lib = l } }

// withModelClient makes the service call this model. The harness's model stays
// the scripted one, which tests then do not use.
func withModelClient(c assistant.ModelClient) option { return func(s *setup) { s.client = c } }

// withLibraryQuery makes the service use a library of its own, such as one that
// answers differently for each user.
func withLibraryQuery(q assistant.LibraryQuery) option { return func(s *setup) { s.libq = q } }
func withLimits(l assistant.Limits) option             { return func(s *setup) { s.limits = l } }
func withConfig(f func(*assistant.Config)) option      { return func(s *setup) { f(&s.cfg) } }

var start = time.Date(2026, 12, 4, 21, 0, 0, 0, time.UTC)

func newHarness(t *testing.T, opts ...option) *harness {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "tempo.db")
	store, err := db.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	s := &setup{
		lib:   assistanttest.Standard(),
		model: assistanttest.Script(),
		cfg:   assistant.Config{Provider: "gemini", Model: "gemini-3.5-flash-lite", APIKey: "test-key", DailyCap: 450},
	}
	for _, o := range opts {
		o(s)
	}
	var query assistant.LibraryQuery = s.lib
	if s.libq != nil {
		query = s.libq
	}
	var client assistant.ModelClient = s.model
	if s.client != nil {
		client = s.client
	}
	h := &harness{t: t, store: store, dbPath: dbPath, lib: s.lib, model: s.model,
		clock: &clock{t: start}, logs: &syncBuffer{}, users: map[string]int64{}}
	logger := slog.New(slog.NewJSONHandler(h.logs, &slog.HandlerOptions{Level: slog.LevelDebug}))
	h.svc = assistant.New(assistant.Options{
		Config:  s.cfg,
		Model:   client,
		Library: query,
		Store:   store,
		Logger:  logger,
		Now:     h.clock.Now,
		Limits:  s.limits,
		Sleep: func(ctx context.Context, d time.Duration) error {
			if err := ctx.Err(); err != nil {
				return err
			}
			h.sleeps = append(h.sleeps, d)
			h.clock.Advance(d)
			return nil
		},
	})
	t.Cleanup(h.svc.Close)
	return h
}

// restart builds a second service over the same database, the way a restart does.
func (h *harness) restart(m *assistanttest.Model, cfg assistant.Config) *assistant.Service {
	h.t.Helper()
	svc := assistant.New(assistant.Options{
		Config: cfg, Model: m, Library: h.lib, Store: h.store,
		Logger: slog.New(slog.NewJSONHandler(h.logs, nil)), Now: h.clock.Now,
	})
	h.t.Cleanup(svc.Close)
	return svc
}

func (h *harness) user(name string) int64 {
	h.t.Helper()
	if id, ok := h.users[name]; ok {
		return id
	}
	u, err := h.store.CreateUser(name, "hash", models.RoleUser, start)
	if err != nil {
		h.t.Fatal(err)
	}
	h.users[name] = u.ID
	return u.ID
}

func say(msg string) assistant.ChatRequest { return assistant.ChatRequest{Message: msg} }

// chat runs one turn to the end. It returns the events and what Begin or Run
// returned.
func (h *harness) chat(userID int64, req assistant.ChatRequest) (events, error) {
	return h.chatCtx(context.Background(), userID, req)
}

func (h *harness) chatCtx(ctx context.Context, userID int64, req assistant.ChatRequest) (events, error) {
	h.t.Helper()
	turn, err := h.svc.Begin(ctx, userID, req)
	if err != nil {
		return nil, err
	}
	defer turn.Close()
	c := &collector{}
	err = turn.Run(ctx, c)
	return c.snapshot(), err
}

func (h *harness) mustChat(userID int64, req assistant.ChatRequest) events {
	h.t.Helper()
	ev, err := h.chat(userID, req)
	if err != nil {
		h.t.Fatalf("chat %q: %v", req.Message, err)
	}
	if ev.count("done") != 1 {
		h.t.Fatalf("chat %q did not finish: events %v", req.Message, ev.names())
	}
	return ev
}

func asError(t *testing.T, err error) *assistant.Error {
	t.Helper()
	var ae *assistant.Error
	if !errors.As(err, &ae) {
		t.Fatalf("error %v is not an *assistant.Error", err)
	}
	return ae
}

// toolResults returns the content of every tool message in a request after
// the last user message, in order, each decoded as JSON.
func toolResults(t *testing.T, req assistant.Request) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, m := range req.Messages {
		if m.Role != "tool" {
			continue
		}
		var v map[string]any
		if err := json.Unmarshal([]byte(m.Content), &v); err != nil {
			t.Fatalf("tool message is not a JSON object: %q: %v", m.Content, err)
		}
		out = append(out, v)
	}
	return out
}

func lastToolResult(t *testing.T, req assistant.Request) map[string]any {
	t.Helper()
	all := toolResults(t, req)
	if len(all) == 0 {
		t.Fatalf("the request has no tool message: %+v", req.Messages)
	}
	return all[len(all)-1]
}

func systemPrompt(req assistant.Request) string {
	if len(req.Messages) > 0 && req.Messages[0].Role == "system" {
		return req.Messages[0].Content
	}
	return ""
}

// rawQuery runs a query on the database file with a separate connection.
func (h *harness) rawQuery(query string, args ...any) []string {
	h.t.Helper()
	conn, err := sql.Open("sqlite", h.dbPath)
	if err != nil {
		h.t.Fatal(err)
	}
	defer conn.Close()
	rows, err := conn.Query(query, args...)
	if err != nil {
		h.t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var s sql.NullString
		if err := rows.Scan(&s); err != nil {
			h.t.Fatal(err)
		}
		out = append(out, s.String)
	}
	return out
}

func ids(vals ...int64) []int64 { return vals }
