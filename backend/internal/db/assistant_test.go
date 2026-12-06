package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

var bg = context.Background()

func rowCount(t *testing.T, database *DB, table string) int {
	t.Helper()
	var n int
	if err := database.read.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&n); err != nil {
		t.Fatalf("count %s: %v", table, err)
	}
	return n
}

func turn(userID, convID int64, user, assistant string, at time.Time) models.AssistantTurn {
	return models.AssistantTurn{
		UserID: userID, ConversationID: convID, Title: user,
		UserText: user, AssistantText: assistant, ToolSummary: `{"calls":[]}`,
		TokensIn: 100, TokensOut: 10, At: at,
		MaxConversations: 20, Retention: 30 * 24 * time.Hour,
	}
}

// Criterion: storage. The migration adds assistant_conversations,
// assistant_messages and the per-model usage counter.
func TestMigrationCreatesTheAssistantTables(t *testing.T) {
	database, _ := openTestDB(t)
	for _, table := range []string{"assistant_conversations", "assistant_messages", "assistant_usage"} {
		if rowCount(t, database, table) != 0 {
			t.Errorf("%s is not empty on a new database", table)
		}
	}
}

// Criterion: storage keeps what the design says and nothing more. A message
// has role, text, a tool summary and token counts; there is no column for a raw
// tool result.
func TestAssistantMessagesHaveNoColumnForRawToolResults(t *testing.T) {
	database, _ := openTestDB(t)
	rows, err := database.read.Query("SELECT name FROM pragma_table_info('assistant_messages')")
	if err != nil {
		t.Fatal(err)
	}
	cols, err := collect(rows, func(r *sql.Rows) (string, error) {
		var n string
		return n, r.Scan(&n)
	})
	if err != nil {
		t.Fatal(err)
	}
	want := "conversation_id seq role text tool_summary tokens_in tokens_out created_at"
	if got := strings.Join(cols, " "); got != want {
		t.Errorf("assistant_messages columns = %q, want %q", got, want)
	}
}

func TestAppendTurnStartsAConversationAndLoadsItBack(t *testing.T) {
	database, _ := openTestDB(t)
	u := mustUser(t, database, "ann", models.RoleUser)

	id, err := database.AppendAssistantTurn(bg, turn(u.ID, 0, "play some radiohead", "Playing OK Computer.", t0))
	if err != nil || id == 0 {
		t.Fatalf("AppendAssistantTurn = %d, %v", id, err)
	}
	same, err := database.AppendAssistantTurn(bg, turn(u.ID, id, "next one", "Skipping.", t0.Add(time.Minute)))
	if err != nil || same != id {
		t.Fatalf("second turn: id %d, err %v, want %d", same, err, id)
	}

	got, err := database.LoadAssistantConversation(bg, u.ID, id, 10)
	if err != nil {
		t.Fatal(err)
	}
	if got.ConversationID != id || got.TurnCount != 2 || len(got.Turns) != 2 {
		t.Fatalf("context = %+v", got)
	}
	if got.Turns[0].UserText != "play some radiohead" || got.Turns[1].AssistantText != "Skipping." {
		t.Errorf("turns out of order: %+v", got.Turns)
	}
	if len(got.ToolSummaries) != 2 {
		t.Errorf("tool summaries = %d, want one per turn", len(got.ToolSummaries))
	}
	var tokensIn int
	if err := database.read.QueryRow("SELECT SUM(tokens_in) FROM assistant_messages").Scan(&tokensIn); err != nil || tokensIn != 200 {
		t.Errorf("tokens_in total = %d, %v; want 200", tokensIn, err)
	}
}

