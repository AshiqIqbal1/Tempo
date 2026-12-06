package assistant_test

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
)

// Asking back. When the model is not sure which track or album the user means it
// calls offer_choices with 2 to 4 candidates and a short reason for each, and
// the app shows them as cards. Every id has to be one that a tool returned in
// this conversation, as with play.

func offerCall(items ...string) am.Step {
	return am.Call("offer_choices", `{"choices":[`+strings.Join(items, ",")+`]}`)
}

func jsonText(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}

func trackChoice(id int64, reason string) string {
	return fmt.Sprintf(`{"kind":"track","id":%d,"reason":%s}`, id, jsonText(reason))
}

func albumChoice(id int64, reason string) string {
	return fmt.Sprintf(`{"kind":"album","id":%d,"reason":%s}`, id, jsonText(reason))
}

func choicesOf(t *testing.T, ev events) assistant.ChoicesEvent {
	t.Helper()
	c, ok := ev.first("choices").(assistant.ChoicesEvent)
	if !ok {
		t.Fatalf("no choices event in %v", ev.names())
	}
	return c
}

// candidateAlbumIDs reads the album_id of every candidate in the latest tool
// result of a request.
func candidateAlbumIDs(t *testing.T, req assistant.Request) []int64 {
	t.Helper()
	list, _ := lastToolResult(t, req)["candidates"].([]any)
	var out []int64
	for _, c := range list {
		out = append(out, int64(c.(map[string]any)["album_id"].(float64)))
	}
	if len(out) < 2 {
		t.Fatalf("the latest tool result has no candidates: %v", lastToolResult(t, req))
	}
	return out
}

