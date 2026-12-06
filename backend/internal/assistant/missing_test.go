package assistant_test

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
)

// Asking back, "not in your library". When a search by words, artist or album
// finds nothing, the server looks for the closest tracks itself, tells the model
// about them, and sends the app a missing event once at the end of the turn.

func missingOf(t *testing.T, ev events) assistant.MissingEvent {
	t.Helper()
	m, ok := ev.first("missing").(assistant.MissingEvent)
	if !ok {
		t.Fatalf("no missing event in %v", ev.names())
	}
	return m
}

func TestAnEmptySearchSendsTheClosestTracksToTheAppAndTheModel(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"query":"Get Unlucky"}`),
		am.Say("Get Unlucky is not in your library. Get Lucky is the closest."),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play get unlucky"))

	want := `{"query":"Get Unlucky","closest":[{"id":1,"title":"Get Lucky","artist":"Daft Punk","album":"Random Access Memories","year":2013,"seconds":201}]}`
	if ev.count("missing") != 1 {
		t.Fatalf("%d missing events in %v, want 1", ev.count("missing"), ev.names())
	}
	if got := marshal(t, missingOf(t, ev)); got != want {
		t.Errorf("missing event\n got %s\nwant %s", got, want)
	}
	names := ev.names()
	if i := slices.Index(names, "missing"); i < slices.Index(names, "delta") || i > slices.Index(names, "done") {
		t.Errorf("events = %v, want the missing event after the reply and before done", names)
	}
	if ev.count("cards") != 0 || ev.count("action") != 0 {
		t.Errorf("events = %v: nothing was found and nothing was played", names)
	}

	// The model reads the same tracks, and is told what they are.
	res := lastToolResult(t, model.Requests()[1])
	closest, _ := res["closest"].([]any)
	if len(closest) != 1 || closest[0].(map[string]any)["title"] != "Get Lucky" || closest[0].(map[string]any)["id"] != float64(1) {
		t.Errorf("tool result closest = %v", res["closest"])
	}
	note, _ := res["note"].(string)
	for _, want := range []string{"not in the library", "closest", "never"} {
		if !strings.Contains(strings.ToLower(note), want) {
			t.Errorf("note %q does not say %q", note, want)
		}
	}
	if res["total_matches"] != float64(0) {
		t.Errorf("total_matches = %v, want 0", res["total_matches"])
	}
	if texts := h.lib.ClosestTexts(); len(texts) != 1 || texts[0] != "Get Unlucky" {
		t.Errorf("the closest search was run for %q, want the words that were searched for", texts)
	}
}

// No close track is not a reason to stay quiet: the app still shows that the
// song is not there.
func TestAnEmptyClosestListIsStillSentAsAnEmptyList(t *testing.T) {
	model := am.Script(am.Call("search_library", `{"artist":"Taylor Swift"}`), am.Say("There is no Taylor Swift in your library."))
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play taylor swift"))
	if got := marshal(t, missingOf(t, ev)); got != `{"query":"Taylor Swift","closest":[]}` {
		t.Errorf("missing event = %s, want an empty list, not null", got)
	}
	res := lastToolResult(t, model.Requests()[1])
	if _, has := res["closest"]; has {
		t.Errorf("the tool result lists closest tracks when there are none: %v", res)
	}
	if note, _ := res["note"].(string); !strings.Contains(note, "not in the library") || !strings.Contains(note, "nothing close") {
		t.Errorf("note = %q, want it to say it is not there and nothing is close", note)
	}
}

func TestMissingNamesWhatWasSearchedForInTheUsersWords(t *testing.T) {
	tests := []struct {
		name, args, query string
	}{
		{"words", `{"query":"Kun Faya Kun"}`, "Kun Faya Kun"},
		{"an artist", `{"artist":"Nusrat Fateh"}`, "Nusrat Fateh"},
		{"an album", `{"album":"Dark Side"}`, "Dark Side"},
		{"a song by an artist", `{"query":"Kun Faya Kun","artist":"Nusrat"}`, "Kun Faya Kun by Nusrat"},
		{"an album by an artist", `{"album":"Dark Side","artist":"Pink Floyd"}`, "Dark Side by Pink Floyd"},
		{"markup and line breaks are made safe", `{"query":"Kun <b>Faya</b>\nKun"}`, "Kun ‹b›Faya‹/b› Kun"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			model := am.Script(am.Call("search_library", tc.args), am.Say("It is not in your library."))
			h := newHarness(t, withModel(model))
			ev := h.mustChat(h.user("ann"), say("play it"))
			if got := missingOf(t, ev).Query; got != tc.query {
				t.Errorf("query = %q, want %q", got, tc.query)
			}
		})
	}
}

// The closest tracks are tracks the model has now been given, so it can offer
// them, and play accepts them in this turn and the next. Nothing else opens up.
func TestTheClosestTracksCanBePlayedButNothingElseCan(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"query":"Get Unlucky"}`),
		am.Step{Calls: []assistant.ToolCall{am.TC("play", `{"track_ids":[2]}`)}},
		am.Say("Sorry, that one was not offered."),
		am.Call("play", `{"track_ids":[1]}`),
	)
	h := newHarness(t, withModel(model))
	ann := h.user("ann")
	first := h.mustChat(ann, say("play get unlucky"))
	if first.count("action") != 0 {
		t.Fatal("an id that no tool returned was played")
	}
	if msg, _ := lastToolResult(t, model.Requests()[2])["error"].(string); !strings.Contains(msg, "was not returned") {
		t.Errorf("playing track 2 gave %q, want it refused", msg)
	}

	// The next turn of the conversation: "yes, play that".
	second := h.mustChat(ann, assistant.ChatRequest{Message: "yes that one", ConversationID: first.done().ConversationID})
	if second.count("action") != 1 {
		t.Fatalf("events = %v, want the closest track played on the user's yes", second.names())
	}
	if play := second.first("action").(assistant.ActionEvent); !slices.Equal(play.TrackIDs, []int64{1}) {
		t.Errorf("played %v, want [1]", play.TrackIDs)
	}
	// The model had the track in the same turn too.
	same := am.Script(
		am.Call("search_library", `{"query":"Get Unlucky"}`),
		am.Call("play", `{"track_ids":[1]}`),
	)
	h2 := newHarness(t, withModel(same))
	ev := h2.mustChat(h2.user("ann"), say("play get unlucky"))
	if ev.count("action") != 1 {
		t.Errorf("events = %v, want the closest track played in the same turn", ev.names())
	}
}

