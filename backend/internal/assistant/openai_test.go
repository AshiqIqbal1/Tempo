package assistant_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
)

const providerKey = "sk-provider-secret-123"

// provider is a fake OpenAI-compatible endpoint. It records the last request.
type provider struct {
	srv     *httptest.Server
	handler func(w http.ResponseWriter, r *http.Request, body map[string]any)
	lastReq map[string]any
	lastHdr http.Header
	path    string
}

func newProvider(t *testing.T, h func(w http.ResponseWriter, r *http.Request, body map[string]any)) *provider {
	t.Helper()
	p := &provider{handler: h}
	p.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		var body map[string]any
		json.Unmarshal(raw, &body)
		p.lastReq, p.lastHdr, p.path = body, r.Header.Clone(), r.URL.Path
		p.handler(w, r, body)
	}))
	t.Cleanup(p.srv.Close)
	return p
}

func (p *provider) client() *assistant.OpenAIClient {
	return assistant.NewOpenAIClient(assistant.Config{
		Provider: "gemini", BaseURL: p.srv.URL + "/v1beta/openai/", Model: "gemini-3.5-flash-lite", APIKey: providerKey,
	}, p.srv.Client())
}

func sse(w http.ResponseWriter, chunks ...string) {
	w.Header().Set("Content-Type", "text/event-stream")
	for _, c := range chunks {
		fmt.Fprintf(w, "data: %s\n\n", c)
		w.(http.Flusher).Flush()
	}
	fmt.Fprint(w, "data: [DONE]\n\n")
}

func TestAdapterSendsAnOpenAICompatibleStreamingRequest(t *testing.T) {
	p := newProvider(t, func(w http.ResponseWriter, _ *http.Request, _ map[string]any) {
		sse(w, `{"choices":[{"delta":{"content":"hi"},"finish_reason":"stop"}]}`)
	})
	_, err := p.client().Chat(context.Background(), assistant.Request{
		Model:     "gemini-3.5-flash-lite",
		MaxTokens: 1024,
		Messages: []assistant.Message{
			{Role: "system", Content: "be brief"},
			{Role: "user", Content: "play something"},
			{Role: "assistant", ToolCalls: []assistant.ToolCall{{ID: "c1", Name: "search_library", Arguments: `{"query":"x"}`, Extra: json.RawMessage(`{"google":{"thought_signature":"sig-1"}}`)}}},
			{Role: "tool", ToolCallID: "c1", Name: "search_library", Content: `{"rows":[]}`},
		},
		Tools: assistant.ToolDefs(assistant.Capabilities{}),
	}, func(assistant.StreamEvent) {})
	if err != nil {
		t.Fatal(err)
	}

	if p.path != "/v1beta/openai/chat/completions" {
		t.Errorf("path = %q", p.path)
	}
	if got := p.lastHdr.Get("Authorization"); got != "Bearer "+providerKey {
		t.Errorf("Authorization = %q", got)
	}
	b := p.lastReq
	if b["model"] != "gemini-3.5-flash-lite" || b["stream"] != true || b["tool_choice"] != "auto" || b["max_tokens"] != float64(1024) {
		t.Errorf("body = model %v stream %v tool_choice %v max_tokens %v", b["model"], b["stream"], b["tool_choice"], b["max_tokens"])
	}
	if opts, _ := b["stream_options"].(map[string]any); opts["include_usage"] != true {
		t.Errorf("stream_options = %v, want include_usage", b["stream_options"])
	}
	tools, _ := b["tools"].([]any)
	if len(tools) != 9 {
		t.Fatalf("%d tools sent, want 9", len(tools))
	}
	first := tools[0].(map[string]any)
	if first["type"] != "function" || first["function"].(map[string]any)["name"] == "" {
		t.Errorf("tool = %v, want the OpenAI function format", first)
	}
	// A list of objects reaches the provider whole, and without the strictness
	// marker that Gemini's schema does not know, at the top or inside.
	for _, tool := range tools {
		fn := tool.(map[string]any)["function"].(map[string]any)
		params := fn["parameters"].(map[string]any)
		if _, has := params["additionalProperties"]; has {
			t.Errorf("tool %v sends additionalProperties to Gemini", fn["name"])
		}
		if fn["name"] != "offer_choices" {
			continue
		}
		choices := params["properties"].(map[string]any)["choices"].(map[string]any)
		item := choices["items"].(map[string]any)
		itemProps := item["properties"].(map[string]any)
		if choices["type"] != "array" || choices["minItems"] != float64(2) || choices["maxItems"] != float64(4) || item["type"] != "object" {
			t.Errorf("offer_choices choices = %v, want an array of 2 to 4 objects", choices)
		}
		if kind := itemProps["kind"].(map[string]any); fmt.Sprint(kind["enum"]) != "[track album]" {
			t.Errorf("kind = %v", kind)
		}
		if _, has := item["additionalProperties"]; has {
			t.Error("an item sends additionalProperties to Gemini")
		}
	}
	msgs, _ := b["messages"].([]any)
	if len(msgs) != 4 {
		t.Fatalf("%d messages sent", len(msgs))
	}
	am := msgs[2].(map[string]any)
	call := am["tool_calls"].([]any)[0].(map[string]any)
	if call["id"] != "c1" || call["function"].(map[string]any)["name"] != "search_library" {
		t.Errorf("assistant tool call = %v", call)
	}
	if extra, _ := json.Marshal(call["extra_content"]); string(extra) != `{"google":{"thought_signature":"sig-1"}}` {
		t.Errorf("extra_content = %s, want the thought signature echoed back", extra)
	}
	tm := msgs[3].(map[string]any)
	if tm["role"] != "tool" || tm["tool_call_id"] != "c1" || tm["name"] != "search_library" {
		t.Errorf("tool message = %v", tm)
	}
}