// The wire shape is the contract with the app, so it is pinned as written.
func TestOfferChoicesSendsTracksWithTheirReasons(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`),
		offerCall(trackChoice(1, "You played it last"), trackChoice(3, "Next in your queue")),
		am.Say("Which one do you mean?"),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play that song"))

	if got := ev.count("choices"); got != 1 {
		t.Fatalf("%d choices events in %v, want 1", got, ev.names())
	}
	want := `{"question":"","items":[` +
		`{"kind":"track","id":1,"title":"Get Lucky","artist":"Daft Punk","album":"Random Access Memories","year":2013,"seconds":201,"reason":"You played it last"},` +
		`{"kind":"track","id":3,"title":"Around the World","artist":"Daft Punk","album":"Homework","year":1997,"seconds":203,"reason":"Next in your queue"}]}`
	if got := marshal(t, choicesOf(t, ev)); got != want {
		t.Errorf("choices event\n got %s\nwant %s", got, want)
	}

	names := ev.names()
	if slices.Index(names, "choices") > slices.Index(names, "delta") {
		t.Errorf("events = %v: the cards come before the question that is written under them", names)
	}
	if ev.text() != "Which one do you mean?" {
		t.Errorf("reply = %q", ev.text())
	}
	if ev.count("action") != 0 {
		t.Error("asking which one started music")
	}
	if ev.count("cards") != 0 {
		t.Errorf("events = %v: the search results must not be shown again under the choices", names)
	}
	result := lastToolResult(t, model.Requests()[2])
	if result["status"] != "shown" {
		t.Errorf("the model was told %v, want that the cards are shown", result)
	}
	if note, _ := result["note"].(string); !strings.Contains(note, "question") {
		t.Errorf("the note %q does not tell the model to write its question", note)
	}
}

// An album is offered by its album_id, as a search row or get_album gives it. It
// goes out as the album's first track, so its cover loads by track id, with the
// album's tracks for Play. The candidates of get_album are usable as they are.
func TestOfferChoicesSendsAnAlbumAsItsFirstTrackWithItsTracks(t *testing.T) {
	model := am.Func(func(call int, req assistant.Request) am.Step {
		switch call {
		case 1:
			return am.Call("get_album", `{"title":"Greatest Hits"}`)
		case 2:
			ids := candidateAlbumIDs(t, req)
			return offerCall(albumChoice(ids[0], "You asked for it earlier"), albumChoice(ids[1], "You played it last"))
		}
		return am.Say("Which one do you mean?")
	})
	h := newHarness(t, withModel(model), withLibrary(am.Golden()))
	ev := h.mustChat(h.user("ann"), say("play greatest hits"))

	want := `{"question":"","items":[` +
		`{"kind":"album","id":30,"title":"Greatest Hits","artist":"Queen","album":"Greatest Hits","year":1981,"seconds":421,"reason":"You asked for it earlier",` +
		`"tracks":[{"id":30,"title":"Don't Stop Me Now","artist":"Queen","album":"Greatest Hits","year":1981,"seconds":210},` +
		`{"id":31,"title":"Bohemian Rhapsody","artist":"Queen","album":"Greatest Hits","year":1981,"seconds":211}]},` +
		`{"kind":"album","id":32,"title":"Greatest Hits","artist":"ABBA","album":"Greatest Hits","year":1992,"seconds":425,"reason":"You played it last",` +
		`"tracks":[{"id":32,"title":"Dancing Queen","artist":"ABBA","album":"Greatest Hits","year":1992,"seconds":212},` +
		`{"id":33,"title":"Mamma Mia","artist":"ABBA","album":"Greatest Hits","year":1992,"seconds":213}]}]}`
	if got := marshal(t, choicesOf(t, ev)); got != want {
		t.Errorf("choices event\n got %s\nwant %s", got, want)
	}
}

func TestOfferChoicesMixesTracksAndAlbumsAndCapsAnAlbumsTracks(t *testing.T) {
	var many []assistant.Track
	for i := int64(1); i <= 120; i++ {
		many = append(many, assistant.Track{ID: 100 + i, AlbumID: 101, Title: fmt.Sprintf("Part %d", i), Artist: "Long Band", Album: "Very Long Album", Year: 2020, Seconds: 60})
	}
	lib := am.Standard()
	for _, tr := range many {
		lib.Add(tr)
	}
	model := am.Script(
		am.Call("search_library", `{"query":"airbag"}`),
		am.Call("search_library", `{"artist":"long band","limit":25}`),
		offerCall(trackChoice(6, "Next in your queue"), albumChoice(101, "You asked for it earlier")),
		am.Say("Which one?"),
	)
	h := newHarness(t, withModel(model), withLibrary(lib))
	ev := h.mustChat(h.user("ann"), say("play the long one"))

	c := choicesOf(t, ev)
	if len(c.Items) != 2 || c.Items[0].Kind != "track" || c.Items[1].Kind != "album" {
		t.Fatalf("items = %+v, want a track then an album", c.Items)
	}
	if c.Items[0].Tracks != nil {
		t.Errorf("a track carries tracks: %+v", c.Items[0].Tracks)
	}
	album := c.Items[1]
	if album.ID != 101 || len(album.Tracks) != 100 || album.Tracks[0].ID != 101 || album.Tracks[99].ID != 200 {
		t.Errorf("album = id %d with %d tracks, want id 101 with the first 100", album.ID, len(album.Tracks))
	}
}

// What the model offers has to be what the library gave it. Anything else is a
// tool error that the model reads, and the app is shown nothing.
func TestOfferChoicesRefusesWhatNoToolReturned(t *testing.T) {
	good1, good2 := trackChoice(1, "You played it last"), trackChoice(3, "Next in your queue")
	tests := []struct {
		name string
		args string
		want string
	}{
		{"a track no tool returned", `{"choices":[` + good1 + `,` + trackChoice(8, "x") + `]}`, "was not returned"},
		{"an album no tool returned", `{"choices":[` + good1 + `,` + albumChoice(99, "x") + `]}`, "album id 99"},
		{"a made up id", `{"choices":[` + trackChoice(404, "x") + `,` + good2 + `]}`, "404"},
		{"one candidate", `{"choices":[` + good1 + `]}`, "2 to 4"},
		{"no candidates", `{"choices":[]}`, "2 to 4"},
		{"five candidates", `{"choices":[` + strings.Join([]string{good1, good2, trackChoice(2, "a"), albumChoice(1, "b"), albumChoice(3, "c")}, ",") + `]}`, "2 to 4"},
		{"the same track twice", `{"choices":[` + good1 + `,` + good1 + `]}`, "twice"},
		{"no reason", `{"choices":[` + good1 + `,{"kind":"track","id":3}]}`, "reason"},
		{"a blank reason", `{"choices":[` + good1 + `,{"kind":"track","id":3,"reason":"   "}]}`, "reason"},
		{"an unknown kind", `{"choices":[` + good1 + `,{"kind":"playlist","id":3,"reason":"x"}]}`, "kind"},
		{"no kind", `{"choices":[` + good1 + `,{"id":3,"reason":"x"}]}`, "kind"},
		{"no id", `{"choices":[` + good1 + `,{"kind":"track","reason":"x"}]}`, "id"},
		{"a field no one told it about", `{"choices":[` + good1 + `,{"kind":"track","id":3,"reason":"x","url":"http://x"}]}`, "url"},
		{"items that are not objects", `{"choices":[1,3]}`, "choices"},
		{"choices that is not a list", `{"choices":"Get Lucky"}`, "choices"},
		{"no choices", `{}`, "choices"},
		{"an argument no one told it about", `{"choices":[` + good1 + `,` + good2 + `],"question":"which?"}`, "question"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			model := am.Script(am.Call("search_library", `{"artist":"Daft"}`), am.Call("offer_choices", tc.args), am.Say("Sorry."))
			h := newHarness(t, withModel(model))
			ev := h.mustChat(h.user("ann"), say("play that"))
			if ev.count("choices") != 0 {
				t.Errorf("an invalid call showed cards: %+v", ev.first("choices"))
			}
			msg, _ := lastToolResult(t, model.Requests()[2])["error"].(string)
			if !strings.Contains(msg, tc.want) {
				t.Errorf("tool error = %q, want it to mention %q", msg, tc.want)
			}
		})
	}
}

// Ids of earlier turns stay valid, like the ids play accepts, and an album that
// get_album offered as a candidate stays valid too.
func TestOfferChoicesAcceptsWhatAnEarlierTurnReturned(t *testing.T) {
	model := am.Func(func(call int, req assistant.Request) am.Step {
		switch call {
		case 1:
			return am.Call("get_album", `{"title":"Greatest Hits"}`)
		case 2:
			return am.Call("search_library", `{"artist":"Radiohead","limit":3}`)
		case 3:
			return am.Say("Two albums share that title. Which one?")
		case 4:
			return offerCall(albumChoice(12, "You asked for it earlier"), trackChoice(2, "You played it last"))
		}
		return am.Say("Which one do you mean?")
	})
	h := newHarness(t, withModel(model), withLibrary(am.Golden()))
	ann := h.user("ann")
	first := h.mustChat(ann, say("play greatest hits"))
	second := h.mustChat(ann, assistant.ChatRequest{Message: "or that radiohead song", ConversationID: first.done().ConversationID})

	if got := choicesOf(t, second); len(got.Items) != 2 || got.Items[0].ID != 30 || got.Items[1].ID != 2 {
		t.Errorf("items = %+v, want the album of the first turn and a track of it", got.Items)
	}
}

func TestOfferChoicesDoesNotAcceptAnIdFromAnotherConversation(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`), am.Say("Here."),
		offerCall(trackChoice(1, "x"), trackChoice(6, "y")), am.Say("Sorry."),
	)
	h := newHarness(t, withModel(model))
	ann := h.user("ann")
	h.mustChat(ann, say("find daft punk"))
	ev := h.mustChat(ann, say("which one"))
	if ev.count("choices") != 0 {
		t.Error("track 6 was never returned in the new conversation, yet it was offered")
	}
}