func TestLoadConversationReturnsOnlyTheLastTurnsInTheWindow(t *testing.T) {
	database, _ := openTestDB(t)
	u := mustUser(t, database, "ann", models.RoleUser)
	var id int64
	for i := 1; i <= 15; i++ {
		var err error
		id, err = database.AppendAssistantTurn(bg, turn(u.ID, id, fmt.Sprintf("q%d", i), fmt.Sprintf("a%d", i), t0.Add(time.Duration(i)*time.Minute)))
		if err != nil {
			t.Fatal(err)
		}
	}
	got, err := database.LoadAssistantConversation(bg, u.ID, id, 10)
	if err != nil {
		t.Fatal(err)
	}
	if got.TurnCount != 15 || len(got.Turns) != 10 {
		t.Fatalf("TurnCount %d, window %d turns; want 15 and 10", got.TurnCount, len(got.Turns))
	}
	if got.Turns[0].UserText != "q6" || got.Turns[9].UserText != "q15" {
		t.Errorf("window is %q to %q, want q6 to q15", got.Turns[0].UserText, got.Turns[9].UserText)
	}
	if len(got.ToolSummaries) != 15 {
		t.Errorf("tool summaries cover %d turns, want all 15 (ids seen stay valid after the window moves)", len(got.ToolSummaries))
	}
}

// Criterion: a second user cannot see the first user's conversations.
func TestAConversationBelongsToItsOwnerOnly(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	id, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "ann's private question", "ann's answer", t0))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.LoadAssistantConversation(bg, bob.ID, id, 10); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("bob loading ann's conversation: err = %v, want sql.ErrNoRows", err)
	}
	if _, err := database.AppendAssistantTurn(bg, turn(bob.ID, id, "bob writes into it", "x", t0)); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("bob appending to ann's conversation: err = %v, want sql.ErrNoRows", err)
	}
	got, err := database.LoadAssistantConversation(bg, ann.ID, id, 10)
	if err != nil || got.TurnCount != 1 {
		t.Errorf("ann's conversation changed: %+v, %v", got, err)
	}
}

// Criterion: retention is 20 conversations per user.
func TestAUserKeepsTheNewestTwentyConversations(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	bobConv, err := database.AppendAssistantTurn(bg, turn(bob.ID, 0, "bob", "b", t0))
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for i := 0; i < 22; i++ {
		id, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, fmt.Sprintf("q%d", i), "a", t0.Add(time.Duration(i)*time.Minute)))
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	var n int
	if err := database.read.QueryRow("SELECT COUNT(*) FROM assistant_conversations WHERE user_id = ?", ann.ID).Scan(&n); err != nil || n != 20 {
		t.Fatalf("ann has %d conversations, %v; want 20", n, err)
	}
	for _, gone := range ids[:2] {
		if _, err := database.LoadAssistantConversation(bg, ann.ID, gone, 10); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("conversation %d survived: err = %v", gone, err)
		}
	}
	if _, err := database.LoadAssistantConversation(bg, ann.ID, ids[21], 10); err != nil {
		t.Errorf("newest conversation lost: %v", err)
	}
	if _, err := database.LoadAssistantConversation(bg, bob.ID, bobConv, 10); err != nil {
		t.Errorf("bob's conversation was removed by ann's retention: %v", err)
	}
	if left := rowCount(t, database, "assistant_messages"); left != 21*2 {
		t.Errorf("%d messages left, want %d (messages go with their conversation)", left, 21*2)
	}
}

// Criterion: retention is 30 days.
func TestConversationsOlderThanThirtyDaysArePurged(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	old, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "old", "old", t0))
	if err != nil {
		t.Fatal(err)
	}
	fresh, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "fresh", "fresh", t0.Add(29*24*time.Hour)))
	if err != nil {
		t.Fatal(err)
	}

	// Starting a new conversation applies the user's retention.
	now := t0.Add(31 * 24 * time.Hour)
	if _, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "today", "today", now)); err != nil {
		t.Fatal(err)
	}
	if _, err := database.LoadAssistantConversation(bg, ann.ID, old, 10); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("a 31 day old conversation survived: %v", err)
	}
	if _, err := database.LoadAssistantConversation(bg, ann.ID, fresh, 10); err != nil {
		t.Errorf("a 2 day old conversation was removed: %v", err)
	}
}

