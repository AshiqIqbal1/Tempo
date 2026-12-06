package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

const chatsPath = "/api/v1/assistant/chats"

type chatSummary struct {
	ID        int64  `json:"id"`
	Title     string `json:"title"`
	UpdatedAt string `json:"updated_at"`
	Turns     int    `json:"turns"`
}

// sayAs sends one message as the user with these headers and returns the id of
// the chat it landed in.
func sayAs(t *testing.T, e *testEnv, auth []string, conversation int64, message string) int64 {
	t.Helper()
	body := fmt.Sprintf(`{"message":%q,"conversation_id":%d}`, message, conversation)
	rec := e.chat(body, auth...)
	if rec.Code != http.StatusOK {
		t.Fatalf("chat %q: %d %s", message, rec.Code, rec.Body.String())
	}
	evs := parseSSE(t, rec.Body.String())
	done := evs[len(evs)-1]
	if done.Name != "done" {
		t.Fatalf("chat %q did not finish: %v", message, eventNames(evs))
	}
	return int64(done.Data["conversation_id"].(float64))
}

func listChats(t *testing.T, e *testEnv, auth []string) []chatSummary {
	t.Helper()
	rec := e.get(chatsPath, auth...)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s: %d %s", chatsPath, rec.Code, rec.Body.String())
	}
	var out struct {
		Items []chatSummary `json:"items"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode %q: %v", rec.Body.String(), err)
	}
	return out.Items
}

// History: the list is the signed-in user's own chats, newest first.
func TestChatListIsTheUsersOwnChatsNewestFirst(t *testing.T) {
	e, _, _, aliceAuth, bobAuth := twoUsers(t)
	e.useAssistant(am.Func(func(int, assistant.Request) am.Step { return am.Say("Sure.") }))

	first := sayAs(t, e, aliceAuth, 0, "play some radiohead")
	e.clock.Advance(time.Hour)
	second := sayAs(t, e, aliceAuth, 0, "what is playing")
	e.clock.Advance(time.Hour)
	sayAs(t, e, bobAuth, 0, "bob's private question")
	e.clock.Advance(time.Hour)
	sayAs(t, e, aliceAuth, first, "next one")

	got := listChats(t, e, aliceAuth)
	if len(got) != 2 {
		t.Fatalf("alice sees %d chats, want her 2: %+v", len(got), got)
	}
	if got[0].ID != first || got[0].Title != "play some radiohead" || got[0].Turns != 2 {
		t.Errorf("newest = %+v, want chat %d used last with 2 turns", got[0], first)
	}
	if got[1].ID != second || got[1].Turns != 1 {
		t.Errorf("second = %+v, want chat %d with 1 turn", got[1], second)
	}
	if want := e.clock.Now().UTC().Format(time.RFC3339); got[0].UpdatedAt != want {
		t.Errorf("updated_at = %q, want %q (RFC 3339, UTC)", got[0].UpdatedAt, want)
	}
	if !regexp.MustCompile(`^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$`).MatchString(got[1].UpdatedAt) {
		t.Errorf("updated_at = %q, want RFC 3339 in UTC", got[1].UpdatedAt)
	}
	for _, c := range listChats(t, e, bobAuth) {
		if strings.Contains(c.Title, "radiohead") || c.ID == first || c.ID == second {
			t.Errorf("bob sees alice's chat: %+v", c)
		}
	}
}

func TestChatListIsAnEmptyListNotNullWhenThereIsNoHistory(t *testing.T) {
	e := newEnv(t)
	e.useAssistant(am.Script())
	rec := e.get(chatsPath)
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
	}
	if got := strings.TrimSpace(rec.Body.String()); got != `{"items":[]}` {
		t.Errorf("body = %s, want {\"items\":[]}", got)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store: a chat list changes with every message", cc)
	}
}

func TestChatListIsCappedAtFifty(t *testing.T) {
	e := newEnv(t)
	e.useAssistant(am.Script())
	store := e.store
	for i := 0; i < 60; i++ {
		q := fmt.Sprintf("q%d", i)
		_, err := store.AppendAssistantTurn(context.Background(), models.AssistantTurn{
			UserID: e.admin.ID, Title: q, UserText: q, AssistantText: "a", At: e.clock.Now().Add(time.Duration(i) * time.Minute),
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	if got := listChats(t, e, nil); len(got) != 50 || got[0].Title != "q59" {
		t.Errorf("%d chats, newest %q; want 50 starting at q59", len(got), got[0].Title)
	}
}

func TestOneChatReturnsItsWordsInOrder(t *testing.T) {
	e := newEnv(t)
	n := 0
	e.useAssistant(am.Func(func(int, assistant.Request) am.Step {
		n++
		return am.Say(fmt.Sprintf("answer %d", n))
	}))
	id := sayAs(t, e, nil, 0, "first question")
	sayAs(t, e, nil, id, "second question")

	rec := e.get(fmt.Sprintf("%s/%d", chatsPath, id))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
	}
	var chat struct {
		ID       int64  `json:"id"`
		Title    string `json:"title"`
		Turns    int    `json:"turns"`
		Messages []struct {
			Role string `json:"role"`
			Text string `json:"text"`
		} `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &chat); err != nil {
		t.Fatal(err)
	}
	if chat.ID != id || chat.Title != "first question" || chat.Turns != 2 || len(chat.Messages) != 4 {
		t.Fatalf("chat = %+v", chat)
	}
	want := []string{"user:first question", "assistant:answer 1", "user:second question", "assistant:answer 2"}
	for i, m := range chat.Messages {
		if got := m.Role + ":" + m.Text; got != want[i] {
			t.Errorf("message %d = %q, want %q", i, got, want[i])
		}
	}
	var raw map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &raw)
	if len(raw) != 4 {
		t.Errorf("the chat has fields %v, want only id, title, turns and messages: words only, no cards or actions", raw)
	}
}

