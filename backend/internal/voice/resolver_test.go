package voice

import (
	"context"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

type song struct{ title, artist, album string }

// lib is a library for a test: a real database, the real search index, one
// signed-in user and the playlists that user can see.
type lib struct {
	t        *testing.T
	db       *db.DB
	store    *StoreLibrary
	resolver *Resolver
	user     models.User
	other    models.User
	ids      map[string]int64 // "title|artist" to track id
	n        int
}

func newLib(t *testing.T) *lib {
	t.Helper()
	database, err := db.New(filepath.Join(t.TempDir(), "tempo.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	l := &lib{t: t, db: database, ids: map[string]int64{}}
	if l.user, err = database.CreateFirstAdmin("alice", "hash", time.Now()); err != nil {
		t.Fatal(err)
	}
	if l.other, err = database.CreateUser("bob", "hash", "user", time.Now()); err != nil {
		t.Fatal(err)
	}
	l.store = NewStoreLibrary(database)
	l.resolver = NewResolver(l.store)
	return l
}

func (l *lib) add(songs ...song) *lib {
	l.t.Helper()
	for _, s := range songs {
		l.n++
		nt := db.NewTrack{Track: models.Track{
			Title: s.title, Artist: s.artist, Album: s.album, Year: 2000, Duration: 200,
			Path: fmt.Sprintf("/music/lib/%05d.mp3", l.n),
		}}
		id, _, err := l.db.InsertTrack(nt)
		if err != nil {
			l.t.Fatal(err)
		}
		l.ids[s.title+"|"+s.artist] = id
	}
	return l
}

func (l *lib) playlist(owner models.User, name string, songs ...string) int64 {
	l.t.Helper()
	id, err := l.db.CreatePlaylist(owner.ID, name)
	if err != nil {
		l.t.Fatal(err)
	}
	for _, key := range songs {
		if err := l.db.AddTrackToPlaylist(id, l.ids[key]); err != nil {
			l.t.Fatalf("add %q: %v", key, err)
		}
	}
	return id
}

func (l *lib) resolve(say string) (Result, Trace) {
	l.t.Helper()
	res, trace, err := l.resolver.Resolve(context.Background(), l.user.ID, say)
	if err != nil {
		l.t.Fatalf("Resolve(%q): %v", say, err)
	}
	return res, trace
}

func titlesOf(cards []Card) []string {
	var out []string
	for _, c := range cards {
		out = append(out, c.Title)
	}
	return out
}

// fixtureLib is the library most tests use: music from several languages, with
// the near misses a real library has, and a few playlists.
func fixtureLib(t *testing.T) *lib {
	l := newLib(t).add(
		song{"Get Lucky", "Daft Punk", "Random Access Memories"},
		song{"Instant Crush", "Daft Punk", "Random Access Memories"},
		song{"Lose Yourself to Dance", "Daft Punk", "Random Access Memories"},
		song{"Giorgio by Moroder", "Daft Punk", "Random Access Memories"},
		song{"Around the World", "Daft Punk", "Homework"},
		song{"Da Funk", "Daft Punk", "Homework"},
		song{"Come Together", "The Beatles", "Abbey Road"},
		song{"Something", "The Beatles", "Abbey Road"},
		song{"Here Comes the Sun", "The Beatles", "Abbey Road"},
		song{"Octopus's Garden", "The Beatles", "Abbey Road"},
		song{"Taxman", "The Beatles", "Revolver"},
		song{"Eleanor Rigby", "The Beatles", "Revolver"},
		song{"Munbe Vaa", "A. R. Rahman", "Sillunu Oru Kaadhal"},
		song{"Nenjukkul Peidhidum", "A. R. Rahman", "Sillunu Oru Kaadhal"},
		song{"Jai Ho", "A. R. Rahman", "Slumdog Millionaire"},
		song{"Kun Faya Kun", "A. R. Rahman", "Rockstar"},
		song{"Why This Kolaveri Di", "Dhanush", "3"},
		song{"Airbag", "Radiohead", "OK Computer"},
		song{"Paranoid Android", "Radiohead", "OK Computer"},
		song{"Karma Police", "Radiohead", "OK Computer"},
		song{"Reckoner", "Radiohead", "In Rainbows"},
		song{"Bohemian Rhapsody", "Queen", "A Night at the Opera"},
		song{"Love of My Life", "Queen", "A Night at the Opera"},
		song{"Don't Stop Me Now", "Queen", "Greatest Hits"},
		song{"Under Pressure", "Queen", "Greatest Hits"},
		song{"Somebody to Love", "Queen", "Greatest Hits"},
		song{"Hello", "Adele", "25"},
		song{"Hello", "Lionel Richie", "Can't Slow Down"},
		song{"Stand by Me", "Ben E. King", "Stand by Me"},
		song{"Blinding Lights", "The Weeknd", "After Hours"},
		song{"Save Your Tears", "The Weeknd", "After Hours"},
		song{"Shake It Off", "Taylor Swift", "1989"},
		song{"Blank Space", "Taylor Swift", "1989"},
		song{"Thriller", "Michael Jackson", "Thriller"},
		song{"Beat It", "Michael Jackson", "Thriller"},
		song{"Billie Jean", "Michael Jackson", "Thriller"},
		song{"Tum Hi Ho", "Arijit Singh", "Aashiqui 2"},
		song{"Yellow", "Coldplay", "Parachutes"},
		song{"Trouble", "Coldplay", "Parachutes"},
		song{"Time", "Pink Floyd", "The Dark Side of the Moon"},
		song{"Money", "Pink Floyd", "The Dark Side of the Moon"},
		song{"Us and Them", "Pink Floyd", "The Dark Side of the Moon"},
		song{"Happy", "Pharrell Williams", "G I R L"},
	)
	l.playlist(l.user, "Gym", "Get Lucky|Daft Punk", "Blinding Lights|The Weeknd")
	l.playlist(l.user, "Gym Hits", "Beat It|Michael Jackson")
	l.playlist(l.user, "Road Trip", "Come Together|The Beatles", "Hello|Adele")
	l.playlist(l.user, "Chill Vibes", "Yellow|Coldplay")
	l.playlist(l.user, "Workout Mix", "Jai Ho|A. R. Rahman")
	l.playlist(l.user, "Liked Songs")
	l.playlist(l.other, "Zumba", "Taxman|The Beatles")
	return l
}

// A spoken phrase and what the resolver must make of it. tracks lists the
// titles it must hand to the player, in order, when that matters.
type phrase struct {
	say       string
	action    Action
	name      string
	subtitle  string
	confident bool
	tracks    []string
	mode      string
	shuffle   bool
}

func TestResolveSpokenPhrases(t *testing.T) {
	l := fixtureLib(t)
	gym := playlistID(t, l, "Gym")
	roadTrip := playlistID(t, l, "Road Trip")
	chill := playlistID(t, l, "Chill Vibes")
	workout := playlistID(t, l, "Workout Mix")
	liked := playlistID(t, l, "Liked Songs")
	_ = gym

	tests := []phrase{
		// A song, said the way it is written.
		{say: "play get lucky", action: PlaySong, name: "Get Lucky", subtitle: "Daft Punk", confident: true, tracks: []string{"Get Lucky"}, mode: "replace"},
		{say: "Play Get Lucky.", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "PLAY GET LUCKY PLEASE", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "play getlucky", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "hey tempo, can you play get lucky for me", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "play get lucky by daft punk", action: PlaySong, name: "Get Lucky", subtitle: "Daft Punk", confident: true},
		{say: "play get lucky daft punk", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "play the song get lucky", action: PlaySong, name: "Get Lucky", confident: true},
		{say: "play don't stop me now", action: PlaySong, name: "Don't Stop Me Now", confident: true},
		{say: "play dont stop me now", action: PlaySong, name: "Don't Stop Me Now", confident: true},
		{say: "play stand by me", action: PlaySong, name: "Stand by Me", subtitle: "Ben E. King", confident: true},
		{say: "play time", action: PlaySong, name: "Time", subtitle: "Pink Floyd", confident: true},
		{say: "play money", action: PlaySong, name: "Money", confident: true},
		{say: "play jai ho", action: PlaySong, name: "Jai Ho", confident: true},
		{say: "play kun faya kun", action: PlaySong, name: "Kun Faya Kun", confident: true},
		{say: "play kun fayakun", action: PlaySong, name: "Kun Faya Kun", confident: true},
		{say: "play blinding lights", action: PlaySong, name: "Blinding Lights", confident: true},

		// Spelled the way it sounds: spacing, small typos, phonetic spelling.
		{say: "munbe vaa", action: "", name: ""}, // no verb: not a command
		{say: "play munbe vaa", action: PlaySong, name: "Munbe Vaa", subtitle: "A. R. Rahman", confident: true},
		{say: "play munbevaa", action: PlaySong, name: "Munbe Vaa", confident: true},
		{say: "play MUNBE VAA", action: PlaySong, name: "Munbe Vaa", confident: true},
		{say: "play moonbay vaa", action: PlaySong, name: "Munbe Vaa", confident: true},
		{say: "play mumbai vaa", action: PlaySong, name: "Munbe Vaa", confident: true},
		{say: "play munbe va", action: PlaySong, name: "Munbe Vaa", confident: true},
		{say: "play bohemian rapsody", action: PlaySong, name: "Bohemian Rhapsody", confident: true},
		{say: "play blnding lights", action: PlaySong, name: "Blinding Lights", confident: true},
		{say: "play karma polise", action: PlaySong, name: "Karma Police", confident: true},
		{say: "play toom hee ho", action: PlaySong, name: "Tum Hi Ho", confident: true},
		{say: "play nenjukul peidhidum", action: PlaySong, name: "Nenjukkul Peidhidum", confident: true},
		{say: "play why this colavery dee", action: PlaySong, name: "Why This Kolaveri Di", confident: true},
		// Part of a name: the only track that has it, but not what was said, so it says so.
		{say: "play bohemian", action: PlaySong, name: "Bohemian Rhapsody", confident: true},
		{say: "play kolaveri", action: PlaySong, name: "Why This Kolaveri Di", confident: false},
		{say: "play kolaveri di", action: PlaySong, name: "Why This Kolaveri Di", confident: false},
		{say: "play lucky", action: PlaySong, name: "Get Lucky", confident: false},
		// Close to two names, or too far from one to be sure.
		{say: "play munbe vee", action: PlaySong, name: "Munbe Vaa", confident: false},
		{say: "play come together by oasis", action: PlaySong, name: "Come Together", subtitle: "The Beatles", confident: false},

		// An album, an artist and a playlist.
		{say: "play abbey road", action: PlayAlbum, name: "Abbey Road", subtitle: "The Beatles", confident: true,
			tracks: []string{"Come Together", "Something", "Here Comes the Sun", "Octopus's Garden"}},
		{say: "play the album abbey road", action: PlayAlbum, name: "Abbey Road", confident: true},
		{say: "play abbey road by the beatles", action: PlayAlbum, name: "Abbey Road", confident: true},
		{say: "play revolver", action: PlayAlbum, name: "Revolver", confident: true, tracks: []string{"Taxman", "Eleanor Rigby"}},
		{say: "play ok computer", action: PlayAlbum, name: "OK Computer", confident: true},
		{say: "play random access memories", action: PlayAlbum, name: "Random Access Memories", confident: true},
		{say: "play aashiqui 2", action: PlayAlbum, name: "Aashiqui 2", confident: true},
		{say: "play 1989", action: PlayAlbum, name: "1989", subtitle: "Taylor Swift", confident: true},
		{say: "play the dark side of the moon", action: PlayAlbum, name: "The Dark Side of the Moon", confident: true},
		{say: "play thriller", action: PlaySong, name: "Thriller", confident: true}, // the title track, not an unsure choice between it and its album
		{say: "play the album thriller", action: PlayAlbum, name: "Thriller", confident: true, tracks: []string{"Thriller", "Beat It", "Billie Jean"}},
		{say: "play parachutes", action: PlayAlbum, name: "Parachutes", confident: true},

		{say: "play the beatles", action: PlayArtist, name: "The Beatles", confident: true,
			tracks: []string{"Come Together", "Here Comes the Sun", "Octopus's Garden", "Something", "Eleanor Rigby", "Taxman"}}, // by album, then title
		{say: "play beatles", action: PlayArtist, name: "The Beatles", confident: true},
		{say: "play daft punk", action: PlayArtist, name: "Daft Punk", confident: true},
		{say: "play songs by daft punk", action: PlayArtist, name: "Daft Punk", confident: true},
		{say: "play something by radiohead", action: PlayArtist, name: "Radiohead", confident: true},
		{say: "play me some music by queen", action: PlayArtist, name: "Queen", confident: true},
		{say: "play queen", action: PlayArtist, name: "Queen", confident: true},
		{say: "play radiohed", action: PlayArtist, name: "Radiohead", confident: true},
		{say: "play a r rahman", action: PlayArtist, name: "A. R. Rahman", confident: true},
		{say: "play ar rahman", action: PlayArtist, name: "A. R. Rahman", confident: true},
		{say: "play michael jackson", action: PlayArtist, name: "Michael Jackson", confident: true},
		{say: "play arijit singh", action: PlayArtist, name: "Arijit Singh", confident: true},
		{say: "play coldplay", action: PlayArtist, name: "Coldplay", confident: true},
		{say: "shuffle the beatles", action: PlayArtist, name: "The Beatles", confident: true, shuffle: true},

		{say: "play my gym playlist", action: PlayPlaylist, name: "Gym", confident: true, tracks: []string{"Get Lucky", "Blinding Lights"}},
		{say: "play gym", action: PlayPlaylist, name: "Gym", confident: true},
		{say: "play the playlist road trip", action: PlayPlaylist, name: "Road Trip", confident: true, tracks: []string{"Come Together", "Hello"}},
		{say: "play road trip", action: PlayPlaylist, name: "Road Trip", confident: true},
		{say: "play chill vibes", action: PlayPlaylist, name: "Chill Vibes", confident: true}, // a mood word that is exactly a playlist's name
		{say: "play my workout playlist", action: PlayPlaylist, name: "Workout Mix", confident: true},
		{say: "play gym hits", action: PlayPlaylist, name: "Gym Hits", confident: true},
		{say: "shuffle my chill vibes playlist", action: PlayPlaylist, name: "Chill Vibes", confident: true, shuffle: true},
		{say: "play happy", action: PlaySong, name: "Happy", confident: true}, // a mood word that is exactly a song's name

		// Two things with the same name: it picks one, and says it is not sure.
		{say: "play hello", action: ChooseSong, confident: false, tracks: []string{"Hello", "Hello"}}, // two songs with one title: asked which
		{say: "play hello by adele", action: PlaySong, name: "Hello", subtitle: "Adele", confident: true},
		{say: "play hello by lionel richie", action: PlaySong, name: "Hello", subtitle: "Lionel Richie", confident: true},

		// The queue.
		{say: "play get lucky next", action: PlayNext, name: "Get Lucky", confident: true, tracks: []string{"Get Lucky"}, mode: "next"},
		{say: "play munbe vaa after this", action: PlayNext, name: "Munbe Vaa", confident: true, mode: "next"},
		{say: "add instant crush to the queue", action: AddToQueue, name: "Instant Crush", confident: true, tracks: []string{"Instant Crush"}, mode: "append"},
		{say: "queue up come together", action: AddToQueue, name: "Come Together", confident: true, mode: "append"},
		{say: "add abbey road to the queue", action: AddToQueue, name: "Abbey Road", confident: true,
			tracks: []string{"Come Together", "Something", "Here Comes the Sun", "Octopus's Garden"}, mode: "append"},
		{say: "clear the queue", action: ClearQueue, confident: true},
		{say: "empty my queue", action: ClearQueue, confident: true},

		// What is playing and the library.
		{say: "what's playing", action: WhatIsPlaying, confident: true},
		{say: "what song is this", action: WhatIsPlaying, confident: true},
		{say: "who sings this", action: WhatIsPlaying, confident: true},
		{say: "like this song", action: Like, name: "Liked Songs", confident: true},
		{say: "add this to my road trip playlist", action: AddToPlaylist, name: "Road Trip", confident: true},
		{say: "add this to gym", action: AddToPlaylist, name: "Gym", confident: true},
		{say: "add this song to the workout playlist", action: AddToPlaylist, name: "Workout Mix", confident: true},
		{say: "add this to my chill vibe playlist", action: AddToPlaylist, name: "Chill Vibes", confident: true},
		{say: "add this to favourites", action: Like, name: "Liked Songs", confident: true}, // no playlist of that name: the likes

		// Nothing matches, or it is not for the resolver. The assistant answers.
		{say: "play despacito"},
		{say: "play the song that goes na na na hey hey hey"},
		{say: "play zzzz qqqq xxxx"},
		{say: "play around the globe"},
		{say: "play zumba"}, // another user's playlist
		{say: "play my zumba playlist"},
		{say: "add this to the zumba playlist"},
		{say: "add this to the queue"},
		{say: "play something"},
		{say: "play some music"},
		{say: "play some jazz"},
		{say: "play something relaxing"},
		{say: "play something happy"},
		{say: "play songs like get lucky"},
		{say: "play something similar to radiohead"},
		{say: "play my most played songs"},
		{say: "play songs from the 90s"},
		{say: "play next song"},
		{say: "pause"},
		{say: "next"},
		{say: "tell me a joke"},
		{say: "what's the weather like"},
		{say: "make me a playlist for a road trip"},
		{say: "play"},
		{say: "   "},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			res, _ := l.resolve(tc.say)
			if tc.action == "" {
				if res.Match || res.Action != "" || res.Confident || res.Confidence != 0 || res.Tracks != nil {
					t.Fatalf("got %+v, want no match", res)
				}
				return
			}
			if !res.Match || res.Action != tc.action {
				t.Fatalf("got match=%v action=%q name=%q confidence=%d, want %q", res.Match, res.Action, res.Name, res.Confidence, tc.action)
			}
			if res.Name != tc.name {
				t.Errorf("name = %q, want %q", res.Name, tc.name)
			}
			if tc.subtitle != "" && res.Subtitle != tc.subtitle {
				t.Errorf("subtitle = %q, want %q", res.Subtitle, tc.subtitle)
			}
			if res.Confident != tc.confident {
				t.Errorf("confident = %v with confidence %d and runner-up %d, want %v", res.Confident, res.Confidence, res.RunnerUp, tc.confident)
			}
			if res.Confident && (res.Confidence < ConfidentScore || res.Confidence-res.RunnerUp < ConfidentMargin) {
				t.Errorf("confident with confidence %d and runner-up %d, which is under the bar", res.Confidence, res.RunnerUp)
			}
			if !res.Confident && res.Confidence < MinScore {
				t.Errorf("an unsure match with confidence %d is under the floor of %d", res.Confidence, MinScore)
			}
			if res.Confidence < 0 || res.Confidence > 100 || res.RunnerUp < 0 || res.RunnerUp > res.Confidence {
				t.Errorf("confidence %d and runner-up %d are not scores that make sense", res.Confidence, res.RunnerUp)
			}
			if tc.tracks != nil && !slices.Equal(titlesOf(res.Tracks), tc.tracks) {
				t.Errorf("tracks = %q, want %q", titlesOf(res.Tracks), tc.tracks)
			}
			if tc.mode != "" && res.Mode != tc.mode {
				t.Errorf("mode = %q, want %q", res.Mode, tc.mode)
			}
			if res.Shuffle != tc.shuffle {
				t.Errorf("shuffle = %v, want %v", res.Shuffle, tc.shuffle)
			}
			switch res.Action {
			case PlaySong, PlayAlbum, PlayArtist, PlayPlaylist, PlayNext, AddToQueue:
				if len(res.Tracks) == 0 || res.Total < len(res.Tracks) {
					t.Errorf("a play with %d tracks and a total of %d", len(res.Tracks), res.Total)
				}
				for _, c := range res.Tracks {
					if c.ID == 0 || c.Title == "" {
						t.Errorf("track card %+v has no id or no title", c)
					}
				}
			case ClearQueue, WhatIsPlaying, Like, AddToPlaylist:
				if res.Tracks != nil {
					t.Errorf("%s carries tracks %v", res.Action, titlesOf(res.Tracks))
				}
			}
		})
	}

	// The playlist ids come with the playlist actions.
	for _, tc := range []struct {
		say  string
		want int64
	}{
		{"add this to my road trip playlist", roadTrip},
		{"add this to my chill vibes playlist", chill},
		{"add this to the workout playlist", workout},
		{"like this song", liked},
		{"play the playlist road trip", roadTrip},
	} {
		if res, _ := l.resolve(tc.say); res.PlaylistID != tc.want {
			t.Errorf("%q: playlist_id = %d, want %d", tc.say, res.PlaylistID, tc.want)
		}
	}
}

func playlistID(t *testing.T, l *lib, name string) int64 {
	t.Helper()
	got, err := l.db.PlaylistNames(l.user.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range got {
		if p.Name == name {
			return p.ID
		}
	}
	t.Fatalf("no playlist %q", name)
	return 0
}

// "Like this" needs somewhere to put the track. The first time there is no such
// playlist, so the answer says which name to create and that none exists yet.
func TestLikeWithoutALikedSongsPlaylist(t *testing.T) {
	l := newLib(t).add(song{"Get Lucky", "Daft Punk", "RAM"})
	res, _ := l.resolve("like this song")
	if !res.Match || res.Action != Like || res.Name != "Liked Songs" || res.PlaylistID != 0 {
		t.Errorf("got %+v, want a like into the playlist Liked Songs that does not exist yet (id 0)", res)
	}
	res, _ = l.resolve("add this to favorites")
	if res.Action != Like {
		t.Errorf("add this to favorites = %+v, want a like", res)
	}
}

// Two scores that are close must come back unsure, even when both are high.
func TestCloseScoresAreUnsure(t *testing.T) {
	tests := []struct {
		name      string
		songs     []song
		say       string
		confident bool
		runnerUp  func(score int) bool // what the runner-up's score must satisfy
	}{
		{
			name:      "the same title by two artists",
			songs:     []song{{"Love Story", "Taylor Swift", "Fearless"}, {"Love Story", "Indila", "Mini World"}},
			say:       "play love story",
			confident: false,
			runnerUp:  func(score int) bool { return score == 100 },
		},
		{
			name:      "a title and the same title in brackets by someone else",
			songs:     []song{{"Come Together", "The Beatles", "Abbey Road"}, {"Come Together (Live)", "Oasis", "Familiar to Millions"}},
			say:       "play come together",
			confident: false,
			runnerUp:  func(score int) bool { return score >= 90 },
		},
		{
			name:      "two names that sound like what was said",
			songs:     []song{{"Munbe Vaa", "A. R. Rahman", "SOK"}, {"Munbe Va", "Someone Else", "Covers"}},
			say:       "play moonbay vaa",
			confident: false,
			runnerUp:  func(score int) bool { return score >= 90 },
		},
		{
			name:      "an album and a song that is not on it",
			songs:     []song{{"Revolver", "Another Band", "Debut"}, {"Taxman", "The Beatles", "Revolver"}},
			say:       "play revolver",
			confident: false,
			runnerUp:  func(score int) bool { return score == 100 },
		},
		{
			name:      "an exact name and a longer one that starts with it",
			songs:     []song{{"Gold", "Spandau Ballet", "Gold"}, {"Gold Digger", "Kanye West", "Late Registration"}},
			say:       "play gold",
			confident: true, // the title track and its album are one thing, and the longer name is far behind
			runnerUp:  func(score int) bool { return score >= 80 && score <= 100-ConfidentMargin },
		},
		{
			name:      "the same song on two albums by the same artist",
			songs:     []song{{"Get Lucky", "Daft Punk", "Random Access Memories"}, {"Get Lucky", "Daft Punk", "Essentials"}},
			say:       "play get lucky",
			confident: true,
			runnerUp:  func(score int) bool { return score == 0 },
		},
		{
			name:      "the same song with and without a note, by the same artist",
			songs:     []song{{"Get Lucky", "Daft Punk", "Random Access Memories"}, {"Get Lucky (Radio Edit)", "Daft Punk", "Singles"}},
			say:       "play get lucky",
			confident: true,
			runnerUp:  func(score int) bool { return score == 0 },
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			l := newLib(t).add(tc.songs...)
			res, _ := l.resolve(tc.say)
			if !res.Match {
				t.Fatalf("no match, want a best guess: %+v", res)
			}
			if res.Confident != tc.confident {
				t.Errorf("confident = %v (confidence %d, runner-up %d), want %v", res.Confident, res.Confidence, res.RunnerUp, tc.confident)
			}
			if !tc.runnerUp(res.RunnerUp) {
				t.Errorf("runner-up %d (confidence %d) is not what the case expects", res.RunnerUp, res.Confidence)
			}
			// Asking twice picks the same one.
			again, _ := l.resolve(tc.say)
			if again.Name != res.Name || again.Subtitle != res.Subtitle || again.Tracks[0].ID != res.Tracks[0].ID {
				t.Errorf("the pick changed between two asks: %q by %q, then %q by %q", res.Name, res.Subtitle, again.Name, again.Subtitle)
			}
		})
	}
}

func TestEmptyLibraryHasNoMatch(t *testing.T) {
	l := newLib(t)
	for _, say := range []string{"play get lucky", "play the beatles", "play my gym playlist", "add this to gym"} {
		if res, _ := l.resolve(say); res.Match {
			t.Errorf("%q = %+v in an empty library, want no match", say, res)
		}
	}
	// What needs no library still resolves.
	if res, _ := l.resolve("clear the queue"); !res.Match || res.Action != ClearQueue {
		t.Errorf("clear the queue = %+v", res)
	}
}

func TestLibraryWithNothingCloseHasNoMatch(t *testing.T) {
	l := newLib(t).add(
		song{"Airbag", "Radiohead", "OK Computer"},
		song{"Paranoid Android", "Radiohead", "OK Computer"},
		song{"Reckoner", "Radiohead", "In Rainbows"},
	)
	for _, say := range []string{"play get lucky", "play munbe vaa", "play the beatles", "play abbey road", "play my gym playlist"} {
		res, trace := l.resolve(say)
		if res.Match || res.Confidence != 0 || res.Action != "" {
			t.Errorf("%q = %+v, want no match", say, res)
		}
		if trace.Outcome != "no match" {
			t.Errorf("%q: trace outcome = %q, want %q", say, trace.Outcome, "no match")
		}
	}
}

func TestTracksMissingFromDiskAreNotPlayed(t *testing.T) {
	l := newLib(t).add(song{"Get Lucky", "Daft Punk", "RAM"}, song{"Instant Crush", "Daft Punk", "RAM"})
	if err := l.db.MarkMissing(context.Background(), []int64{l.ids["Get Lucky|Daft Punk"]}, time.Now()); err != nil {
		t.Fatal(err)
	}
	if res, _ := l.resolve("play get lucky"); res.Match {
		t.Errorf("play get lucky = %+v, want no match: the file is missing", res)
	}
	res, _ := l.resolve("play daft punk")
	if !slices.Equal(titlesOf(res.Tracks), []string{"Instant Crush"}) {
		t.Errorf("play daft punk plays %q, want only the track that is there", titlesOf(res.Tracks))
	}
}

func TestOtherUsersPlaylistsAreNeverResolved(t *testing.T) {
	l := fixtureLib(t)
	got, _, err := l.resolver.Resolve(context.Background(), l.other.ID, "play my zumba playlist")
	if err != nil || !got.Match || got.Name != "Zumba" {
		t.Errorf("bob asking for his own playlist = %+v, %v", got, err)
	}
	got, _, err = l.resolver.Resolve(context.Background(), l.other.ID, "play my gym playlist")
	if err != nil || got.Match {
		t.Errorf("bob asking for alice's playlist = %+v, %v, want no match", got, err)
	}
}

func TestLongArtistListsAreCapped(t *testing.T) {
	l := newLib(t)
	for i := range 130 {
		l.add(song{fmt.Sprintf("Track %03d", i), "Prolific Band", "Everything"})
	}
	res, _ := l.resolve("play prolific band")
	if res.Action != PlayArtist || len(res.Tracks) != MaxTracks || res.Total != 130 {
		t.Errorf("got %d tracks of %d (action %q), want %d of 130", len(res.Tracks), res.Total, res.Action, MaxTracks)
	}
}

// Names are data written by whoever tagged the files. They are returned as they
// are, and what was said is never echoed back.
func TestResultNeverEchoesWhatWasSaid(t *testing.T) {
	l := fixtureLib(t)
	res, _ := l.resolve("play get lucky <script>alert(1)</script>")
	if strings.Contains(fmt.Sprint(res), "script") {
		t.Errorf("the result echoes the text: %+v", res)
	}
}

func TestTraceTimesEachStage(t *testing.T) {
	l := fixtureLib(t)

	res, trace := l.resolve("play get lucky")
	if !res.Confident || trace.Stage != StageIndex {
		t.Errorf("an exact name should be settled by the search index: stage %q, %+v", trace.Stage, res)
	}
	if trace.Total <= 0 || trace.Index <= 0 || trace.Scan != 0 {
		t.Errorf("timings = %+v, want a total and an index time and no scan", trace)
	}

	res, trace = l.resolve("play moonbay vaa")
	if !res.Confident || trace.Stage != StageScan {
		t.Errorf("a spelling by sound needs the scan: stage %q, %+v", trace.Stage, res)
	}
	if trace.Scan <= 0 || trace.Total < trace.Scan {
		t.Errorf("timings = %+v, want a scan time inside the total", trace)
	}
	if trace.Intent != "play" || trace.Candidates == 0 || trace.Confidence != res.Confidence {
		t.Errorf("trace = %+v", trace)
	}

	_, trace = l.resolve("tell me a joke")
	if trace.Stage != StageNone || trace.Outcome != "no match" || trace.Reason != "not a command" {
		t.Errorf("trace for a request that is not a command = %+v", trace)
	}
}

// The names are read once, however many fuzzy lookups follow, until the library
// changes.
func TestNameSnapshotIsKeptUntilTheLibraryChanges(t *testing.T) {
	l := fixtureLib(t)
	l.resolve("play moonbay vaa")
	l.resolve("play mumbai vaa")
	l.resolve("play bohemian rapsody")
	if n := l.store.snapshotReads(); n != 1 {
		t.Fatalf("the names were read %d times for 3 lookups, want once", n)
	}
	l.add(song{"Munbe Vaa Remix", "DJ Someone", "Remixes"})
	l.resolve("play moonbay vaa")
	if n := l.store.snapshotReads(); n != 2 {
		t.Errorf("the names were read %d times after a track was added, want 2", n)
	}
	res, _ := l.resolve("play mumbai vaa remix")
	if res.Name != "Munbe Vaa Remix" {
		t.Errorf("the new track is not found: %+v", res)
	}
}

// Matching adds almost no delay: a big library still resolves in a few tens of
// milliseconds, and the first lookup that needs the names reads them once.
func TestResolveStaysFastOnABigLibrary(t *testing.T) {
	if testing.Short() {
		t.Skip("builds a library of 20,000 tracks")
	}
	// Writing a track is several times slower under the race detector, so it
	// gets a smaller library and a longer budget; the plain run is the real check.
	size, budget := 20000, 300*time.Millisecond
	if raceEnabled {
		size, budget = 1500, 3*time.Second
	}
	l := newLib(t)
	words := strings.Fields("river night fire gold silent echo paper ocean wild heart glass shadow summer winter iron velvet storm morning city dream blue red black white lost found broken golden crazy sweet little big young old")
	var batch []db.NewTrack
	for i := range size {
		w := func(k int) string { return words[(i*7+k*13+i/37)%len(words)] }
		artist := strings.ToUpper(w(3)[:1]) + w(3)[1:] + " " + strings.ToUpper(w(4)[:1]) + w(4)[1:]
		batch = append(batch, db.NewTrack{Track: models.Track{
			Title: fmt.Sprintf("%s %s %s %d", w(0), w(1), w(2), i), Artist: artist, Album: fmt.Sprintf("%s %s", w(5), w(6)),
			Path: fmt.Sprintf("/music/%05d.mp3", i), Duration: 200,
		}})
	}
	if _, err := l.db.UpsertTracks(context.Background(), batch, time.Now()); err != nil {
		t.Fatal(err)
	}
	l.add(song{"Munbe Vaa", "A. R. Rahman", "Sillunu Oru Kaadhal"})

	_, first := l.resolve("play moonbay vaa") // reads the names once
	t.Logf("first fuzzy lookup: %+v", first)
	for _, say := range []string{"play munbe vaa", "play moonbay vaa", "play silent echo gold", "play bohemian rapsody", "play zzzz qqqq"} {
		_, trace := l.resolve(say)
		t.Logf("%-26s stage=%-5s candidates=%-6d total=%v", say, trace.Stage, trace.Candidates, trace.Total)
		if trace.Total > budget {
			t.Errorf("%q took %v on %d tracks, want under %v", say, trace.Total, size, budget)
		}
	}
}

// A title that ends in "next" is played, not queued after what is playing; a
// plain "play X next" is still a play next.
func TestTitleEndingInNextIsPlayed(t *testing.T) {
	l := newLib(t).add(
		song{"thank u, next", "Ariana Grande", "thank u, next"},
		song{"What's Next", "Drake", "Scary Hours"},
		song{"Who's Next", "Nas", "Who's Next"},
		song{"Get Lucky", "Daft Punk", "RAM"},
	)
	for _, tc := range []struct{ say, title string }{
		{"play thank u next", "thank u, next"},
		{"play whats next", "What's Next"},
		{"play who's next", "Who's Next"},
	} {
		res, trace := l.resolve(tc.say)
		if !res.Match || res.Action != PlaySong || res.Mode != "replace" || !slices.Equal(titlesOf(res.Tracks), []string{tc.title}) {
			t.Errorf("%q = %+v, want %q played now", tc.say, res, tc.title)
		}
		if trace.Intent != IntentPlay.String() {
			t.Errorf("%q: trace intent = %q, want %q", tc.say, trace.Intent, IntentPlay.String())
		}
	}
	if res, _ := l.resolve("play get lucky next"); !res.Match || res.Action != PlayNext || res.Mode != "next" {
		t.Errorf("play get lucky next = %+v, want a play next", res)
	}
}

// "put this on repeat" is not an add to a playlist called "repeat", even when
// a playlist is called "On Repeat".
func TestOnRepeatIsNotAPlaylist(t *testing.T) {
	l := newLib(t).add(song{"Get Lucky", "Daft Punk", "RAM"})
	l.playlist(l.user, "On Repeat", "Get Lucky|Daft Punk")
	for _, say := range []string{"put this on repeat", "put it on shuffle", "put this on loop"} {
		if res, _ := l.resolve(say); res.Match && res.Action == AddToPlaylist {
			t.Errorf("%q = %+v, want no add to a playlist", say, res)
		}
	}
}