// The sweep covers users who never chat again.
func TestPurgeRemovesStaleConversationsOfEveryUser(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	a, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "a", "a", t0))
	b, _ := database.AppendAssistantTurn(bg, turn(bob.ID, 0, "b", "b", t0.Add(20*24*time.Hour)))

	removed, err := database.PurgeAssistantConversations(bg, t0.Add(10*24*time.Hour))
	if err != nil || removed != 1 {
		t.Fatalf("PurgeAssistantConversations = %d, %v; want 1", removed, err)
	}
	if _, err := database.LoadAssistantConversation(bg, ann.ID, a, 10); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("ann's stale conversation survived: %v", err)
	}
	if _, err := database.LoadAssistantConversation(bg, bob.ID, b, 10); err != nil {
		t.Errorf("bob's recent conversation was purged: %v", err)
	}
}

// Criterion: conversations are deleted with the user.
func TestDeletingAUserDeletesTheirConversations(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	if _, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "a", "a", t0)); err != nil {
		t.Fatal(err)
	}
	kept, err := database.AppendAssistantTurn(bg, turn(bob.ID, 0, "b", "b", t0))
	if err != nil {
		t.Fatal(err)
	}
	if err := database.DeleteUser(ann.ID); err != nil {
		t.Fatal(err)
	}
	if got := rowCount(t, database, "assistant_conversations"); got != 1 {
		t.Errorf("%d conversations left after deleting ann, want 1", got)
	}
	if got := rowCount(t, database, "assistant_messages"); got != 2 {
		t.Errorf("%d messages left after deleting ann, want bob's 2", got)
	}
	if _, err := database.LoadAssistantConversation(bg, bob.ID, kept, 10); err != nil {
		t.Errorf("bob's conversation: %v", err)
	}
}

func TestAttemptsAreCountedPerDayAndModel(t *testing.T) {
	database, _ := openTestDB(t)
	if n, err := database.AssistantAttempts(bg, "2026-12-04", "m1"); err != nil || n != 0 {
		t.Fatalf("fresh counter = %d, %v", n, err)
	}
	for want := 1; want <= 3; want++ {
		if n, err := database.AddAssistantAttempt(bg, "2026-12-04", "m1"); err != nil || n != want {
			t.Fatalf("AddAssistantAttempt = %d, %v; want %d", n, err, want)
		}
	}
	if n, _ := database.AddAssistantAttempt(bg, "2026-12-04", "m2"); n != 1 {
		t.Errorf("another model starts at %d, want 1", n)
	}
	if n, _ := database.AddAssistantAttempt(bg, "2026-12-05", "m1"); n != 1 {
		t.Errorf("the next day starts at %d, want 1", n)
	}
	if n, _ := database.AssistantAttempts(bg, "2026-12-04", "m1"); n != 3 {
		t.Errorf("AssistantAttempts = %d, want 3", n)
	}
	if err := database.AddAssistantTokens(bg, "2026-12-04", "m1", 120, 30); err != nil {
		t.Fatal(err)
	}
	if err := database.AddAssistantTokens(bg, "2026-12-04", "m1", 80, 20); err != nil {
		t.Fatal(err)
	}
	var in, out int
	if err := database.read.QueryRow("SELECT tokens_in, tokens_out FROM assistant_usage WHERE day = '2026-12-04' AND model = 'm1'").Scan(&in, &out); err != nil || in != 200 || out != 50 {
		t.Errorf("token totals = %d in, %d out, %v; want 200 and 50", in, out, err)
	}
}

// History: the list holds the user's own chats, newest first, with the number
// of questions each one holds.
func TestListAssistantChatsIsNewestFirstAndOnlyTheUsersOwn(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)

	first, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "play radiohead", "Playing OK Computer.", t0))
	second, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "what is playing", "Airbag.", t0.Add(time.Hour)))
	// A later turn in the older chat moves it to the top.
	if _, err := database.AppendAssistantTurn(bg, turn(ann.ID, first, "next one", "Skipping.", t0.Add(2*time.Hour))); err != nil {
		t.Fatal(err)
	}
	if _, err := database.AppendAssistantTurn(bg, turn(bob.ID, 0, "bob's secret", "ok", t0.Add(3*time.Hour))); err != nil {
		t.Fatal(err)
	}

	got, err := database.ListAssistantChats(bg, ann.ID, 50)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 {
		t.Fatalf("ann sees %d chats, want her 2: %+v", len(got), got)
	}
	if got[0].ID != first || got[0].Title != "play radiohead" || got[0].Turns != 2 || !got[0].UpdatedAt.Equal(t0.Add(2*time.Hour)) {
		t.Errorf("newest chat = %+v, want the older chat that was used last, with 2 turns", got[0])
	}
	if got[1].ID != second || got[1].Turns != 1 {
		t.Errorf("second chat = %+v, want chat %d with 1 turn", got[1], second)
	}
	if got[0].UpdatedAt.Location() != time.UTC {
		t.Errorf("updated_at is in %v, want UTC", got[0].UpdatedAt.Location())
	}
}

