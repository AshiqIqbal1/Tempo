package assistant

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// maxToolCallsPerAnswer is far above what the assistant ever needs. A provider
// that streams more is broken or hostile, and its answer is refused.
const maxToolCallsPerAnswer = 16

// maxStreamBytes caps what one answer may read from the provider.
const maxStreamBytes = 8 << 20

// OpenAIClient is a ModelClient for any service that speaks the OpenAI chat
// completions protocol with streaming and tool calls, which includes Google's
// Gemini through its OpenAI compatible address.
type OpenAIClient struct {
	cfg  Config
	http *http.Client
}

// NewOpenAIClient returns a client for cfg. A nil hc gets a client without an
// overall timeout, because an answer streams for a while: the caller's context
// and the service's deadline end a call.
func NewOpenAIClient(cfg Config, hc *http.Client) *OpenAIClient {
	if hc == nil {
		hc = &http.Client{}
	}
	return &OpenAIClient{cfg: cfg, http: hc}
}

type wireToolCall struct {
	ID       string          `json:"id"`
	Type     string          `json:"type"`
	Function wireFunction    `json:"function"`
	Extra    json.RawMessage `json:"extra_content,omitempty"`
}

type wireFunction struct {
	Name      string `json:"name"`
	Arguments string `json:"arguments"`
}

type wireMessage struct {
	Role       string         `json:"role"`
	Content    *string        `json:"content,omitempty"`
	ToolCalls  []wireToolCall `json:"tool_calls,omitempty"`
	ToolCallID string         `json:"tool_call_id,omitempty"`
	Name       string         `json:"name,omitempty"`
}

func (c *OpenAIClient) body(req Request) ([]byte, error) {
	model := req.Model
	if model == "" {
		model = c.cfg.Model
	}
	msgs := make([]wireMessage, 0, len(req.Messages))
	for _, m := range req.Messages {
		w := wireMessage{Role: m.Role, ToolCallID: m.ToolCallID, Name: m.Name}
		if m.Content != "" || len(m.ToolCalls) == 0 {
			content := m.Content
			w.Content = &content
		}
		for _, tc := range m.ToolCalls {
			w.ToolCalls = append(w.ToolCalls, wireToolCall{
				ID: tc.ID, Type: "function", Function: wireFunction{Name: tc.Name, Arguments: tc.Arguments}, Extra: tc.Extra,
			})
		}
		msgs = append(msgs, w)
	}
	body := map[string]any{
		"model":          model,
		"messages":       msgs,
		"stream":         true,
		"stream_options": map[string]any{"include_usage": true},
	}
	if len(req.Tools) > 0 {
		body["tools"] = c.tools(req.Tools)
		body["tool_choice"] = "auto"
	}
	if req.MaxTokens > 0 {
		body["max_tokens"] = req.MaxTokens
	}
	return json.Marshal(body)
}

// tools writes the tool definitions in the OpenAI function format. Gemini's
// compatibility layer takes only the part of JSON schema that its own function
// declarations know, so the strictness marker is left out for it. The server
// checks every argument itself either way.
func (c *OpenAIClient) tools(defs []ToolDef) []map[string]any {
	out := make([]map[string]any, 0, len(defs))
	for _, d := range defs {
		params := d.Parameters
		if c.cfg.Provider == "gemini" {
			params = make(map[string]any, len(d.Parameters))
			for k, v := range d.Parameters {
				if k != "additionalProperties" {
					params[k] = v
				}
			}
		}
		out = append(out, map[string]any{
			"type":     "function",
			"function": map[string]any{"name": d.Name, "description": d.Description, "parameters": params},
		})
	}
	return out
}

type streamChunk struct {
	Choices []struct {
		Delta struct {
			Content   *string `json:"content"`
			ToolCalls []struct {
				Index    int             `json:"index"`
				ID       string          `json:"id"`
				Function wireFunction    `json:"function"`
				Extra    json.RawMessage `json:"extra_content"`
			} `json:"tool_calls"`
		} `json:"delta"`
		FinishReason *string `json:"finish_reason"`
	} `json:"choices"`
	Usage *struct {
		Prompt     int `json:"prompt_tokens"`
		Completion int `json:"completion_tokens"`
		Total      int `json:"total_tokens"`
		Details    *struct {
			Reasoning int `json:"reasoning_tokens"`
		} `json:"completion_tokens_details"`
	} `json:"usage"`
}

// Chat implements ModelClient. Its errors say what the provider answered and
// nothing else: not the key, not the text that was sent, and not the text of the
// provider's own message, which may repeat what was sent.
func (c *OpenAIClient) Chat(ctx context.Context, req Request, emit func(StreamEvent)) (Response, error) {
	payload, err := c.body(req)
	if err != nil {
		return Response{}, errors.New("the model request could not be built")
	}
	url := strings.TrimRight(c.cfg.BaseURL, "/") + "/chat/completions"
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(payload))
	if err != nil {
		return Response{}, errors.New("the model address is not valid")
	}
	httpReq.Header.Set("Content-Type", "application/json")
	httpReq.Header.Set("Accept", "text/event-stream")
	httpReq.Header.Set("Authorization", "Bearer "+c.cfg.APIKey)

	resp, err := c.http.Do(httpReq)
	if err != nil {
		if ctx.Err() != nil {
			return Response{}, ctx.Err()
		}
		// The transport's own error names the address and may name more.
		return Response{}, errors.New("the model provider could not be reached")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return Response{}, statusError(resp)
	}
	return c.read(ctx, io.LimitReader(resp.Body, maxStreamBytes), emit)
}

