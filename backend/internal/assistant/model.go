// Package assistant is the server side of Tempo's conversation assistant: a
// tool loop that talks to a language model, runs a small set of library and
// playback tools for it, and streams what happens to the app.
//
// The model never touches audio and never sees the user's files. It reads the
// library through tools, and it starts music by asking the app to do so (the
// app owns the queue). A conversation belongs to the user whose session made
// the request, and that user id comes from the session alone.
package assistant

import (
	"context"
	"encoding/json"
	"fmt"
	"time"
)

// Message is one message of a conversation with the model.
type Message struct {
	// Role is system, user, assistant or tool.
	Role    string
	Content string
	// ToolCalls are the calls an assistant message asks for.
	ToolCalls []ToolCall
	// ToolCallID and Name tie a tool message to the call it answers.
	ToolCallID string
	Name       string
}

// ToolCall is a call the model asks for. Arguments is the JSON the model wrote
// and has not been checked. Extra is provider data that has to be sent back
// with the call, such as Gemini's thought signature.
type ToolCall struct {
	ID        string
	Name      string
	Arguments string
	Extra     json.RawMessage
}

// ToolDef describes a tool to the model. Parameters is a JSON schema.
type ToolDef struct {
	Name        string
	Description string
	Parameters  map[string]any
}

// Request is one call to the model.
type Request struct {
	Model     string
	Messages  []Message
	Tools     []ToolDef
	MaxTokens int
}

// Usage is what a call cost in tokens.
type Usage struct {
	InputTokens  int
	OutputTokens int
	// ReasoningTokens are thinking tokens. Some providers do not count them in
	// OutputTokens.
	ReasoningTokens int
}

// Response is what the model answered.
type Response struct {
	Text      string
	ToolCalls []ToolCall
	Finish    string
	Usage     Usage
}

// StreamEvent tells the caller that the model has started to answer. Text is a
// piece of the reply. ToolCall is set when the model starts a tool call, which
// carries no text but is an answer all the same.
type StreamEvent struct {
	Text     string
	ToolCall bool
}

// ModelClient talks to one language model. Chat runs a single call: it reports
// the reply as it streams through emit and returns the whole answer. It must
// return soon after ctx is canceled. A provider that answers 429 is reported
// as *RateLimitedError, and one that answers 503 as *UnavailableError.
type ModelClient interface {
	Chat(ctx context.Context, req Request, emit func(StreamEvent)) (Response, error)
}

// RateLimitedError is a provider's 429, with the wait its Retry-After asked
// for. The service treats one with a wait that ends before the day does as a
// short limit, and any other as the day's quota being used up.
type RateLimitedError struct{ RetryAfter time.Duration }

func (e *RateLimitedError) Error() string { return "the model provider answered 429 (rate limited)" }

// UnavailableError is a provider that is overloaded or down (503).
type UnavailableError struct{ Status int }

func (e *UnavailableError) Error() string {
	return fmt.Sprintf("the model provider answered %d (unavailable)", e.Status)
}

// Error is a failure the app is told about. Status, Code and Message become
// the JSON error envelope when the failure happens before the event stream
// starts, and an error event when it happens during it.
type Error struct {
	Status  int
	Code    string
	Message string
	// Retryable says whether trying again soon can work.
	Retryable bool
	// RetryAfter is how long to wait, when that is known.
	RetryAfter time.Duration
	// ResetAt is when a used-up quota is available again.
	ResetAt time.Time
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }
