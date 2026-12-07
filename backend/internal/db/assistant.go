package db

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// migrateV8 adds what the assistant stores.
//
// A conversation belongs to one user and goes with that user. A message is one
// side of a turn: the user's text or the assistant's answer. tool_summary is
// kept on the assistant's message and holds the names, arguments and track ids
// of the tools that turn called, never their raw results, which can contain
// text written by whoever tagged the files. assistant_usage counts the calls
// made to a model on each day (every attempt, including failed ones), so the
// daily cap survives a restart.
func migrateV8(ctx context.Context, tx *sql.Tx) error {
	return execAll(ctx, tx,
		`CREATE TABLE assistant_conversations (
			id         INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			title      TEXT NOT NULL,
			created_at INTEGER NOT NULL,
			updated_at INTEGER NOT NULL
		)`,
		`CREATE INDEX idx_assistant_conversations_user ON assistant_conversations(user_id, updated_at DESC)`,
		`CREATE INDEX idx_assistant_conversations_updated ON assistant_conversations(updated_at)`,
		`CREATE TABLE assistant_messages (
			conversation_id INTEGER NOT NULL REFERENCES assistant_conversations(id) ON DELETE CASCADE,
			seq             INTEGER NOT NULL,
			role            TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
			text            TEXT NOT NULL,
			tool_summary    TEXT NOT NULL DEFAULT '',
			tokens_in       INTEGER NOT NULL DEFAULT 0,
			tokens_out      INTEGER NOT NULL DEFAULT 0,
			created_at      INTEGER NOT NULL,
			PRIMARY KEY (conversation_id, seq)
		) WITHOUT ROWID`,
		`CREATE TABLE assistant_usage (
			day        TEXT NOT NULL,
			model      TEXT NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0,
			tokens_in  INTEGER NOT NULL DEFAULT 0,
			tokens_out INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (day, model)
		) WITHOUT ROWID`,
	)
}

