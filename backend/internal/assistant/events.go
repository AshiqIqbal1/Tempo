package assistant

import "time"

// Event is one event of the chat stream. Its name is the SSE event name and
// the struct, as JSON, is the event's data.
type Event interface{ EventName() string }

// Sink receives the events of a turn. Send returns an error when the client has
// gone, which ends the turn.
type Sink interface{ Send(Event) error }

// StatusEvent says what the assistant is doing, for the step line in the app.
type StatusEvent struct {
	// Step is "thinking" or "tool".
	Step string `json:"step"`
	Tool string `json:"tool,omitempty"`
	Text string `json:"text"`
}

// DeltaEvent is a piece of the reply, as plain text.
type DeltaEvent struct {
	Text string `json:"text"`
}

// Card is a track as the app shows it.
type Card struct {
	ID      int64  `json:"id"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
	Album   string `json:"album"`
	Year    int    `json:"year,omitempty"`
	Seconds int    `json:"seconds,omitempty"`
	// Accent is the dominant colour of the track's cover as "#RRGGBB", the same
	// as the accent of the track in the library lists. It is left out for a
	// track whose cover has no colour or that has no cover.
	Accent string `json:"accent,omitempty"`
}

// CardsEvent carries tracks to show under the reply. Kind is "played" for the
// tracks the assistant started and "results" for what its last lookup found.
// The server builds it from tool results, so every id is one the library
// returned.
type CardsEvent struct {
	Kind  string `json:"kind"`
	Items []Card `json:"items"`
	Total int    `json:"total"`
}

// ChoiceItem is one candidate the assistant asks the user to pick between. Kind
// is "track" or "album". The card fields are the track's. For an album they
// describe the album instead: ID is its first track (covers load by track id),
// Title and Album are the album's title, Seconds is its whole length, and
// Tracks holds its tracks, which is what Play plays.
type ChoiceItem struct {
	Kind string `json:"kind"`
	Card
	// Reason says why this one may be what was meant, such as "You played it last".
	Reason string `json:"reason"`
	Tracks []Card `json:"tracks,omitempty"`
}

// ChoicesEvent is the assistant asking which of 2 to 4 candidates the user
// means. Nothing plays until the user taps one. Question is empty: the reply
// text, which the model writes right after, is the question.
type ChoicesEvent struct {
	Question string       `json:"question"`
	Items    []ChoiceItem `json:"items"`
}

// MissingEvent says that what was asked for is not in the library. Closest are
// the nearest tracks the library does have, at most five, and may be none.
type MissingEvent struct {
	Query   string `json:"query"`
	Closest []Card `json:"closest"`
}

// ActionEvent asks the app to act. Type is "play" or "control". The app owns
// the queue and deduplicates by ActionID.
type ActionEvent struct {
	ActionID string `json:"action_id"`
	Type     string `json:"type"`
	// play
	TrackIDs []int64 `json:"track_ids,omitempty"`
	Tracks   []Card  `json:"tracks,omitempty"`
	Mode     string  `json:"mode,omitempty"`
	Shuffle  bool    `json:"shuffle,omitempty"`
	// control
	Action string   `json:"action,omitempty"`
	Value  *float64 `json:"value,omitempty"`
}

// ConfirmEvent is a playlist draft. Nothing is saved until the user taps Save
// on the card the app shows for it.
type ConfirmEvent struct {
	DraftID     string  `json:"draft_id"`
	Name        string  `json:"name"`
	Description string  `json:"description,omitempty"`
	TrackIDs    []int64 `json:"track_ids"`
	Tracks      []Card  `json:"tracks"`
	Count       int     `json:"count"`
}

// UsageSummary is what a turn used.
type UsageSummary struct {
	InputTokens     int `json:"input_tokens"`
	OutputTokens    int `json:"output_tokens"`
	ReasoningTokens int `json:"reasoning_tokens,omitempty"`
	ModelCalls      int `json:"model_calls"`
	ToolRounds      int `json:"tool_rounds"`
}

// DoneEvent ends a turn that worked.
type DoneEvent struct {
	ConversationID int64        `json:"conversation_id"`
	Turns          int          `json:"turns"`
	Usage          UsageSummary `json:"usage"`
}

// ErrorEvent ends a turn that failed.
type ErrorEvent struct {
	Code              string     `json:"code"`
	Message           string     `json:"message"`
	Retryable         bool       `json:"retryable"`
	RetryAfterSeconds int        `json:"retry_after_seconds,omitempty"`
	ResetAt           *time.Time `json:"reset_at,omitempty"`
}

func (StatusEvent) EventName() string  { return "status" }
func (DeltaEvent) EventName() string   { return "delta" }
func (CardsEvent) EventName() string   { return "cards" }
func (ChoicesEvent) EventName() string { return "choices" }
func (MissingEvent) EventName() string { return "missing" }
func (ActionEvent) EventName() string  { return "action" }
func (ConfirmEvent) EventName() string { return "confirm" }
func (DoneEvent) EventName() string    { return "done" }
func (ErrorEvent) EventName() string   { return "error" }