var statusToken = regexp.MustCompile(`^[A-Za-z0-9_]{1,40}$`)

// statusError maps a failed answer. Only the status code and the provider's
// short status token (such as INVALID_ARGUMENT) are kept.
func statusError(resp *http.Response) error {
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 16<<10))
	switch resp.StatusCode {
	case http.StatusTooManyRequests:
		e := &RateLimitedError{}
		if secs, err := strconv.Atoi(strings.TrimSpace(resp.Header.Get("Retry-After"))); err == nil && secs >= 0 {
			e.RetryAfter = time.Duration(secs) * time.Second
		}
		return e
	case http.StatusServiceUnavailable:
		return &UnavailableError{Status: resp.StatusCode}
	}
	msg := fmt.Sprintf("the model provider answered %d", resp.StatusCode)
	if tok := providerStatus(raw); tok != "" {
		msg += " (" + tok + ")"
	}
	return errors.New(msg)
}

// providerStatus finds error.status in the body, in either shape providers use.
func providerStatus(raw []byte) string {
	type errBody struct {
		Error struct {
			Status string `json:"status"`
		} `json:"error"`
	}
	var one errBody
	var many []errBody
	var tok string
	if json.Unmarshal(raw, &one) == nil {
		tok = one.Error.Status
	} else if json.Unmarshal(raw, &many) == nil && len(many) > 0 {
		tok = many[0].Error.Status
	}
	if statusToken.MatchString(tok) {
		return tok
	}
	return ""
}

func (c *OpenAIClient) read(ctx context.Context, body io.Reader, emit func(StreamEvent)) (Response, error) {
	sc := bufio.NewScanner(body)
	sc.Buffer(make([]byte, 64<<10), 1<<20)

	var (
		out   Response
		text  strings.Builder
		calls = map[int]*ToolCall{}
		order []int
		done  bool
	)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if data == "[DONE]" {
			done = true
			break
		}
		var ch streamChunk
		if err := json.Unmarshal([]byte(data), &ch); err != nil {
			continue
		}
		if u := ch.Usage; u != nil {
			out.Usage = Usage{InputTokens: u.Prompt, OutputTokens: u.Completion}
			if u.Details != nil {
				out.Usage.ReasoningTokens = u.Details.Reasoning
			}
			// Gemini reports thinking tokens only as the gap between the total
			// and the prompt and completion tokens.
			if gap := u.Total - u.Prompt - u.Completion; out.Usage.ReasoningTokens == 0 && gap > 0 {
				out.Usage.ReasoningTokens = gap
			}
		}
		for _, choice := range ch.Choices {
			d := choice.Delta
			if d.Content != nil && *d.Content != "" {
				text.WriteString(*d.Content)
				emit(StreamEvent{Text: *d.Content})
			}
			for _, tc := range d.ToolCalls {
				key := tc.Index
				if prev := calls[key]; prev != nil && tc.ID != "" && prev.ID != "" && tc.ID != prev.ID {
					// A provider that numbers every call 0 still sends each call's own id.
					key = len(order)
					for calls[key] != nil {
						key++
					}
				}
				x := calls[key]
				if x == nil {
					if len(order) >= maxToolCallsPerAnswer {
						return Response{}, errors.New("the model provider answered with too many tool calls")
					}
					x = &ToolCall{}
					calls[key] = x
					order = append(order, key)
					emit(StreamEvent{ToolCall: true})
				}
				if tc.ID != "" {
					x.ID = tc.ID
				}
				if tc.Function.Name != "" {
					x.Name = tc.Function.Name
				}
				x.Arguments += tc.Function.Arguments
				if len(tc.Extra) > 0 && string(tc.Extra) != "null" {
					x.Extra = tc.Extra
				}
			}
			if choice.FinishReason != nil && *choice.FinishReason != "" {
				out.Finish = *choice.FinishReason
			}
		}
	}
	if err := sc.Err(); err != nil {
		if ctx.Err() != nil {
			return Response{}, ctx.Err()
		}
		return Response{}, errors.New("the model provider's answer was cut off")
	}
	if err := ctx.Err(); err != nil {
		return Response{}, err
	}
	if !done {
		return Response{}, errors.New("the model provider's answer was cut off")
	}
	out.Text = text.String()
	for i, key := range order {
		x := calls[key]
		if x.ID == "" {
			x.ID = fmt.Sprintf("call_%d", i+1)
		}
		out.ToolCalls = append(out.ToolCalls, *x)
	}
	return out, nil
}