// What is playing and what is queued are known to the model, so they can be
// offered without a search: "next in your queue" needs no lookup.
func TestOfferChoicesAcceptsWhatIsPlayingAndQueued(t *testing.T) {
	model := am.Script(
		offerCall(trackChoice(6, "Playing now"), trackChoice(7, "Next in your queue")),
		am.Say("Which one do you mean?"),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), assistant.ChatRequest{Message: "play it again", NowPlaying: &assistant.NowPlaying{
		State: "playing", TrackID: 6, QueueIDs: ids(7), QueueLength: 1, Volume: 50,
	}})
	if got := choicesOf(t, ev); len(got.Items) != 2 || got.Items[1].Title != "Paranoid Android" {
		t.Errorf("items = %+v", got.Items)
	}
}

// Asking and playing exclude each other in one turn, and a turn asks once.
func TestOfferChoicesAndPlayDoNotMixInOneTurn(t *testing.T) {
	two := offerCall(trackChoice(1, "You played it last"), trackChoice(3, "Next in your queue"))
	tests := []struct {
		name  string
		steps []am.Step
		want  string
	}{
		{"play after asking", []am.Step{am.Call("search_library", `{"artist":"Daft"}`), two, am.Call("play", `{"track_ids":[1]}`), am.Say("Which?")}, "ask"},
		{"asking twice", []am.Step{am.Call("search_library", `{"artist":"Daft"}`), two, offerCall(trackChoice(1, "a"), trackChoice(2, "b")), am.Say("Which?")}, "already"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			model := am.Script(tc.steps...)
			h := newHarness(t, withModel(model))
			ev := h.mustChat(h.user("ann"), say("play that"))
			if ev.count("action") != 0 {
				t.Error("music started after the user was asked which one")
			}
			if ev.count("choices") != 1 {
				t.Errorf("%d choices events, want the first one only", ev.count("choices"))
			}
			msg, _ := lastToolResult(t, model.Requests()[3])["error"].(string)
			if !strings.Contains(msg, tc.want) {
				t.Errorf("tool error = %q, want it to mention %q", msg, tc.want)
			}
		})
	}
	t.Run("asking after playing", func(t *testing.T) {
		model := am.Script(
			am.Call("search_library", `{"artist":"Daft"}`),
			am.Step{Calls: []assistant.ToolCall{am.TC("play", `{"track_ids":[1]}`), am.TC("offer_choices", `{"choices":[`+trackChoice(1, "a")+`,`+trackChoice(2, "b")+`]}`)}},
			am.Say("Playing."),
		)
		h := newHarness(t, withModel(model))
		ev := h.mustChat(h.user("ann"), say("play that"))
		if ev.count("action") != 1 || ev.count("choices") != 0 {
			t.Errorf("events = %v, want the play and no cards", ev.names())
		}
	})
}

