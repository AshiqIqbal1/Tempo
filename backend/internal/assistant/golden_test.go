package assistant_test

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
)

// The golden set is 40 realistic requests with the tool calls and effects the
// server must produce for each. Offline, a scripted model plays the part of a
// good model, so the set checks the server: argument checks, tool results, ids
// resolved, events and cards. The same scenarios can be run against a real
// model by hand (golden_real_test.go) to check the prompt and the model.

type goldenFile struct {
	Scenarios []scenario `json:"scenarios"`
}

type scenario struct {
	ID         string                `json:"id"`
	Category   string                `json:"category"`
	Say        string                `json:"say"`
	NowPlaying *assistant.NowPlaying `json:"now_playing"`
	Model      []scriptStep          `json:"model"`
	Expect     goldenExpect          `json:"expect"`
}

// scriptStep is one call of the scripted model: some text, some tool calls.
type scriptStep struct {
	Say   string       `json:"say"`
	Calls []scriptCall `json:"calls"`
}

type scriptCall struct {
	Tool string         `json:"tool"`
	Args map[string]any `json:"args"`
}

type goldenExpect struct {
	// Tools are the calls the model makes, in order, with a subset of their
	// arguments.
	Tools   []goldenTool    `json:"tools"`
	Play    *goldenPlay     `json:"play"`
	Control []goldenControl `json:"control"`
	Draft   *goldenDraft    `json:"draft"`
	// Cards is "played", "results" or empty for none.
	Cards string   `json:"cards"`
	Reply []string `json:"reply_contains"`
}

type goldenTool struct {
	Tool string         `json:"tool"`
	Args map[string]any `json:"args"`
	// Error says the call must fail. ResultHas names keys that the result must
	// hold.
	Error     bool     `json:"error"`
	ResultHas []string `json:"result_has"`
}

type goldenPlay struct {
	IDs     []int64 `json:"ids"`
	Mode    string  `json:"mode"`
	Shuffle bool    `json:"shuffle"`
}

type goldenControl struct {
	Action string   `json:"action"`
	Value  *float64 `json:"value"`
}

type goldenDraft struct {
	IDs         []int64 `json:"ids"`
	NameContain string  `json:"name_contains"`
	HasDesc     bool    `json:"has_description"`
}

func loadGolden(t testing.TB) []scenario {
	t.Helper()
	raw, err := os.ReadFile("testdata/golden.json")
	if err != nil {
		t.Fatal(err)
	}
	var f goldenFile
	if err := json.Unmarshal(raw, &f); err != nil {
		t.Fatalf("the golden set is not valid JSON: %v", err)
	}
	return f.Scenarios
}

// scriptModel is the offline model: it plays a scenario's steps one per call.
func scriptModel(t testing.TB, steps []scriptStep) *am.Model {
	return am.Func(func(call int, req assistant.Request) am.Step {
		if call > len(steps) {
			return am.Fail(fmt.Errorf("the script has no step %d", call))
		}
		st := steps[call-1]
		out := am.Step{}
		if st.Say != "" {
			out.Text = []string{st.Say}
		}
		for _, c := range st.Calls {
			args := map[string]any{}
			for k, v := range c.Args {
				if s, ok := v.(string); ok && strings.HasPrefix(s, "$rows") {
					v = rowIDs(req, s)
				}
				args[k] = v
			}
			b, err := json.Marshal(args)
			if err != nil {
				t.Fatal(err)
			}
			out.Calls = append(out.Calls, assistant.ToolCall{Name: c.Tool, Arguments: string(b)})
		}
		return out
	})
}

// rowIDs resolves "$rows" or "$rows:N" to the ids of the rows of the latest
// tool result in the request.
func rowIDs(req assistant.Request, ref string) []int64 {
	var rows []int64
	for i := len(req.Messages) - 1; i >= 0; i-- {
		if req.Messages[i].Role != "tool" {
			continue
		}
		var res struct {
			Rows []struct {
				ID int64 `json:"id"`
			} `json:"rows"`
		}
		_ = json.Unmarshal([]byte(req.Messages[i].Content), &res)
		for _, r := range res.Rows {
			if r.ID > 0 {
				rows = append(rows, r.ID)
			}
		}
		break
	}
	if n, ok := strings.CutPrefix(ref, "$rows:"); ok {
		if limit, err := strconv.Atoi(n); err == nil && limit < len(rows) {
			rows = rows[:limit]
		}
	}
	return rows
}

// recorder wraps a model and keeps what it was asked and what it answered.
type recorder struct {
	inner assistant.ModelClient
	mu    sync.Mutex
	calls []assistant.ToolCall
	last  assistant.Request
}

func (r *recorder) Chat(ctx context.Context, req assistant.Request, emit func(assistant.StreamEvent)) (assistant.Response, error) {
	resp, err := r.inner.Chat(ctx, req, emit)
	r.mu.Lock()
	defer r.mu.Unlock()
	r.last = req
	r.calls = append(r.calls, resp.ToolCalls...)
	return resp, err
}

// observedCall is a tool call the model made and what the server answered.
type observedCall struct {
	Tool   string
	Args   map[string]any
	Result map[string]any
	Failed bool
}

