package voice

import (
	"context"
	"encoding/json"
	"image/color"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/testmedia"
)

// Every card the resolver returns carries the accent of its track's cover, so
// the app's player can take the colour the moment it starts a command.
func TestCardsCarryTheAccentOfTheCover(t *testing.T) {
	l := newLib(t)
	redCover := testmedia.Solid(40, 40, color.RGBA{200, 30, 30, 255}, true)
	for i, s := range []struct {
		title, album string
		cover        []byte
	}{{"Red Song", "Red Album", redCover}, {"Plain Song", "Plain Album", nil}} {
		id, _, err := l.db.InsertTrack(db.NewTrack{
			Track: models.Track{Title: s.title, Artist: "Band", Album: s.album, Path: "/music/" + string(rune('a'+i)) + ".mp3", Duration: 200},
			Art:   s.cover,
		})
		if err != nil {
			t.Fatal(err)
		}
		l.ids[s.title+"|Band"] = id
	}

	songs, err := l.store.Songs(context.Background(), []int64{l.ids["Red Song|Band"], l.ids["Plain Song|Band"]})
	if err != nil || len(songs) != 2 || songs[0].Accent != "#C81E1E" || songs[1].Accent != "" {
		t.Fatalf("Songs = %+v, %v, want the accent of the red one only", songs, err)
	}
	album, total, err := l.store.AlbumTracks(context.Background(), "Red Album", "Band", 10)
	if err != nil || total != 1 || album[0].Accent != "#C81E1E" {
		t.Fatalf("AlbumTracks = %+v, %v", album, err)
	}
	artist, _, err := l.store.ArtistTracks(context.Background(), "Band", 10)
	if err != nil || len(artist) != 2 {
		t.Fatalf("ArtistTracks = %+v, %v", artist, err)
	}
	accents := map[string]string{}
	for _, c := range artist {
		accents[c.Title] = c.Accent
	}
	if accents["Red Song"] != "#C81E1E" || accents["Plain Song"] != "" {
		t.Errorf("ArtistTracks accents = %v", accents)
	}

	res, _ := l.resolve("play red song")
	if len(res.Tracks) == 0 || res.Tracks[0].Accent != "#C81E1E" {
		t.Fatalf("result tracks = %+v, want the card with its accent", res.Tracks)
	}
	// In the JSON of the result, and left out of a card that has none.
	body, err := json.Marshal(res)
	if err != nil || !strings.Contains(string(body), `"accent":"#C81E1E"`) {
		t.Errorf("result JSON = %s, %v", body, err)
	}
	plain, _ := json.Marshal(songs[1])
	if strings.Contains(string(plain), "accent") {
		t.Errorf("a card without an accent has the field: %s", plain)
	}
}
