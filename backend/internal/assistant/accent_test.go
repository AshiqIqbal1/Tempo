package assistant_test

import (
	"context"
	"encoding/json"
	"image/color"
	"path/filepath"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/assistant"
	am "github.com/AshiqIqbal1/Tempo/backend/internal/assistant/assistanttest"
	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// The cards under a reply and in a play action carry the accent of each
// track's cover, so the app can tint its player before the library has loaded
// the track. The model never sees it: it has no use for a colour.
func TestCardsCarryTheAccentOfTheCover(t *testing.T) {
	lib := am.NewLibrary(
		assistant.Track{ID: 1, Title: "Red Song", Artist: "Band", Album: "Red", AlbumID: 1, Seconds: 200, Accent: "#C81E1E"},
		assistant.Track{ID: 2, Title: "Grey Song", Artist: "Band", Album: "Grey", AlbumID: 2, Seconds: 200},
	)
	model := am.Script(
		am.Call("search_library", `{"artist":"Band","limit":10}`),
		am.Call("play", `{"track_ids":[1,2]}`),
	)
	h := newHarness(t, withModel(model), withLibrary(lib))
	ev := h.mustChat(h.user("ann"), say("play band"))

	act := ev.first("action").(assistant.ActionEvent)
	if len(act.Tracks) != 2 || act.Tracks[0].Accent != "#C81E1E" || act.Tracks[1].Accent != "" {
		t.Errorf("action tracks = %+v, want the accent of the first only", act.Tracks)
	}
	cards := ev.first("cards").(assistant.CardsEvent)
	if len(cards.Items) != 2 || cards.Items[0].Accent != "#C81E1E" || cards.Items[1].Accent != "" {
		t.Errorf("cards = %+v, want the accent of the first only", cards.Items)
	}

	// As JSON the field is there for the first card and left out for the second.
	first, _ := json.Marshal(cards.Items[0])
	second, _ := json.Marshal(cards.Items[1])
	if !strings.Contains(string(first), `"accent":"#C81E1E"`) || strings.Contains(string(second), "accent") {
		t.Errorf("card JSON = %s and %s", first, second)
	}

	for i, req := range model.Requests() {
		if body, _ := json.Marshal(req); strings.Contains(string(body), "C81E1E") || strings.Contains(string(body), `"accent"`) {
			t.Errorf("request %d to the model mentions the accent: %s", i, body)
		}
	}
}

// The library over the database fills it from the cover it stores.
func TestStoreLibraryTracksCarryTheAccent(t *testing.T) {
	store, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	id, _, err := store.InsertTrack(db.NewTrack{
		Track: models.Track{Title: "Song", Artist: "Band", Album: "Album", Path: "/music/a.mp3", Duration: 200},
		Art:   testmedia.Solid(40, 40, color.RGBA{30, 60, 200, 255}, true),
	})
	if err != nil {
		t.Fatal(err)
	}
	lib := assistant.NewStoreLibrary(store)

	tracks, err := lib.Tracks(context.Background(), []int64{id})
	if err != nil || len(tracks) != 1 || tracks[0].Accent != "#1E3CC8" {
		t.Fatalf("Tracks = %+v, %v, want the accent #1E3CC8", tracks, err)
	}
	res, err := lib.Search(context.Background(), assistant.SearchParams{Query: "song", Limit: 5})
	if err != nil || len(res.Tracks) != 1 || res.Tracks[0].Accent != "#1E3CC8" {
		t.Fatalf("Search = %+v, %v, want the accent #1E3CC8", res, err)
	}
	album, err := lib.Album(context.Background(), assistant.AlbumParams{AlbumID: id})
	if err != nil || len(album.Tracks) != 1 || album.Tracks[0].Accent != "#1E3CC8" {
		t.Fatalf("Album = %+v, %v, want the accent #1E3CC8", album, err)
	}
}