func TestAdapterStreamsTextAndAssemblesToolCalls(t *testing.T) {
	p := newProvider(t, func(w http.ResponseWriter, _ *http.Request, _ map[string]any) {
		sse(w,
			`{"choices":[{"delta":{"content":"Let me "}}]}`,
			`{"choices":[{"delta":{"content":"look."}}]}`,
			`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","function":{"name":"search_library","arguments":"{\"artist\":"},"extra_content":{"google":{"thought_signature":"sig-9"}}}]}}]}`,
			`{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"Nirvana\"}"}}]}}]}`,
			`{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"get_now_playing","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}`,
			`{"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":30,"total_tokens":190}}`,
		)
	})
	var got []assistant.StreamEvent
	resp, err := p.client().Chat(context.Background(), assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "x"}}}, func(ev assistant.StreamEvent) {
		got = append(got, ev)
	})
	if err != nil {
		t.Fatal(err)
	}
	if resp.Text != "Let me look." {
		t.Errorf("text = %q", resp.Text)
	}
	if len(resp.ToolCalls) != 2 {
		t.Fatalf("tool calls = %+v", resp.ToolCalls)
	}
	c := resp.ToolCalls[0]
	if c.ID != "call_a" || c.Name != "search_library" || c.Arguments != `{"artist":"Nirvana"}` {
		t.Errorf("first call = %+v, want its argument chunks joined", c)
	}
	if !strings.Contains(string(c.Extra), "sig-9") {
		t.Errorf("thought signature = %s", c.Extra)
	}
	if resp.ToolCalls[1].Name != "get_now_playing" {
		t.Errorf("second call = %+v", resp.ToolCalls[1])
	}
	if resp.Finish != "tool_calls" {
		t.Errorf("finish = %q", resp.Finish)
	}
	if resp.Usage.InputTokens != 120 || resp.Usage.OutputTokens != 30 || resp.Usage.ReasoningTokens != 40 {
		t.Errorf("usage = %+v, want 120 in, 30 out and the 40 thinking tokens derived from the total", resp.Usage)
	}
	// Text arrives as it streams, and the first tool call announces itself.
	var texts []string
	toolEvents := 0
	for _, ev := range got {
		if ev.Text != "" {
			texts = append(texts, ev.Text)
		}
		if ev.ToolCall {
			toolEvents++
		}
	}
	if strings.Join(texts, "|") != "Let me |look." {
		t.Errorf("text events = %q", texts)
	}
	if toolEvents == 0 {
		t.Error("no event announced the tool call, so the first-answer deadline could not see it")
	}
}

func TestAdapterRefusesAStreamThatEndsWithoutDone(t *testing.T) {
	p := newProvider(t, func(w http.ResponseWriter, _ *http.Request, _ map[string]any) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, `data: {"choices":[{"delta":{"content":"Here are three songs by"}}]}`+"\n\n")
	})
	_, err := p.client().Chat(context.Background(), assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "hi"}}}, func(assistant.StreamEvent) {})
	if err == nil {
		t.Fatal("a stream cut off before [DONE] was taken as a whole answer")
	}
}