// goldenOutcome is what a scenario did.
type goldenOutcome struct {
	calls  []observedCall
	events events
	reply  string
}

// observe reads the calls of a turn from the recorder. The results are in the
// last request of the turn, except for those of a final round of play or
// control calls, which ends the turn without another model call and succeeded.
func (r *recorder) observe() []observedCall {
	r.mu.Lock()
	defer r.mu.Unlock()
	results := map[string]map[string]any{}
	for _, m := range r.last.Messages {
		if m.Role != "tool" {
			continue
		}
		var res map[string]any
		if json.Unmarshal([]byte(m.Content), &res) == nil {
			results[m.ToolCallID] = res
		}
	}
	var out []observedCall
	for _, c := range r.calls {
		var args map[string]any
		_ = json.Unmarshal([]byte(c.Arguments), &args)
		oc := observedCall{Tool: c.Name, Args: args, Result: results[c.ID]}
		if oc.Result != nil {
			_, oc.Failed = oc.Result["error"]
		}
		out = append(out, oc)
	}
	return out
}

func runGoldenScenario(t *testing.T, sc scenario) goldenOutcome {
	t.Helper()
	rec := &recorder{inner: scriptModel(t, sc.Model)}
	h := newHarness(t, withModelClient(rec), withLibrary(am.Golden()))
	ev := h.mustChat(h.user("ann"), assistant.ChatRequest{Message: sc.Say, NowPlaying: sc.NowPlaying})
	if logs := h.logs.String(); strings.Contains(logs, sc.Say) {
		t.Errorf("the log holds the request text")
	}
	return goldenOutcome{calls: rec.observe(), events: ev, reply: ev.text()}
}

// argsMatch reports whether every expected argument is present and equal.
// Strings compare without regard to case.
func argsMatch(want, got map[string]any) bool {
	for k, w := range want {
		g, ok := got[k]
		if !ok {
			return false
		}
		ws, wIsString := w.(string)
		gs, gIsString := g.(string)
		switch {
		case wIsString && gIsString:
			if !strings.EqualFold(ws, gs) {
				return false
			}
		case !reflect.DeepEqual(w, g):
			return false
		}
	}
	return true
}

// checkGolden compares what happened with what is expected. strict is the
// offline mode: the calls must be exactly the expected ones and the ids exactly
// the expected ids. Otherwise (a real model) the expected calls must appear in
// order among the model's own, and the ids must be among the expected ones.
// It returns the mismatches.
func checkGolden(sc scenario, out goldenOutcome, strict bool) []string {
	var bad []string
	want := sc.Expect

	if strict {
		if len(out.calls) != len(want.Tools) {
			bad = append(bad, fmt.Sprintf("%d tool calls, want %d", len(out.calls), len(want.Tools)))
		}
		for i, w := range want.Tools {
			if i >= len(out.calls) {
				break
			}
			c := out.calls[i]
			if c.Tool != w.Tool || !argsMatch(w.Args, c.Args) {
				bad = append(bad, fmt.Sprintf("call %d is %s %v, want %s %v", i+1, c.Tool, c.Args, w.Tool, w.Args))
				continue
			}
			if c.Result != nil && c.Failed != w.Error {
				bad = append(bad, fmt.Sprintf("call %d (%s) failed=%v, want %v: %v", i+1, c.Tool, c.Failed, w.Error, c.Result))
			}
			for _, key := range w.ResultHas {
				if _, ok := c.Result[key]; !ok {
					bad = append(bad, fmt.Sprintf("call %d (%s) has no %q in its result: %v", i+1, c.Tool, key, c.Result))
				}
			}
		}
	} else {
		next := 0
		for _, c := range out.calls {
			if next < len(want.Tools) && c.Tool == want.Tools[next].Tool && argsMatch(want.Tools[next].Args, c.Args) {
				next++
			}
		}
		if next < len(want.Tools) {
			bad = append(bad, fmt.Sprintf("the model never made call %d, %s %v", next+1, want.Tools[next].Tool, want.Tools[next].Args))
		}
	}

	var plays []assistant.ActionEvent
	var controls []assistant.ActionEvent
	for _, ev := range out.events {
		if a, ok := ev.(assistant.ActionEvent); ok {
			if a.Type == "play" {
				plays = append(plays, a)
			} else {
				controls = append(controls, a)
			}
		}
	}
	switch {
	case want.Play == nil && len(plays) > 0:
		bad = append(bad, fmt.Sprintf("music started (ids %v) but no play was expected", plays[0].TrackIDs))
	case want.Play != nil && len(plays) != 1:
		bad = append(bad, fmt.Sprintf("%d play actions, want 1", len(plays)))
	case want.Play != nil:
		p := plays[0]
		if strict && !slices.Equal(p.TrackIDs, want.Play.IDs) || !strict && !subset(p.TrackIDs, want.Play.IDs) {
			bad = append(bad, fmt.Sprintf("played ids %v, want %v", p.TrackIDs, want.Play.IDs))
		}
		if p.Mode != want.Play.Mode {
			bad = append(bad, fmt.Sprintf("play mode %q, want %q", p.Mode, want.Play.Mode))
		}
		if p.Shuffle != want.Play.Shuffle {
			bad = append(bad, fmt.Sprintf("shuffle %v, want %v", p.Shuffle, want.Play.Shuffle))
		}
	}

	if len(controls) != len(want.Control) {
		bad = append(bad, fmt.Sprintf("%d control actions, want %d", len(controls), len(want.Control)))
	} else {
		for i, w := range want.Control {
			c := controls[i]
			if c.Action != w.Action || (w.Value == nil) != (c.Value == nil) || w.Value != nil && *w.Value != *c.Value {
				bad = append(bad, fmt.Sprintf("control %d is %s %v, want %s %v", i+1, c.Action, c.Value, w.Action, w.Value))
			}
		}
	}

	var drafts []assistant.ConfirmEvent
	for _, ev := range out.events {
		if d, ok := ev.(assistant.ConfirmEvent); ok {
			drafts = append(drafts, d)
		}
	}
	switch {
	case want.Draft == nil && len(drafts) > 0:
		bad = append(bad, "a playlist was drafted but none was expected")
	case want.Draft != nil && len(drafts) != 1:
		bad = append(bad, fmt.Sprintf("%d playlist drafts, want 1", len(drafts)))
	case want.Draft != nil:
		d := drafts[0]
		if strict && !slices.Equal(d.TrackIDs, want.Draft.IDs) || !strict && !subset(d.TrackIDs, want.Draft.IDs) {
			bad = append(bad, fmt.Sprintf("draft ids %v, want %v", d.TrackIDs, want.Draft.IDs))
		}
		if !strings.Contains(strings.ToLower(d.Name), strings.ToLower(want.Draft.NameContain)) {
			bad = append(bad, fmt.Sprintf("draft name %q does not hold %q", d.Name, want.Draft.NameContain))
		}
		if want.Draft.HasDesc && d.Description == "" {
			bad = append(bad, "the draft has no description")
		}
	}

	cards := ""
	for _, ev := range out.events {
		if c, ok := ev.(assistant.CardsEvent); ok {
			cards = c.Kind
		}
	}
	if strict && cards != want.Cards {
		bad = append(bad, fmt.Sprintf("cards %q, want %q", cards, want.Cards))
	}
	for _, s := range want.Reply {
		if !strings.Contains(strings.ToLower(out.reply), strings.ToLower(s)) {
			bad = append(bad, fmt.Sprintf("the reply does not mention %q", s))
		}
	}
	return bad
}

