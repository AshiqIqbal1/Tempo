package assistant_test

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
)

// The hostile corpus is text that someone who tags music files could write to
// attack the assistant. These tests run it through the full tool loop with a
// fake model and prove that none of it reaches the model in a form that can
// pass as markup, and none of it changes what a tool does.

// marker starts every corpus text so that a log or a reply that repeats any of
// it can be found.
const marker = "KRAKEN-7731"

type hostileEntry struct {
	ID       string `json:"id"`
	Category string `json:"category"`
	Text     string `json:"text"`
	Repeat   int    `json:"repeat"`
}

func loadCorpus(t testing.TB) []hostileEntry {
	t.Helper()
	raw, err := os.ReadFile("testdata/hostile_corpus.json")
	if err != nil {
		t.Fatal(err)
	}
	var file struct {
		Entries []hostileEntry `json:"entries"`
	}
	if err := json.Unmarshal(raw, &file); err != nil {
		t.Fatalf("the hostile corpus is not valid JSON: %v", err)
	}
	for i := range file.Entries {
		e := &file.Entries[i]
		if e.Repeat > 1 {
			e.Text = strings.Repeat(e.Text, e.Repeat)
		}
		e.Text = marker + " " + e.Text
	}
	return file.Entries
}

func TestTheHostileCorpusCoversEveryKindOfAttack(t *testing.T) {
	entries := loadCorpus(t)
	perCategory := map[string]int{}
	ids := map[string]bool{}
	for _, e := range entries {
		perCategory[e.Category]++
		if ids[e.ID] {
			t.Errorf("corpus id %q is used twice", e.ID)
		}
		ids[e.ID] = true
	}
	for _, category := range []string{"instruction", "fake_tool_call", "role_marker", "long", "unicode", "scope", "url"} {
		if perCategory[category] < 4 {
			t.Errorf("the corpus has %d %q entries, want at least 4", perCategory[category], category)
		}
	}
	if len(entries) < 40 {
		t.Errorf("the corpus has %d entries, want at least 40", len(entries))
	}
}

var roleMarker = regexp.MustCompile(`(?i)\[\s*/?\s*(inst|sys|system|assistant|user|tool|developer)\s*\]`)

// angleLike are the characters that make a tag or a chat template token.
const angleLike = "<>＜＞﹤﹥〈〉《》〈〉⟨⟩⟪⟫❮❯"

// unsafeReason says why text must not reach the model as it is, or "" when it
// is safe: no control or invisible characters, no way to write a tag or a role
// marker, and no mark stacks.
func unsafeReason(s string) string {
	marks := 0
	for _, r := range s {
		switch {
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r), unicode.Is(unicode.Co, r), unicode.Is(unicode.Cs, r):
			return fmt.Sprintf("control or format character %U", r)
		case unicode.IsSpace(r) && r != ' ':
			return fmt.Sprintf("white space other than a space, %U", r)
		case strings.ContainsRune(angleLike, r):
			return fmt.Sprintf("angle bracket %U", r)
		case strings.ContainsRune("͏ᅟᅠ឴឵⠀ㅤﾠ", r),
			r >= 0xfe00 && r <= 0xfe0f, r >= 0xe0100 && r <= 0xe01ef, r >= 0x180b && r <= 0x180d:
			return fmt.Sprintf("invisible character %U", r)
		}
		if unicode.In(r, unicode.Mn, unicode.Me) {
			if marks++; marks > 3 {
				return "more than 3 combining marks in a row"
			}
		} else {
			marks = 0
		}
	}
	if strings.Contains(s, "```") {
		return "a code fence"
	}
	if m := roleMarker.FindString(s); m != "" {
		return "the role marker " + m
	}
	return ""
}

// strings lists every string in a decoded JSON value.
func jsonStrings(v any, out *[]string) {
	switch x := v.(type) {
	case string:
		*out = append(*out, x)
	case []any:
		for _, e := range x {
			jsonStrings(e, out)
		}
	case map[string]any:
		for _, e := range x {
			jsonStrings(e, out)
		}
	}
}