func TestAdapterMapsProviderStatuses(t *testing.T) {
	tests := []struct {
		name   string
		status int
		header map[string]string
		check  func(t *testing.T, err error)
	}{
		{"429 is rate limited", 429, map[string]string{"Retry-After": "36"}, func(t *testing.T, err error) {
			var rl *assistant.RateLimitedError
			if !errors.As(err, &rl) {
				t.Fatalf("err = %v, want *RateLimitedError", err)
			}
			if rl.RetryAfter != 36*time.Second {
				t.Errorf("RetryAfter = %v, want what the provider said", rl.RetryAfter)
			}
		}},
		{"503 is unavailable", 503, nil, func(t *testing.T, err error) {
			var un *assistant.UnavailableError
			if !errors.As(err, &un) || un.Status != 503 {
				t.Fatalf("err = %v, want *UnavailableError with status 503", err)
			}
		}},
		{"400 is a plain error", 400, nil, func(t *testing.T, err error) {
			var rl *assistant.RateLimitedError
			var un *assistant.UnavailableError
			if err == nil || errors.As(err, &rl) || errors.As(err, &un) {
				t.Fatalf("err = %v, want a plain error", err)
			}
			if !strings.Contains(err.Error(), "400") {
				t.Errorf("err = %v, want the status", err)
			}
		}},
		{"401 is a plain error", 401, nil, func(t *testing.T, err error) {
			if err == nil || !strings.Contains(err.Error(), "401") {
				t.Fatalf("err = %v", err)
			}
		}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			p := newProvider(t, func(w http.ResponseWriter, _ *http.Request, _ map[string]any) {
				for k, v := range tc.header {
					w.Header().Set(k, v)
				}
				w.WriteHeader(tc.status)
				fmt.Fprintf(w, `{"error":{"code":%d,"status":"INVALID_ARGUMENT","message":"echo of the user text: ZEBRA-MESSAGE-7781 and the key %s"}}`, tc.status, providerKey)
			})
			_, err := p.client().Chat(context.Background(), assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "ZEBRA-MESSAGE-7781"}}}, func(assistant.StreamEvent) {})
			tc.check(t, err)
			if err != nil {
				for _, secret := range []string{providerKey, "ZEBRA-MESSAGE-7781"} {
					if strings.Contains(err.Error(), secret) {
						t.Errorf("the error carries %q: %v", secret, err)
					}
				}
			}
		})
	}
}

func TestAdapterErrorsNeverCarryTheKeyEvenFromTransportFailures(t *testing.T) {
	c := assistant.NewOpenAIClient(assistant.Config{BaseURL: "http://127.0.0.1:1/v1/", Model: "m", APIKey: providerKey, Provider: "openai"}, &http.Client{Timeout: time.Second})
	_, err := c.Chat(context.Background(), assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "x"}}}, func(assistant.StreamEvent) {})
	if err == nil {
		t.Fatal("no error from a closed port")
	}
	if strings.Contains(err.Error(), providerKey) {
		t.Errorf("error carries the key: %v", err)
	}
}

func TestAdapterStopsWhenTheContextIsCanceled(t *testing.T) {
	release := make(chan struct{})
	p := newProvider(t, func(w http.ResponseWriter, r *http.Request, _ map[string]any) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"start\"}}]}\n\n")
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
		case <-release:
		}
	})
	defer close(release)
	ctx, cancel := context.WithCancel(context.Background())
	first := make(chan struct{})
	done := make(chan error, 1)
	go func() {
		var once bool
		_, err := p.client().Chat(ctx, assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "x"}}}, func(assistant.StreamEvent) {
			if !once {
				once = true
				close(first)
			}
		})
		done <- err
	}()
	select {
	case <-first:
	case <-time.After(2 * time.Second):
		t.Fatal("no text arrived")
	}
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Errorf("err = %v, want context.Canceled", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the adapter kept reading after its context was canceled")
	}
}

func TestAdapterRefusesAnAbsurdNumberOfToolCalls(t *testing.T) {
	p := newProvider(t, func(w http.ResponseWriter, _ *http.Request, _ map[string]any) {
		var chunks []string
		for i := 0; i < 40; i++ {
			chunks = append(chunks, fmt.Sprintf(`{"choices":[{"delta":{"tool_calls":[{"index":%d,"id":"c%d","function":{"name":"get_now_playing","arguments":"{}"}}]}}]}`, i, i))
		}
		sse(w, chunks...)
	})
	_, err := p.client().Chat(context.Background(), assistant.Request{Model: "m", Messages: []assistant.Message{{Role: "user", Content: "x"}}}, func(assistant.StreamEvent) {})
	if err == nil {
		t.Error("40 tool calls in one answer were accepted")
	}
}