func TestListAssistantChatsIsEmptyNotNilForANewUserAndHonoursTheLimit(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	got, err := database.ListAssistantChats(bg, ann.ID, 50)
	if err != nil || got == nil || len(got) != 0 {
		t.Fatalf("a user with no chats gets %#v, %v; want an empty, non-nil list", got, err)
	}
	for i := 0; i < 5; i++ {
		if _, err := database.AppendAssistantTurn(bg, turn(ann.ID, 0, fmt.Sprintf("q%d", i), "a", t0.Add(time.Duration(i)*time.Minute))); err != nil {
			t.Fatal(err)
		}
	}
	got, err = database.ListAssistantChats(bg, ann.ID, 3)
	if err != nil || len(got) != 3 || got[0].Title != "q4" || got[2].Title != "q2" {
		t.Errorf("limit 3 gives %+v, %v; want q4, q3, q2", got, err)
	}
}

// Two chats updated in the same second keep a stable order: the later id first.
func TestListAssistantChatsBreaksTiesByNewestId(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	a, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "a", "a", t0))
	b, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "b", "b", t0))
	got, err := database.ListAssistantChats(bg, ann.ID, 50)
	if err != nil || len(got) != 2 || got[0].ID != b || got[1].ID != a {
		t.Errorf("chats = %+v, %v; want %d then %d", got, err, b, a)
	}
}

func TestAssistantChatReturnsTheWordsInOrder(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	id, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "play radiohead", "Playing OK Computer.", t0))
	if _, err := database.AppendAssistantTurn(bg, turn(ann.ID, id, "next one", "Skipping.", t0.Add(time.Minute))); err != nil {
		t.Fatal(err)
	}

	chat, err := database.AssistantChat(bg, ann.ID, id)
	if err != nil {
		t.Fatal(err)
	}
	if chat.ID != id || chat.Title != "play radiohead" || chat.Turns != 2 {
		t.Errorf("chat = %+v", chat)
	}
	want := []models.AssistantChatMessage{
		{Role: "user", Text: "play radiohead"}, {Role: "assistant", Text: "Playing OK Computer."},
		{Role: "user", Text: "next one"}, {Role: "assistant", Text: "Skipping."},
	}
	if fmt.Sprint(chat.Messages) != fmt.Sprint(want) {
		t.Errorf("messages = %v, want %v", chat.Messages, want)
	}
}

// The same answer for a chat that does not exist and for another user's chat,
// so one user's ids tell another nothing.
func TestAssistantChatOfAnotherUserIsTheSameAsAMissingOne(t *testing.T) {
	database, _ := openTestDB(t)
	ann := mustUser(t, database, "ann", models.RoleUser)
	bob := mustUser(t, database, "bob", models.RoleUser)
	id, _ := database.AppendAssistantTurn(bg, turn(ann.ID, 0, "ann's private question", "ann's answer", t0))

	for name, c := range map[string]struct{ user, chat int64 }{
		"another user's chat": {bob.ID, id},
		"a chat that is gone": {ann.ID, id + 100},
	} {
		got, err := database.AssistantChat(bg, c.user, c.chat)
		if !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("%s: err = %v, want sql.ErrNoRows", name, err)
		}
		if len(got.Messages) != 0 || got.Title != "" {
			t.Errorf("%s: returned %+v, want nothing", name, got)
		}
	}
}