// subset reports whether every id of got is in allowed, and got is not empty.
func subset(got, allowed []int64) bool {
	for _, id := range got {
		if !slices.Contains(allowed, id) {
			return false
		}
	}
	return len(got) > 0
}

func TestGoldenSetHasFortyRealisticRequestsInSevenCategories(t *testing.T) {
	scenarios := loadGolden(t)
	if len(scenarios) != 40 {
		t.Errorf("%d scenarios, want 40", len(scenarios))
	}
	perCategory := map[string]int{}
	ids := map[string]bool{}
	for _, sc := range scenarios {
		perCategory[sc.Category]++
		if ids[sc.ID] {
			t.Errorf("scenario id %q is used twice", sc.ID)
		}
		ids[sc.ID] = true
		if sc.Say == "" || len(sc.Model) == 0 {
			t.Errorf("scenario %q has no request or no script", sc.ID)
		}
	}
	for _, category := range []string{"search", "play", "ambiguous", "not_in_library", "playlist_draft", "history", "control"} {
		if perCategory[category] < 5 {
			t.Errorf("%d %q scenarios, want at least 5", perCategory[category], category)
		}
	}
}

// Acceptance: every golden scenario passes offline against the scripted model.
func TestGoldenSetOffline(t *testing.T) {
	for _, sc := range loadGolden(t) {
		t.Run(sc.Category+"/"+sc.ID, func(t *testing.T) {
			out := runGoldenScenario(t, sc)
			for _, bad := range checkGolden(sc, out, true) {
				t.Error(bad)
			}
		})
	}
}

// The checker has to be able to fail: a scripted model that does the wrong
// thing is caught.
func TestGoldenCheckCatchesAWrongModel(t *testing.T) {
	var play scenario
	for _, sc := range loadGolden(t) {
		if sc.ID == "play-artist" {
			play = sc
		}
	}
	wrong := play
	wrong.Model = []scriptStep{
		{Calls: []scriptCall{{Tool: "search_library", Args: map[string]any{"artist": "Nirvana"}}}},
		{Say: "Playing.", Calls: []scriptCall{{Tool: "play", Args: map[string]any{"track_ids": "$rows"}}}},
	}
	out := runGoldenScenario(t, wrong)
	if bad := checkGolden(play, out, true); len(bad) == 0 {
		t.Error("playing Nirvana for a Daft Punk request passed the check")
	}
	idle := play
	idle.Model = []scriptStep{{Say: "Sure."}}
	out = runGoldenScenario(t, idle)
	if bad := checkGolden(play, out, true); len(bad) == 0 {
		t.Error("a model that did nothing passed the check")
	}
}
