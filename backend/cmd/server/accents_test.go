package main

import (
	"context"
	"database/sql"
	"image/color"
	"io"
	"log/slog"
	"path/filepath"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/artwork"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// libraryWithUnanalysedCovers opens a database and stores covers the way a
// release before cover colours did: without an accent. It returns the database,
// its path and the cover that has a colour.
func libraryWithUnanalysedCovers(t *testing.T) (*db.DB, string, []byte) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "tempo.db")
	database, err := db.New(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	red := testmedia.Solid(40, 40, color.RGBA{200, 30, 30, 255}, true)
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	for _, cover := range [][]byte{red, testmedia.Solid(40, 40, color.RGBA{120, 120, 120, 255}, true)} {
		info := artwork.Describe(cover)
		if _, err := conn.Exec(`INSERT INTO artwork (hash, mime, width, height, full, thumb) VALUES (?, ?, ?, ?, ?, x'')`,
			artwork.Hash(cover), info.MIME, info.Width, info.Height, cover); err != nil {
			t.Fatal(err)
		}
	}
	return database, path, red
}

func accentOf(t *testing.T, path string, cover []byte) (accent string, isNull bool) {
	t.Helper()
	conn, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	var v sql.NullString
	if err := conn.QueryRow("SELECT accent FROM artwork WHERE hash = ?", artwork.Hash(cover)).Scan(&v); err != nil {
		t.Fatal(err)
	}
	return v.String, !v.Valid
}

// The server works out the colour of the covers an older release stored, in
// the background, and waiting for it is how shutdown knows it is done.
func TestStartupWorksOutTheAccentOfStoredCovers(t *testing.T) {
	database, path, red := libraryWithUnanalysedCovers(t)
	if _, isNull := accentOf(t, path, red); !isNull {
		t.Fatal("the cover already has an accent")
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))

	backfill := startAccentBackfill(context.Background(), database, logger)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := backfill.Wait(ctx); err != nil {
		t.Fatalf("waiting for the backfill: %v", err)
	}
	if got, isNull := accentOf(t, path, red); isNull || got != "#C81E1E" {
		t.Errorf("accent = %q (null %v), want #C81E1E", got, isNull)
	}
}

// A server that is shutting down does not wait for a backfill that has more
// to do: it stops at once, and the next start takes up the rest.
func TestStoppingTheServerStopsTheBackfill(t *testing.T) {
	database, path, red := libraryWithUnanalysedCovers(t)
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	backfill := startAccentBackfill(ctx, database, logger)
	waitCtx, stop := context.WithTimeout(context.Background(), 10*time.Second)
	defer stop()
	if err := backfill.Wait(waitCtx); err != nil {
		t.Fatalf("the backfill did not stop: %v", err)
	}
	if _, isNull := accentOf(t, path, red); !isNull {
		t.Error("a canceled backfill still worked out an accent")
	}
}
