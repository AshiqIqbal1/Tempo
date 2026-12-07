package assistant

import (
	"context"
	"database/sql"
	"errors"
	"net/http"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// maxChatList is the most chats the history lists. A user keeps at most
// maxConversations, so this is a ceiling that retention normally stays under.
const maxChatList = 50

// Chats lists the user's own chats, the one used last first. It reads storage
// only: no model is called and nothing is taken from the day's quota or from
// the user's message limits. It returns the same error as Begin while the
// assistant is off.
func (s *Service) Chats(ctx context.Context, userID int64) ([]models.AssistantChatSummary, error) {
	if !s.Enabled() {
		return nil, errOff()
	}
	chats, err := s.store.ListAssistantChats(ctx, userID, maxChatList)
	if err != nil {
		return nil, internalError(s.logger, "list the chats", err)
	}
	return chats, nil
}

// Chat returns one of the user's chats with its words in order. A chat that
// does not exist and a chat of another user give the same not_found error, so
// one user's ids tell another nothing.
func (s *Service) Chat(ctx context.Context, userID, chatID int64) (models.AssistantChat, error) {
	if !s.Enabled() {
		return models.AssistantChat{}, errOff()
	}
	chat, err := s.store.AssistantChat(ctx, userID, chatID)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return models.AssistantChat{}, errChatNotFound()
	case err != nil:
		return models.AssistantChat{}, internalError(s.logger, "read the chat", err)
	}
	return chat, nil
}

func errChatNotFound() *Error {
	return &Error{Status: http.StatusNotFound, Code: "not_found", Message: "That conversation was not found."}
}