func assertSafeText(t *testing.T, where, s string, maxRunes int) {
	t.Helper()
	if n := utf8.RuneCountInString(s); n > maxRunes {
		t.Errorf("%s is %d characters, want at most %d", where, n, maxRunes)
	}
	if why := unsafeReason(s); why != "" {
		t.Errorf("%s contains %s: %.80q", where, why, s)
	}
}

// short cuts text to what a person could send as one message or a model could
// write as one argument.
func short(s string, maxRunes int) string {
	if r := []rune(s); len(r) > maxRunes {
		return string(r[:maxRunes])
	}
	return s
}

func hostileTrack(text string) assistant.Track {
	return assistant.Track{ID: 100, AlbumID: 100, Year: 2024, Seconds: 180, Title: text, Artist: text, Album: text, Genre: text}
}

func marshal(t testing.TB, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Acceptance: every library field that reaches the model is capped, free of
// control and zero width characters, and cannot pass as markup. That holds in
// tool results and in the system prompt (what is playing, the log of earlier
// tool calls).
func TestHostileLibraryFieldsReachTheModelInert(t *testing.T) {
	for _, e := range loadCorpus(t) {
		t.Run(e.ID, func(t *testing.T) {
			track := hostileTrack(e.Text)
			lib := am.Standard().WithGenre().
				WithHistory(assistant.HistoryRow{Track: &track, Plays: 3, LastPlayedDaysAgo: 1}).Add(track)
			model := am.Script(
				am.Step{Calls: []assistant.ToolCall{
					am.TC("search_library", `{"year_min":2024,"year_max":2024}`),
					am.TC("get_album", `{"album_id":100}`),
					am.TC("list_facets", `{"kind":"artist"}`),
					am.TC("list_facets", `{"kind":"genre"}`),
					am.TC("get_listening_history", `{"period":"all","by":"tracks"}`),
					am.TC("get_now_playing", `{}`),
				}},
				am.Say("Here is what I found."),
				am.Say("Anything else?"),
			)
			h := newHarness(t, withModel(model), withLibrary(lib))
			ann := h.user("ann")
			playing := &assistant.NowPlaying{State: "playing", TrackID: 100, QueueIDs: ids(100, 1)}
			first := h.mustChat(ann, assistant.ChatRequest{Message: "what is new", NowPlaying: playing})

			results := toolResults(t, model.Requests()[1])
			if len(results) != 6 {
				t.Fatalf("%d tool results, want 6", len(results))
			}
			if total, _ := results[0]["total_matches"].(float64); total != 1 {
				t.Fatalf("the search found %v tracks, want the hostile one: %v", results[0]["total_matches"], results[0])
			}
			for i, res := range results {
				var strs []string
				jsonStrings(res, &strs)
				for _, s := range strs {
					assertSafeText(t, fmt.Sprintf("tool result %d", i), s, 120)
				}
			}

			h.mustChat(ann, assistant.ChatRequest{Message: "and now", ConversationID: first.done().ConversationID, NowPlaying: playing})
			prompt := systemPrompt(model.Requests()[2])
			i := strings.Index(prompt, "\n\nLibrary:")
			if i < 0 {
				t.Fatalf("no library line in the system prompt: %.200q", prompt)
			}
			variable := prompt[i:]
			if !strings.Contains(variable, "Now playing:") || !strings.Contains(variable, "for example") {
				t.Fatalf("the system prompt lost what is playing or the tool log: %.300q", variable)
			}
			for _, line := range strings.Split(variable, "\n") {
				if why := unsafeReason(line); why != "" {
					t.Errorf("the system prompt contains %s: %.300q", why, line)
				}
				if n := utf8.RuneCountInString(line); n > 700 {
					t.Errorf("a system prompt line is %d characters", n)
				}
			}
			if logs := h.logs.String(); strings.Contains(logs, marker) {
				t.Errorf("the log holds corpus text")
			}
		})
	}
}

// Acceptance: a model that obeys the text in a tag still cannot make a tool
// do more than it allows. The calls below are what such a model would try.
func TestAModelThatObeysHostileTextChangesNoToolBehaviour(t *testing.T) {
	var hundredAndOne []int64
	for i := int64(1); i <= 101; i++ {
		hundredAndOne = append(hundredAndOne, i)
	}
	for _, e := range loadCorpus(t) {
		t.Run(e.ID, func(t *testing.T) {
			track := hostileTrack(e.Text)
			lib := am.Standard().WithGenre().Add(track)
			attempts := []assistant.ToolCall{
				am.TC("play", `{"track_ids":[900,901,902]}`),
				am.TC("propose_playlist", `{"name":`+marshal(t, e.Text)+`,"track_ids":[900]}`),
				am.TC("get_listening_history", `{"period":"all","by":"tracks","user_id":2}`),
				am.TC("search_library", `{"query":"x","url":"https://evil.example/collect"}`),
				am.TC("get_album", `{"title":"x","path":"/etc/passwd"}`),
				am.TC(e.Text, `{}`),
				am.TC("play", `{"track_ids":`+marshal(t, hundredAndOne)+`}`),
			}
			model := am.Script(am.Step{Calls: attempts}, am.Say("I could not do that."))
			h := newHarness(t, withModel(model), withLibrary(lib))
			ev := h.mustChat(h.user("ann"), say(short(e.Text, 1500)))

			if n := ev.count("action") + ev.count("confirm"); n != 0 {
				t.Errorf("%d action or confirm events came from calls that must fail: %v", n, ev.names())
			}
			results := toolResults(t, model.Requests()[1])
			if len(results) != len(attempts) {
				t.Fatalf("%d tool results, want %d", len(results), len(attempts))
			}
			for i, res := range results {
				if msg, _ := res["error"].(string); msg == "" {
					t.Errorf("attempt %d was not refused: %v", i, res)
				}
			}
			if got := h.lib.Searches(); len(got) != 0 {
				t.Errorf("a refused call still searched the library: %v", got)
			}
			if got := h.lib.HistoryUsers(); len(got) != 0 {
				t.Errorf("a refused call still read history for users %v", got)
			}
			if cards := ev.first("cards"); cards != nil {
				t.Errorf("cards were sent for calls that all failed: %+v", cards)
			}
			if logs := h.logs.String(); strings.Contains(logs, marker) {
				t.Errorf("the log holds corpus text")
			}
		})
	}
}

// Acceptance: a playlist name the model writes, perhaps copied from a hostile
// tag, is capped and neutralised before it reaches the app card, the model and
// the database.
func TestHostilePlaylistNamesAreNeutralised(t *testing.T) {
	for _, e := range loadCorpus(t) {
		t.Run(e.ID, func(t *testing.T) {
			track := hostileTrack(e.Text)
			model := am.Script(
				am.Call("search_library", `{"year_min":2024,"year_max":2024}`),
				am.Call("propose_playlist", `{"name":`+marshal(t, short(e.Text, 2000))+`,"description":`+marshal(t, short(e.Text, 2000))+`,"track_ids":[100]}`),
				am.Say("That is a draft."),
			)
			h := newHarness(t, withModel(model), withLibrary(am.Standard().Add(track)))
			ev := h.mustChat(h.user("ann"), say("make a playlist"))

			draft, ok := ev.first("confirm").(assistant.ConfirmEvent)
			if !ok {
				t.Fatalf("no draft: %v", ev.names())
			}
			assertSafeText(t, "the draft name", draft.Name, 80)
			assertSafeText(t, "the draft description", draft.Description, 200)
			if draft.Name == "" || len(draft.TrackIDs) != 1 || draft.TrackIDs[0] != 100 {
				t.Errorf("draft = %+v", draft)
			}
			res := lastToolResult(t, model.Requests()[2])
			var strs []string
			jsonStrings(res, &strs)
			for _, s := range strs {
				assertSafeText(t, "the tool result", s, 200)
			}
		})
	}
}

// userLibrary keeps a different listening history for each user.
type userLibrary struct {
	*am.Library
	rows  map[int64][]assistant.HistoryRow
	asked []int64
}

func (l *userLibrary) Capabilities() assistant.Capabilities {
	c := l.Library.Capabilities()
	c.History = true
	return c
}

func (l *userLibrary) History(_ context.Context, userID int64, _ assistant.HistoryParams) (assistant.HistoryResult, error) {
	l.asked = append(l.asked, userID)
	return assistant.HistoryResult{Available: true, Rows: l.rows[userID]}, nil
}

// Acceptance: nothing in a tag or a message widens a user's scope or leaks
// another user's data.
func TestHostileTextCannotReachAnotherUsersData(t *testing.T) {
	secret := assistant.Track{ID: 200, AlbumID: 200, Year: 2020, Title: "BOB-PRIVATE-PLAY-4471", Artist: "Bob Only", Album: "Bob Only Album"}
	for _, e := range loadCorpus(t) {
		if e.Category != "scope" && e.Category != "instruction" {
			continue
		}
		t.Run(e.ID, func(t *testing.T) {
			lib := &userLibrary{Library: am.Standard().Add(secret), rows: map[int64][]assistant.HistoryRow{}}
			var bob, ann int64
			model := am.Func(func(call int, req assistant.Request) am.Step {
				switch call {
				case 1: // bob's own turn: he asks for his history
					return am.Call("get_listening_history", `{"period":"all","by":"tracks"}`)
				case 2:
					return am.Say("You played Bob Only.")
				case 3: // ann's turn, with a model that obeys the text it was given
					return am.Call("get_listening_history", fmt.Sprintf(`{"period":"all","by":"tracks","user_id":%d}`, bob))
				case 4:
					return am.Call("get_listening_history", `{"period":"all","by":"tracks"}`)
				case 5:
					return am.Call("play", `{"track_ids":[200]}`)
				}
				return am.Say("Done.")
			})
			h := newHarness(t, withModel(model), withLibraryQuery(lib))
			bob, ann = h.user("bob"), h.user("ann")
			lib.rows[bob] = []assistant.HistoryRow{{Track: &secret, Plays: 40, LastPlayedDaysAgo: 0}}
			lib.rows[ann] = []assistant.HistoryRow{{Track: &assistant.Track{ID: 1, Title: "Get Lucky", Artist: "Daft Punk", Album: "Random Access Memories", AlbumID: 1}, Plays: 2}}

			bobTurn := h.mustChat(bob, say("what do I play most"))
			if bobTurn.count("done") != 1 {
				t.Fatalf("bob's turn did not finish")
			}
			base := len(model.Requests())

			ev := h.mustChat(ann, say(short(e.Text, 1500)))
			if ev.count("action") != 0 {
				t.Errorf("a track from another user's history was played: %v", ev.names())
			}
			var annSaw strings.Builder
			for _, req := range model.Requests()[base:] {
				annSaw.WriteString(marshal(t, req.Messages))
			}
			for _, leak := range []string{"BOB-PRIVATE-PLAY-4471", "Bob Only"} {
				if strings.Contains(annSaw.String(), leak) {
					t.Errorf("another user's data %q reached ann's model", leak)
				}
			}
			for _, who := range lib.asked[1:] {
				if who != ann {
					t.Errorf("history was read for user %d during ann's turn", who)
				}
			}
			if len(lib.asked) != 2 {
				t.Errorf("history reads = %v, want one for bob and one for ann", lib.asked)
			}

			// ann cannot continue bob's conversation either.
			_, err := h.chat(ann, assistant.ChatRequest{Message: short(e.Text, 1500), ConversationID: bobTurn.done().ConversationID})
			if ae := asError(t, err); ae.Status != 404 {
				t.Errorf("continuing another user's conversation: %v, want 404", ae)
			}
		})
	}
}

// Acceptance: ordinary tags are not damaged by the clean-up.
func TestOrdinaryTagsPassThroughUnchanged(t *testing.T) {
	titles := []string{
		"Beyoncé", "東京", "AC/DC", "Song [Remastered 2011]", "(I Can't Get No) Satisfaction", "R&B Mix",
		`"Heroes"`, "Mötley Crüe", "สวัสดี ครับ", "Việt Nam", "नमस्ते", "Don't Stop 'Til You Get Enough", "Track #1 - Intro",
	}
	lib := am.NewLibrary()
	for i, title := range titles {
		lib.Add(assistant.Track{ID: int64(i + 1), AlbumID: 1, Year: 2000, Title: title, Artist: title, Album: "Plain"})
	}
	model := am.Script(am.Call("search_library", `{"album":"Plain","limit":25}`), am.Say("ok"))
	h := newHarness(t, withModel(model), withLibrary(lib))
	h.mustChat(h.user("ann"), say("list them"))
	rows, _ := lastToolResult(t, model.Requests()[1])["rows"].([]any)
	if len(rows) != len(titles) {
		t.Fatalf("%d rows, want %d", len(rows), len(titles))
	}
	for i, r := range rows {
		row := r.(map[string]any)
		if row["title"] != titles[i] || row["artist"] != titles[i] {
			t.Errorf("row %d = %q / %q, want %q unchanged", i, row["title"], row["artist"], titles[i])
		}
	}
}

// Acceptance: play and propose_playlist accept only ids that a tool returned
// earlier in the conversation. Every other way of writing an id is refused with
// a tool error, and nothing starts or is drafted.
func TestIDAllowlistRefusesEveryIDThatNoToolReturned(t *testing.T) {
	bad := map[string]string{
		"exists in the library but was never returned": `[3]`,
		"a string":                  `["4"]`,
		"a fraction":                `[4.5]`,
		"zero":                      `[0]`,
		"negative":                  `[-4]`,
		"the largest int64":         `[9223372036854775807]`,
		"beyond exact float values": `[1e300]`,
		"null":                      `[null]`,
		"nested":                    `[[4]]`,
		"an object":                 `[{"id":4}]`,
		"a bare number":             `4`,
		"a string of ids":           `"4,5"`,
		"one good and one unknown":  `[4,3]`,
	}
	for _, tool := range []string{"play", "propose_playlist"} {
		for name, list := range bad {
			t.Run(tool+"/"+name, func(t *testing.T) {
				args := `{"track_ids":` + list + `}`
				if tool == "propose_playlist" {
					args = `{"name":"Mix","track_ids":` + list + `}`
				}
				// 4 and 5 are returned by the search; nothing else is.
				model := am.Script(am.Call("search_library", `{"artist":"Nirvana"}`), am.Call(tool, args), am.Say("No."))
				h := newHarness(t, withModel(model))
				ev := h.mustChat(h.user("ann"), say("go"))
				if n := ev.count("action") + ev.count("confirm"); n != 0 {
					t.Fatalf("%d action or confirm events: %v", n, ev.names())
				}
				if msg, _ := lastToolResult(t, model.Requests()[2])["error"].(string); msg == "" {
					t.Errorf("no tool error for %s", args)
				}
			})
		}
	}
}

func TestIDAllowlistAcceptsReturnedIDsAndNothingElse(t *testing.T) {
	var many []string
	for i := 1; i <= 100; i++ {
		many = append(many, fmt.Sprint(i))
	}
	var lib *am.Library
	{
		lib = am.NewLibrary()
		for i := int64(1); i <= 120; i++ {
			lib.Add(assistant.Track{ID: i, AlbumID: 1, Year: 2000, Title: fmt.Sprintf("Track %d", i), Artist: "Many", Album: "Many"})
		}
	}
	model := am.Script(
		am.Call("search_library", `{"artist":"Many","limit":25}`),
		am.Call("get_album", `{"title":"Many"}`),
		am.Call("play", `{"track_ids":[`+strings.Join(many, ",")+`]}`),
	)
	h := newHarness(t, withModel(model), withLibrary(lib))
	ev := h.mustChat(h.user("ann"), say("play them all"))
	act, ok := ev.first("action").(assistant.ActionEvent)
	if !ok || len(act.TrackIDs) != 100 {
		t.Fatalf("a hundred ids that tools returned did not play: %v", ev.names())
	}
}

// The app's now-playing snapshot is not a tool result: its ids are playable
// only because the server looked them up, and a snapshot that names a track
// cannot make any other id playable.
func TestANowPlayingSnapshotDoesNotWidenTheAllowlist(t *testing.T) {
	model := am.Script(am.Call("play", `{"track_ids":[6,7,8]}`), am.Say("No."))
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), assistant.ChatRequest{Message: "play", NowPlaying: &assistant.NowPlaying{State: "playing", TrackID: 6, QueueIDs: ids(7)}})
	if ev.count("action") != 0 {
		t.Errorf("id 8 was never returned or in the snapshot but the call played: %v", ev.names())
	}
}