// A model that asks and then says nothing would end the turn with an empty
// reply, which is an error. The server writes the question itself.
func TestOfferChoicesWithNoQuestionGetsAPlainOne(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`),
		offerCall(trackChoice(1, "a"), trackChoice(2, "b")),
		am.Say(""),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play that"))
	if got := ev.text(); got != "Which one do you mean?" {
		t.Errorf("reply = %q, want the fallback question", got)
	}
	if ev.count("choices") != 1 {
		t.Errorf("events = %v", ev.names())
	}
}

// The reason is the model's words and is shown as given, so it is made safe and
// short like every other text that reaches the app.
func TestOfferChoicesCleansTheReason(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`),
		offerCall(trackChoice(1, "You played it\nlast <b>today</b>\x1b[2J"), trackChoice(2, strings.Repeat("long ", 40))),
		am.Say("Which?"),
	)
	h := newHarness(t, withModel(model))
	c := choicesOf(t, h.mustChat(h.user("ann"), say("play that")))
	for _, it := range c.Items {
		if strings.ContainsAny(it.Reason, "\n<>\x1b") || len([]rune(it.Reason)) > 60 {
			t.Errorf("reason %q is not clean and short", it.Reason)
		}
	}
	if !strings.HasPrefix(c.Items[0].Reason, "You played it last") {
		t.Errorf("reason = %q, want the words kept", c.Items[0].Reason)
	}
}