// AppendAssistantTurn stores a finished turn and returns the id of its
// conversation. With ConversationID 0 it starts a conversation, first removing
// the user's conversations that retention no longer keeps. It returns
// sql.ErrNoRows when ConversationID names a conversation of another user or
// one that does not exist.
func (db *DB) AppendAssistantTurn(ctx context.Context, t models.AssistantTurn) (int64, error) {
	id := t.ConversationID
	at := t.At.Unix()
	err := db.inTxCtx(ctx, func(tx *sql.Tx) error {
		if id == 0 {
			if t.Retention > 0 {
				if _, err := tx.ExecContext(ctx,
					"DELETE FROM assistant_conversations WHERE user_id = ? AND updated_at < ?",
					t.UserID, t.At.Add(-t.Retention).Unix()); err != nil {
					return err
				}
			}
			if t.MaxConversations > 0 {
				if _, err := tx.ExecContext(ctx, `
					DELETE FROM assistant_conversations
					WHERE user_id = ? AND id NOT IN (
						SELECT id FROM assistant_conversations WHERE user_id = ?
						ORDER BY updated_at DESC, id DESC LIMIT ?)`,
					t.UserID, t.UserID, max(t.MaxConversations-1, 0)); err != nil {
					return err
				}
			}
			if err := tx.QueryRowContext(ctx, `
				INSERT INTO assistant_conversations (user_id, title, created_at, updated_at)
				VALUES (?, ?, ?, ?) RETURNING id`,
				t.UserID, t.Title, at, at).Scan(&id); err != nil {
				return err
			}
		} else {
			res, err := tx.ExecContext(ctx,
				"UPDATE assistant_conversations SET updated_at = MAX(updated_at, ?) WHERE id = ? AND user_id = ?",
				at, id, t.UserID)
			if err != nil {
				return err
			}
			if n, err := res.RowsAffected(); err != nil {
				return err
			} else if n == 0 {
				return sql.ErrNoRows
			}
		}

		var last int
		if err := tx.QueryRowContext(ctx,
			"SELECT COALESCE(MAX(seq), 0) FROM assistant_messages WHERE conversation_id = ?", id).Scan(&last); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO assistant_messages (conversation_id, seq, role, text, created_at)
			VALUES (?, ?, 'user', ?, ?)`, id, last+1, t.UserText, at); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `
			INSERT INTO assistant_messages (conversation_id, seq, role, text, tool_summary, tokens_in, tokens_out, created_at)
			VALUES (?, ?, 'assistant', ?, ?, ?, ?, ?)`,
			id, last+2, t.AssistantText, t.ToolSummary, t.TokensIn, t.TokensOut, at)
		return err
	})
	if err != nil {
		return 0, err
	}
	return id, nil
}

// LoadAssistantConversation returns the last window turns of a conversation
// and the tool summaries of all of them. It returns sql.ErrNoRows when the
// conversation does not exist or belongs to another user, so one user's
// conversation ids tell another nothing.
func (db *DB) LoadAssistantConversation(ctx context.Context, userID, conversationID int64, window int) (models.AssistantContext, error) {
	out := models.AssistantContext{ConversationID: conversationID}
	var owned int
	if err := db.read.QueryRowContext(ctx,
		"SELECT 1 FROM assistant_conversations WHERE id = ? AND user_id = ?", conversationID, userID).Scan(&owned); err != nil {
		return out, err
	}
	if err := db.read.QueryRowContext(ctx,
		"SELECT COUNT(*) FROM assistant_messages WHERE conversation_id = ? AND role = 'user'", conversationID).Scan(&out.TurnCount); err != nil {
		return out, err
	}

	rows, err := db.read.QueryContext(ctx,
		"SELECT tool_summary FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant' ORDER BY seq", conversationID)
	if err != nil {
		return out, err
	}
	out.ToolSummaries, err = collect(rows, func(r *sql.Rows) (string, error) {
		var s string
		return s, r.Scan(&s)
	})
	if err != nil {
		return out, err
	}

	if window < 1 {
		return out, nil
	}
	type message struct {
		role, text, summary string
		at                  time.Time
	}
	rows, err = db.read.QueryContext(ctx, `
		SELECT role, text, tool_summary, created_at FROM assistant_messages
		WHERE conversation_id = ? ORDER BY seq DESC LIMIT ?`, conversationID, window*2)
	if err != nil {
		return out, err
	}
	newestFirst, err := collect(rows, func(r *sql.Rows) (message, error) {
		var m message
		var at int64
		err := r.Scan(&m.role, &m.text, &m.summary, &at)
		m.at = time.Unix(at, 0).UTC()
		return m, err
	})
	if err != nil {
		return out, err
	}
	for i := len(newestFirst) - 1; i >= 0; i-- {
		m := newestFirst[i]
		switch m.role {
		case "user":
			out.Turns = append(out.Turns, models.AssistantStoredTurn{UserText: m.text, At: m.at})
		case "assistant":
			if n := len(out.Turns); n > 0 && out.Turns[n-1].AssistantText == "" {
				out.Turns[n-1].AssistantText = m.text
				out.Turns[n-1].ToolSummary = m.summary
			}
		}
	}
	return out, nil
}

// PurgeAssistantConversations removes every conversation that was last used
// before olderThan, whoever owns it, and returns how many it removed.
func (db *DB) PurgeAssistantConversations(ctx context.Context, olderThan time.Time) (int64, error) {
	res, err := db.write.ExecContext(ctx, "DELETE FROM assistant_conversations WHERE updated_at < ?", olderThan.Unix())
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

// AssistantAttempts returns how many calls were made to model on day.
func (db *DB) AssistantAttempts(ctx context.Context, day, model string) (int, error) {
	var n int
	err := db.read.QueryRowContext(ctx,
		"SELECT attempts FROM assistant_usage WHERE day = ? AND model = ?", day, model).Scan(&n)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	return n, err
}

// AddAssistantAttempt counts one more call to model on day and returns the
// new total. Callers count before they call, so a call that fails, times out
// or is cut off is counted as well.
func (db *DB) AddAssistantAttempt(ctx context.Context, day, model string) (int, error) {
	var n int
	err := db.write.QueryRowContext(ctx, `
		INSERT INTO assistant_usage (day, model, attempts) VALUES (?, ?, 1)
		ON CONFLICT (day, model) DO UPDATE SET attempts = attempts + 1
		RETURNING attempts`, day, model).Scan(&n)
	return n, err
}

// AddAssistantTokens adds the tokens a call used to the totals of its day.
func (db *DB) AddAssistantTokens(ctx context.Context, day, model string, in, out int) error {
	_, err := db.write.ExecContext(ctx, `
		INSERT INTO assistant_usage (day, model, tokens_in, tokens_out) VALUES (?, ?, ?, ?)
		ON CONFLICT (day, model) DO UPDATE SET
			tokens_in = tokens_in + excluded.tokens_in,
			tokens_out = tokens_out + excluded.tokens_out`, day, model, in, out)
	return err
}

// ListAssistantChats returns the user's chats, the one used last first, at
// most limit of them. The list is empty, not nil, for a user with no chats. It
// reads no message text, only the number of questions each chat holds.
func (db *DB) ListAssistantChats(ctx context.Context, userID int64, limit int) ([]models.AssistantChatSummary, error) {
	rows, err := db.read.QueryContext(ctx, `
		SELECT c.id, c.title, c.updated_at,
		       (SELECT COUNT(*) FROM assistant_messages m WHERE m.conversation_id = c.id AND m.role = 'user')
		FROM assistant_conversations c
		WHERE c.user_id = ?
		ORDER BY c.updated_at DESC, c.id DESC LIMIT ?`, userID, max(limit, 1))
	if err != nil {
		return nil, err
	}
	out, err := collect(rows, func(r *sql.Rows) (models.AssistantChatSummary, error) {
		var s models.AssistantChatSummary
		var at int64
		err := r.Scan(&s.ID, &s.Title, &at, &s.Turns)
		s.UpdatedAt = time.Unix(at, 0).UTC()
		return s, err
	})
	if out == nil {
		out = []models.AssistantChatSummary{}
	}
	return out, err
}

// AssistantChat returns one chat with its words in order. It returns
// sql.ErrNoRows when the chat does not exist or belongs to another user, the
// same as LoadAssistantConversation, so one user's ids tell another nothing.
func (db *DB) AssistantChat(ctx context.Context, userID, chatID int64) (models.AssistantChat, error) {
	out := models.AssistantChat{ID: chatID, Messages: []models.AssistantChatMessage{}}
	if err := db.read.QueryRowContext(ctx,
		"SELECT title FROM assistant_conversations WHERE id = ? AND user_id = ?", chatID, userID).Scan(&out.Title); err != nil {
		return models.AssistantChat{}, err
	}
	rows, err := db.read.QueryContext(ctx,
		"SELECT role, text FROM assistant_messages WHERE conversation_id = ? ORDER BY seq", chatID)
	if err != nil {
		return models.AssistantChat{}, err
	}
	msgs, err := collect(rows, func(r *sql.Rows) (models.AssistantChatMessage, error) {
		var m models.AssistantChatMessage
		return m, r.Scan(&m.Role, &m.Text)
	})
	if err != nil {
		return models.AssistantChat{}, err
	}
	for _, m := range msgs {
		if m.Role == "user" {
			out.Turns++
		}
		out.Messages = append(out.Messages, m)
	}
	return out, nil
}