// Another user's chat and a chat that does not exist are the same answer.
func TestAnotherUsersChatIsTheSame404AsAMissingOne(t *testing.T) {
	e, _, _, aliceAuth, bobAuth := twoUsers(t)
	e.useAssistant(am.Func(func(int, assistant.Request) am.Step { return am.Say("Sure.") }))
	id := sayAs(t, e, aliceAuth, 0, "alice's private question")

	if rec := e.get(fmt.Sprintf("%s/%d", chatsPath, id), aliceAuth...); rec.Code != http.StatusOK {
		t.Fatalf("alice cannot read her own chat: %d %s", rec.Code, rec.Body.String())
	}
	theirs := e.get(fmt.Sprintf("%s/%d", chatsPath, id), bobAuth...)
	missing := e.get(fmt.Sprintf("%s/%d", chatsPath, id+1000), bobAuth...)
	a := assertError(t, theirs, http.StatusNotFound, "not_found")
	b := assertError(t, missing, http.StatusNotFound, "not_found")
	if a.Error.Message != b.Error.Message {
		t.Errorf("another user's chat says %q and a missing one says %q: they must be the same", a.Error.Message, b.Error.Message)
	}
	if strings.Contains(theirs.Body.String(), "private") {
		t.Errorf("the 404 leaks the chat: %s", theirs.Body.String())
	}
}

func TestChatIdMustBeAPositiveWholeNumber(t *testing.T) {
	e := newEnv(t)
	e.useAssistant(am.Script())
	for _, id := range []string{"abc", "0", "-1", "1.5"} {
		assertError(t, e.get(chatsPath+"/"+id), http.StatusBadRequest, "bad_request")
	}
}

// The history routes answer 503 while the assistant is off, as the consent
// route does, and never reach a model.
func TestChatHistoryAnswers503WhileTheAssistantIsOff(t *testing.T) {
	model := am.Script(am.Say("must not run"))
	for name, setup := range map[string]func(e *testEnv){
		"not configured": func(e *testEnv) {},
		"no key": func(e *testEnv) {
			e.useAssistant(model, func(o *assistant.Options) { o.Config.APIKey = "" })
		},
	} {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			setup(e)
			assertError(t, e.get(chatsPath), http.StatusServiceUnavailable, "assistant_unavailable")
			assertError(t, e.get(chatsPath+"/1"), http.StatusServiceUnavailable, "assistant_unavailable")
			if model.CallCount() != 0 {
				t.Error("the model was called")
			}
		})
	}
}

// Reading history is free: it calls no model and takes nothing from the day's
// quota or from the user's message limits.
func TestReadingHistoryNeverCallsAModelOrUsesTheQuota(t *testing.T) {
	e := newEnv(t)
	model := am.Func(func(int, assistant.Request) am.Step { return am.Say("Sure.") })
	svc := e.useAssistant(model)
	id := sayAs(t, e, nil, 0, "hello")
	calls := model.CallCount()
	left := svc.Status(e.admin.ID).MessagesLeftToday
	// The quota counts days in Pacific time.
	pacific, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		t.Fatal(err)
	}
	day := e.clock.Now().In(pacific).Format("2006-01-02")
	attempts, err := e.store.AssistantAttempts(context.Background(), day, "gemini-3.5-flash-lite")
	if err != nil || attempts != 1 {
		t.Fatalf("attempts after one chat = %d, %v", attempts, err)
	}

	for i := 0; i < 30; i++ {
		listChats(t, e, nil)
		if rec := e.get(fmt.Sprintf("%s/%d", chatsPath, id)); rec.Code != http.StatusOK {
			t.Fatalf("read %d: %d", i, rec.Code)
		}
	}
	if model.CallCount() != calls {
		t.Errorf("history made %d model calls", model.CallCount()-calls)
	}
	if got := svc.Status(e.admin.ID).MessagesLeftToday; got != left {
		t.Errorf("messages left changed from %d to %d: reading history must not use the limits", left, got)
	}
	if now, _ := e.store.AssistantAttempts(context.Background(), day, "gemini-3.5-flash-lite"); now != attempts {
		t.Errorf("the day's calls went from %d to %d", attempts, now)
	}
}