func TestMissingIsSentOncePerTurnWithTheFirstThingSearched(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"query":"Get Unlucky"}`),
		am.Call("search_library", `{"query":"Come Untogether"}`),
		am.Call("get_album", `{"title":"No Such Album"}`),
		am.Say("None of those are in your library."),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play something that is not here"))
	if ev.count("missing") != 1 {
		t.Fatalf("%d missing events in %v, want exactly 1", ev.count("missing"), ev.names())
	}
	if q := missingOf(t, ev).Query; q != "Get Unlucky" {
		t.Errorf("query = %q, want what the user asked for first", q)
	}
}

// A turn that went on to find what was asked for does not claim it is missing.
func TestMissingIsDroppedWhenALaterSearchFindsIt(t *testing.T) {
	model := am.Script(
		am.Call("search_library", `{"query":"Get Unlucky","artist":"Daft Punk"}`),
		am.Call("search_library", `{"query":"Get Lucky"}`),
		am.Say("Here it is."),
	)
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play get lucky"))
	if ev.count("missing") != 0 {
		t.Errorf("events = %v: the retry found it, so it is not missing", ev.names())
	}
	if c, ok := ev.first("cards").(assistant.CardsEvent); !ok || c.Kind != "results" || len(c.Items) != 1 {
		t.Errorf("cards = %+v, want the one result of the retry", ev.first("cards"))
	}
}

func TestMissingIsNotSentWhenTheSearchFoundSomething(t *testing.T) {
	model := am.Script(am.Call("search_library", `{"artist":"Daft"}`), am.Say("Here are three."))
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play daft punk"))
	if ev.count("missing") != 0 {
		t.Errorf("events = %v: a search with results is not a miss", ev.names())
	}
	if h.lib.ClosestTexts() != nil {
		t.Errorf("a closest search was run for a search that had results: %v", h.lib.ClosestTexts())
	}
}

// Nothing in the library for a year or a genre is a thing to relax, not a song
// that is missing.
func TestMissingIsNotSentForFilterOnlySearches(t *testing.T) {
	for name, args := range map[string]string{
		"a year":       `{"year_min":2030}`,
		"a year range": `{"year_min":1500,"year_max":1600}`,
		"a genre":      `{"genre":"reggae"}`,
		"both":         `{"genre":"reggae","year_min":2030}`,
	} {
		t.Run(name, func(t *testing.T) {
			model := am.Script(am.Call("search_library", args), am.Say("There is nothing like that in your library."))
			h := newHarness(t, withModel(model), withLibrary(am.Golden()))
			ev := h.mustChat(h.user("ann"), say("play something"))
			if ev.count("missing") != 0 {
				t.Errorf("events = %v, want no missing event", ev.names())
			}
			res := lastToolResult(t, model.Requests()[1])
			if _, has := res["closest"]; has {
				t.Errorf("the tool result lists closest tracks for a filter-only search: %v", res)
			}
			if note, _ := res["note"].(string); note == "" {
				t.Error("the empty result has lost its note")
			}
			if h.lib.ClosestTexts() != nil {
				t.Errorf("a closest search was run for a filter-only search: %v", h.lib.ClosestTexts())
			}
		})
	}
}

// A name that exists but has nothing in the years asked for is not missing: the
// artist is there, only the filter is too narrow.
func TestMissingIsNotSentWhenOnlyTheYearOrGenreFilterIsTooNarrow(t *testing.T) {
	for name, args := range map[string]string{
		"artist and year": `{"artist":"Radiohead","year_min":2030}`,
		"words and genre": `{"query":"airbag","genre":"reggae"}`,
	} {
		t.Run(name, func(t *testing.T) {
			model := am.Script(am.Call("search_library", args), am.Say("Not for those years."))
			h := newHarness(t, withModel(model), withLibrary(am.Golden()))
			ev := h.mustChat(h.user("ann"), say("play something"))
			if ev.count("missing") != 0 {
				t.Errorf("events = %v: the name is in the library", ev.names())
			}
			if _, has := lastToolResult(t, model.Requests()[1])["closest"]; has {
				t.Error("the tool result offers closest tracks for a name that exists")
			}
		})
	}
	t.Run("a name that is not there, with a year", func(t *testing.T) {
		model := am.Script(am.Call("search_library", `{"artist":"Taylor Swift","year_min":2020}`), am.Say("No Taylor Swift."))
		h := newHarness(t, withModel(model), withLibrary(am.Golden()))
		ev := h.mustChat(h.user("ann"), say("play taylor swift from 2020"))
		if got := missingOf(t, ev).Query; got != "Taylor Swift" {
			t.Errorf("query = %q", got)
		}
	})
}

func TestAnUnknownAlbumTitleIsMissingToo(t *testing.T) {
	tests := []struct {
		name, args, query string
		wantEvent         bool
	}{
		{"by title", `{"title":"Get Unlucky"}`, "Get Unlucky", true},
		{"by title and artist", `{"title":"Get Unlucky","artist":"Daft Punk"}`, "Get Unlucky by Daft Punk", true},
		{"by an id that is gone", `{"album_id":999}`, "", false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			model := am.Script(am.Call("get_album", tc.args), am.Say("That album is not in your library."))
			h := newHarness(t, withModel(model))
			ev := h.mustChat(h.user("ann"), say("play that album"))
			if (ev.count("missing") == 1) != tc.wantEvent {
				t.Fatalf("events = %v, want a missing event: %v", ev.names(), tc.wantEvent)
			}
			res := lastToolResult(t, model.Requests()[1])
			if !tc.wantEvent {
				if _, has := res["closest"]; has {
					t.Errorf("an id lookup offers closest tracks: %v", res)
				}
				return
			}
			m := missingOf(t, ev)
			// With the artist in the words, the artist's other tracks are close too, but
			// the track that shares most words comes first.
			if m.Query != tc.query || len(m.Closest) == 0 || m.Closest[0].Title != "Get Lucky" {
				t.Errorf("missing = %+v, want %q with Get Lucky first", m, tc.query)
			}
			if _, has := res["closest"]; !has || res["note"] == nil {
				t.Errorf("the model was not given the closest tracks: %v", res)
			}
		})
	}
}

func TestAtMostFiveClosestTracksAreOffered(t *testing.T) {
	lib := am.NewLibrary()
	for i := int64(1); i <= 9; i++ {
		lib.Add(assistant.Track{ID: i, AlbumID: 1, Title: fmt.Sprintf("Midnight %d", i), Artist: "Band", Album: "Night", Seconds: 100})
	}
	model := am.Script(am.Call("search_library", `{"query":"Midnight Kun"}`), am.Say("Not exactly."))
	h := newHarness(t, withModel(model), withLibrary(lib))
	ev := h.mustChat(h.user("ann"), say("play midnight kun"))
	if got := len(missingOf(t, ev).Closest); got != 5 {
		t.Errorf("%d closest tracks in the event, want 5", got)
	}
	if rows, _ := lastToolResult(t, model.Requests()[1])["closest"].([]any); len(rows) != 5 {
		t.Errorf("%d closest tracks for the model, want 5", len(rows))
	}
}

// A model that finds nothing and then writes nothing would end the turn with an
// empty reply, which is an error. The server says it plainly.
func TestMissingWithNoReplyGetsAPlainOne(t *testing.T) {
	model := am.Script(am.Call("search_library", `{"query":"Kun Faya Kun"}`), am.Say(""))
	h := newHarness(t, withModel(model))
	ev := h.mustChat(h.user("ann"), say("play kun faya kun"))
	if got := ev.text(); got != "I could not find Kun Faya Kun in your library." {
		t.Errorf("reply = %q", got)
	}
}

// The closest search is a help, not a requirement. When it fails the model still
// gets its answer, and the app still hears that the song is not there.
type brokenClosest struct{ *am.Library }

func (brokenClosest) Closest(context.Context, string, int) ([]assistant.Track, error) {
	return nil, errors.New("disk is on fire: secret title")
}

func TestAFailingClosestSearchStillReportsTheMiss(t *testing.T) {
	model := am.Script(am.Call("search_library", `{"query":"Kun Faya Kun"}`), am.Say("It is not in your library."))
	h := newHarness(t, withModel(model), withLibraryQuery(brokenClosest{am.Standard()}))
	ev := h.mustChat(h.user("ann"), say("play kun faya kun"))
	if got := marshal(t, missingOf(t, ev)); got != `{"query":"Kun Faya Kun","closest":[]}` {
		t.Errorf("missing event = %s", got)
	}
	res := lastToolResult(t, model.Requests()[1])
	if _, has := res["error"]; has || res["note"] == nil {
		t.Errorf("tool result = %v, want the empty search with its note", res)
	}
	if strings.Contains(h.logs.String(), "secret title") {
		t.Error("the log holds what the library said")
	}
}

// The rule the model follows is in the prompt: say it plainly, offer only what
// the tool returned, and never swap one thing for another quietly.
func TestThePromptSaysToAdmitAMissingTrackAndOfferOnlyTheClosest(t *testing.T) {
	model := am.Script(am.Say("hi"))
	h := newHarness(t, withModel(model))
	h.mustChat(h.user("ann"), say("hello"))
	prompt := strings.ToLower(systemPrompt(model.Requests()[0]))
	for _, want := range []string{"not in the library", "closest", "never substitute", "offer_choices", "one short question"} {
		if !strings.Contains(prompt, want) {
			t.Errorf("the system prompt never says %q:\n%s", want, prompt)
		}
	}
}

// A spoken reply is one sentence, and when it asks which one it names the
// options in that sentence, because nobody can see the cards.
func TestTheVoiceRuleAsksInOneSentenceAndNamesTheOptions(t *testing.T) {
	model := am.Script(am.Say("hi"))
	h := newHarness(t, withModel(model))
	h.mustChat(h.user("ann"), assistant.ChatRequest{Message: "hello", Voice: true})
	prompt := strings.ToLower(systemPrompt(model.Requests()[0]))
	i := strings.Index(prompt, "spoken aloud")
	if i < 0 {
		t.Fatalf("no voice rule in the prompt:\n%s", prompt)
	}
	voice := prompt[i:]
	for _, want := range []string{"one short sentence", "which one", "name"} {
		if !strings.Contains(voice, want) {
			t.Errorf("the voice rule never says %q: %s", want, voice)
		}
	}
}
