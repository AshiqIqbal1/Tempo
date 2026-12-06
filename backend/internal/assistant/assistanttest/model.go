// Package assistanttest has fakes for testing the assistant without a real
// model: a scripted model client and an in-memory library. It is only meant to
// be imported from tests.
package assistanttest

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
)

// Step is what the fake model does on one call.
type Step struct {
	// Text is streamed as deltas, one per element, before any tool call.
	Text []string
	// Calls are the tool calls the model asks for.
	Calls []assistant.ToolCall
	// Err makes the call fail with this error.
	Err error
	// Block makes the call wait until its context is canceled, like a model
	// that never answers.
	Block bool
	// Delay is how long the call waits before it produces anything.
	Delay time.Duration
	// HoldAfter is how long the call waits after its first output before it
	// returns, like a model that streams slowly.
	HoldAfter time.Duration
	// Usage is what the call reports. The default is 100 tokens in, 10 out.
	Usage assistant.Usage
}

// Say is a step that answers with text.
func Say(parts ...string) Step { return Step{Text: parts} }

// Call is a step that asks for one tool.
func Call(name, argsJSON string) Step { return Step{Calls: []assistant.ToolCall{TC(name, argsJSON)}} }

// Fail is a step that fails with err.
func Fail(err error) Step { return Step{Err: err} }

var callCounter struct {
	mu sync.Mutex
	n  int
}

// TC builds a tool call with a fresh id.
func TC(name, argsJSON string) assistant.ToolCall {
	callCounter.mu.Lock()
	defer callCounter.mu.Unlock()
	callCounter.n++
	return assistant.ToolCall{ID: fmt.Sprintf("call_%d", callCounter.n), Name: name, Arguments: argsJSON}
}

// Model is a fake assistant.ModelClient.
type Model struct {
	// Gate, when set, makes every call wait for it to be closed (or for its
	// context to end) before it does anything.
	Gate chan struct{}

	mu        sync.Mutex
	steps     []Step
	fn        func(call int, req assistant.Request) Step
	requests  []assistant.Request
	calls     int
	canceled  int
	active    int
	maxActive int
}

// Script returns a model that does the given steps, one per call. A call past
// the end of the script fails.
func Script(steps ...Step) *Model { return &Model{steps: steps} }

// Func returns a model whose step is computed from the call number (from 1)
// and the request.
func Func(fn func(call int, req assistant.Request) Step) *Model { return &Model{fn: fn} }

// CallCount is how many times the model was called.
func (m *Model) CallCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.calls
}

// Requests are the requests the model received, in order.
func (m *Model) Requests() []assistant.Request {
	m.mu.Lock()
	defer m.mu.Unlock()
	return append([]assistant.Request(nil), m.requests...)
}

// CanceledCount is how many calls ended because their context was canceled.
func (m *Model) CanceledCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.canceled
}

// Active is how many calls are running now.
func (m *Model) Active() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.active
}

// MaxActive is the most calls that ran at the same time.
func (m *Model) MaxActive() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.maxActive
}

func (m *Model) markCanceled() {
	m.mu.Lock()
	m.canceled++
	m.mu.Unlock()
}

func wait(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-ctx.Done():
		return false
	}
}

// Chat implements assistant.ModelClient.
func (m *Model) Chat(ctx context.Context, req assistant.Request, emit func(assistant.StreamEvent)) (assistant.Response, error) {
	m.mu.Lock()
	m.calls++
	n := m.calls
	m.requests = append(m.requests, cloneRequest(req))
	m.active++
	m.maxActive = max(m.maxActive, m.active)
	var step Step
	var scripted bool
	if m.fn == nil {
		scripted = n-1 < len(m.steps)
		if scripted {
			step = m.steps[n-1]
		}
	}
	m.mu.Unlock()
	defer func() {
		m.mu.Lock()
		m.active--
		m.mu.Unlock()
	}()

	if m.fn != nil {
		step = m.fn(n, req)
	} else if !scripted {
		return assistant.Response{}, errors.New("assistanttest: the script has no step for call " + fmt.Sprint(n))
	}
	if m.Gate != nil {
		select {
		case <-m.Gate:
		case <-ctx.Done():
			m.markCanceled()
			return assistant.Response{}, ctx.Err()
		}
	}
	if step.Delay > 0 && !wait(ctx, step.Delay) {
		m.markCanceled()
		return assistant.Response{}, ctx.Err()
	}
	if step.Block {
		<-ctx.Done()
		m.markCanceled()
		return assistant.Response{}, ctx.Err()
	}
	if step.Err != nil {
		return assistant.Response{}, step.Err
	}

	first := true
	hold := func() bool {
		if first && step.HoldAfter > 0 {
			first = false
			return wait(ctx, step.HoldAfter)
		}
		first = false
		return true
	}
	for _, t := range step.Text {
		emit(assistant.StreamEvent{Text: t})
		if !hold() {
			m.markCanceled()
			return assistant.Response{}, ctx.Err()
		}
	}
	calls := append([]assistant.ToolCall(nil), step.Calls...)
	for i := range calls {
		emit(assistant.StreamEvent{ToolCall: true})
		if calls[i].ID == "" {
			calls[i].ID = TC("", "").ID
		}
		if !hold() {
			m.markCanceled()
			return assistant.Response{}, ctx.Err()
		}
	}
	usage := step.Usage
	if usage == (assistant.Usage{}) {
		usage = assistant.Usage{InputTokens: 100, OutputTokens: 10}
	}
	finish := "stop"
	if len(calls) > 0 {
		finish = "tool_calls"
	}
	return assistant.Response{Text: strings.Join(step.Text, ""), ToolCalls: calls, Finish: finish, Usage: usage}, nil
}

func cloneRequest(r assistant.Request) assistant.Request {
	out := r
	out.Messages = make([]assistant.Message, len(r.Messages))
	for i, msg := range r.Messages {
		msg.ToolCalls = append([]assistant.ToolCall(nil), msg.ToolCalls...)
		out.Messages[i] = msg
	}
	out.Tools = append([]assistant.ToolDef(nil), r.Tools...)
	return out
}