// The log of earlier tool calls, which the model reads in the next turn, names
// what was offered by id and kind but not the reasons.
func TestOfferChoicesIsLoggedByIdAndKindOnly(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`),
		offerCall(trackChoice(1, "You played it last"), albumChoice(3, "Next in your queue")),
		am.Say("Which one?"),
		am.Say("Sure."),
	)
	h := newHarness(t, withModel(model))
	ann := h.user("ann")
	first := h.mustChat(ann, say("play that"))
	h.mustChat(ann, assistant.ChatRequest{Message: "the first", ConversationID: first.done().ConversationID})

	prompt := systemPrompt(model.Requests()[3])
	_, log, found := strings.Cut(prompt, "Earlier tool calls in this conversation")
	if !found || !strings.Contains(log, "offer_choices") || !strings.Contains(log, `"kind":"album"`) {
		t.Errorf("the log does not say what was offered:\n%s", prompt)
	}
	// The rules quote example reasons, so only the log is checked.
	if strings.Contains(log, "You played it last") || strings.Contains(log, "Next in your queue") {
		t.Errorf("the log keeps the reasons:\n%s", log)
	}
}

func TestOfferChoicesIsDeclaredWithAValidSchema(t *testing.T) {
	for _, caps := range []assistant.Capabilities{{}, {Genre: true, History: true}} {
		var def *assistant.ToolDef
		for _, d := range assistant.ToolDefs(caps) {
			if d.Name == "offer_choices" {
				def = &d
			}
		}
		if def == nil {
			t.Fatal("offer_choices is not offered")
		}
		props := def.Parameters["properties"].(map[string]any)
		choices := props["choices"].(map[string]any)
		if choices["type"] != "array" || choices["minItems"] != 2 || choices["maxItems"] != 4 {
			t.Errorf("choices = %v, want an array of 2 to 4", choices)
		}
		item := choices["items"].(map[string]any)
		if item["type"] != "object" {
			t.Errorf("items = %v, want objects", item)
		}
		itemProps := item["properties"].(map[string]any)
		for _, name := range []string{"kind", "id", "reason"} {
			if _, ok := itemProps[name]; !ok {
				t.Errorf("an item has no %q property: %v", name, itemProps)
			}
		}
		if kind := itemProps["kind"].(map[string]any); !slices.Equal(kind["enum"].([]string), []string{"track", "album"}) {
			t.Errorf("kind = %v", kind)
		}
		if got := fmt.Sprint(item["required"]); got != "[kind id reason]" {
			t.Errorf("item required = %s, want [kind id reason]", got)
		}
		if got := fmt.Sprint(def.Parameters["required"]); got != "[choices]" {
			t.Errorf("required = %s, want [choices]", got)
		}
		if _, nested := item["additionalProperties"]; nested {
			t.Error("a nested object declares additionalProperties, which Gemini's function schema does not accept")
		}
	}
}

func TestOfferChoicesShowsItsOwnStatusLine(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"artist":"Daft"}`),
		offerCall(trackChoice(1, "a"), trackChoice(2, "b")),
		am.Say("Which?"),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play that"))
	var line string
	for _, e := range ev {
		if s, ok := e.(assistant.StatusEvent); ok && s.Tool == "offer_choices" {
			line = s.Text
		}
	}
	if line == "" || line == "Working" {
		t.Errorf("status line for offer_choices = %q, want its own words", line)
	}
}
