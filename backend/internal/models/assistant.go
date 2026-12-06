package models

import "time"

// LibraryTrack is a track as the assistant sees it. AlbumID is the id of the
// first track of the track's album, which names the album until albums have ids
// of their own.
type LibraryTrack struct {
	Track
	AlbumID int64 `json:"album_id"`
}

// FacetCount is a value that occurs in the library, with how often.
type FacetCount struct {
	Name  string `json:"name"`
	Count int    `json:"count"`
}

// AssistantTurn is one finished exchange with the assistant: what the user
// asked and what the assistant answered. ToolSummary describes the tools the
// turn called (names, arguments and track ids, never the raw results).
type AssistantTurn struct {
	UserID int64
	// ConversationID is the conversation to add to, or 0 to start a new one.
	ConversationID int64
	// Title names a new conversation. It is ignored when adding to one.
	Title         string
	UserText      string
	AssistantText string
	ToolSummary   string
	TokensIn      int
	TokensOut     int
	At            time.Time
	// MaxConversations and Retention apply to the user's other conversations
	// when this turn starts a new one: the oldest beyond MaxConversations (counting
	// the new one) and those not updated within Retention are removed. Zero keeps
	// everything.
	MaxConversations int
	Retention        time.Duration
}

// AssistantStoredTurn is a finished exchange read back from storage.
type AssistantStoredTurn struct {
	UserText      string
	AssistantText string
	ToolSummary   string
	At            time.Time
}

// AssistantContext is what a conversation holds that the next turn needs.
type AssistantContext struct {
	ConversationID int64
	// TurnCount is every turn in the conversation.
	TurnCount int
	// Turns are the last turns, oldest first, up to the window asked for.
	Turns []AssistantStoredTurn
	// ToolSummaries are the summaries of every turn, oldest first, so ids the
	// model has seen stay valid after the window has moved on.
	ToolSummaries []string
}

// AssistantChatSummary is one chat in a user's history: enough to list it and
// to tell it from the others.
type AssistantChatSummary struct {
	ID    int64  `json:"id"`
	Title string `json:"title"`
	// UpdatedAt is when the chat last got a turn, in UTC.
	UpdatedAt time.Time `json:"updated_at"`
	// Turns is how many things the user asked in it.
	Turns int `json:"turns"`
}

// AssistantChatMessage is one side of a turn. Only the words are kept: the cards
// and actions of a turn are not stored and so do not come back.
type AssistantChatMessage struct {
	Role string `json:"role"`
	Text string `json:"text"`
}

// AssistantChat is a whole chat read back from storage, its words in order.
type AssistantChat struct {
	ID       int64                  `json:"id"`
	Title    string                 `json:"title"`
	Turns    int                    `json:"turns"`
	Messages []AssistantChatMessage `json:"messages"`
}
