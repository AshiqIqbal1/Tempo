package main

import (
	"context"
	"log/slog"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// accentBackfill is the background work of giving the covers an older release
// stored their accent colour (see db.DB.BackfillAccents).
type accentBackfill struct{ done chan struct{} }

// startAccentBackfill starts that work on its own goroutine and returns at
// once, so the server starts at the same speed however large the library is. A
// cover whose accent is still to come just has no accent until its turn: the
// app falls back to its own colour for it. The work stops when ctx is canceled,
// and the next start takes up the rest. Call Wait before the database closes,
// because it writes there.
func startAccentBackfill(ctx context.Context, database *db.DB, logger *slog.Logger) *accentBackfill {
	b := &accentBackfill{done: make(chan struct{})}
	go func() {
		defer close(b.done)
		start := time.Now()
		n, err := database.BackfillAccents(ctx)
		switch {
		case err != nil && ctx.Err() != nil:
			logger.Debug("cover colours stopped with the server; the next start finishes them", "covers", n)
		case err != nil:
			logger.Warn("could not work out the colour of every cover; the next start tries again", "covers", n, "error", err)
		case n > 0:
			logger.Info("worked out the colour of covers stored before cover colours existed",
				"covers", n, "took", time.Since(start).Round(time.Millisecond).String())
		}
	}()
	return b
}

// Wait returns once the backfill has stopped, or the error of ctx if that comes
// first.
func (b *accentBackfill) Wait(ctx context.Context) error {
	select {
	case <-b.done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}
