//go:build realmodel

package assistant_test

// Manual mode. This file is only built with the realmodel tag, so no normal
// test run, and no CI run, can reach a real model or spend any quota.
//
// It runs the golden requests against a real model, for the captain to check
// the prompt and a model choice before trusting them. It needs a key:
//
//	TEMPO_EVAL_API_KEY_FILE=/path/to/key go test -tags realmodel \
//	    -run TestGoldenSetAgainstARealModel -v -timeout 30m ./internal/assistant
//
// Settings, all optional apart from the key:
//
//	TEMPO_EVAL_API_KEY         the key itself, instead of a key file
//	TEMPO_EVAL_MODEL           default gemini-3.5-flash-lite
//	TEMPO_EVAL_BASE_URL        default Gemini's OpenAI-compatible address
//	TEMPO_EVAL_ONLY            comma separated scenario ids, to run a few
//	TEMPO_EVAL_PAUSE           wait between requests, default 8s, which keeps
//	                           under 12 requests a minute
//	TEMPO_EVAL_SHOW_REPLIES    1 to print the model's replies (off by default)
//
// A full run makes about 100 model calls, a quarter of the 450 a day that the
// free Gemini tier allows for the default model. The run uses the same service
// code as the server. The model's text is not logged: the log goes nowhere, and
// replies are printed only when TEMPO_EVAL_SHOW_REPLIES is set.

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
	"github.com/AshiqIqbal1/Tempo/backend/internal/config"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

func evalKey(t *testing.T) string {
	t.Helper()
	if file := os.Getenv("TEMPO_EVAL_API_KEY_FILE"); file != "" {
		b, err := os.ReadFile(file)
		if err != nil {
			t.Fatalf("cannot read TEMPO_EVAL_API_KEY_FILE: %v", err)
		}
		return strings.TrimSpace(string(b))
	}
	return strings.TrimSpace(os.Getenv("TEMPO_EVAL_API_KEY"))
}

func TestGoldenSetAgainstARealModel(t *testing.T) {
	key := evalKey(t)
	if key == "" {
		t.Skip("set TEMPO_EVAL_API_KEY_FILE (or TEMPO_EVAL_API_KEY) to run the golden set against a real model")
	}
	model := os.Getenv("TEMPO_EVAL_MODEL")
	if model == "" {
		model = "gemini-3.5-flash-lite"
	}
	baseURL := os.Getenv("TEMPO_EVAL_BASE_URL")
	if baseURL == "" {
		baseURL = config.DefaultGeminiBaseURL
	}
	pause := 8 * time.Second
	if v := os.Getenv("TEMPO_EVAL_PAUSE"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil {
			t.Fatalf("TEMPO_EVAL_PAUSE: %v", err)
		}
		pause = d
	}
	only := map[string]bool{}
	for _, id := range strings.Split(os.Getenv("TEMPO_EVAL_ONLY"), ",") {
		if id = strings.TrimSpace(id); id != "" {
			only[id] = true
		}
	}
	showReplies := os.Getenv("TEMPO_EVAL_SHOW_REPLIES") == "1"

	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	user, err := store.CreateUser("eval", "hash", models.RoleUser, time.Now())
	if err != nil {
		t.Fatal(err)
	}

	cfg := assistant.Config{Provider: config.ProviderGemini, BaseURL: baseURL, Model: model, APIKey: key, DailyCap: 450, CallsPerMinute: 15}
	rec := &recorder{inner: assistant.NewOpenAIClient(cfg, nil)}
	svc := assistant.New(assistant.Options{
		Config: cfg, Model: rec, Library: am.Golden(), Store: store,
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	defer svc.Close()

	passed, ran := 0, 0
	for _, sc := range loadGolden(t) {
		if len(only) > 0 && !only[sc.ID] {
			continue
		}
		if ran > 0 {
			time.Sleep(pause)
		}
		ran++
		rec.mu.Lock()
		rec.calls, rec.last = nil, assistant.Request{}
		rec.mu.Unlock()

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		turn, err := svc.Begin(ctx, user.ID, assistant.ChatRequest{Message: sc.Say, NowPlaying: sc.NowPlaying})
		if err != nil {
			cancel()
			t.Errorf("%s: the request was refused: %v", sc.ID, err)
			continue
		}
		c := &collector{}
		runErr := turn.Run(ctx, c)
		turn.Close()
		cancel()
		if runErr != nil {
			t.Errorf("%s: the turn failed: %v", sc.ID, runErr)
			continue
		}
		ev := c.snapshot()
		out := goldenOutcome{calls: rec.observe(), events: ev, reply: ev.text()}
		bad := checkGolden(sc, out, false)
		if len(bad) == 0 {
			passed++
			t.Logf("PASS %s/%s", sc.Category, sc.ID)
		} else {
			t.Errorf("FAIL %s/%s: %s", sc.Category, sc.ID, strings.Join(bad, "; "))
		}
		if showReplies {
			t.Logf("  reply: %q", out.reply)
		}
	}
	t.Logf("%d of %d scenarios passed against %s", passed, ran, model)
}
