package voice

import "testing"

// The parser turns what the phone heard into an intent and the words to look
// up. It never touches the library, so this table is the whole grammar.
func TestParseCommand(t *testing.T) {
	type want struct {
		intent   Intent
		kind     Kind
		target   string
		artist   string // the "by ..." part of "play X by Y", when the sentence has one
		playlist string
		shuffle  bool
	}
	tests := []struct {
		say  string
		want want
	}{
		// Playing by name.
		{"play munbe vaa", want{intent: IntentPlay, target: "munbe vaa"}},
		{"Play Munbe Vaa.", want{intent: IntentPlay, target: "munbe vaa"}},
		{"  PLAY   get   lucky ", want{intent: IntentPlay, target: "get lucky"}},
		{"hey tempo play get lucky", want{intent: IntentPlay, target: "get lucky"}},
		{"can you please play get lucky for me", want{intent: IntentPlay, target: "get lucky"}},
		{"i want to listen to blinding lights", want{intent: IntentPlay, target: "blinding lights"}},
		{"put on abbey road", want{intent: IntentPlay, target: "abbey road"}},
		{"play don't stop me now", want{intent: IntentPlay, target: "dont stop me now"}},
		{"play rock & roll", want{intent: IntentPlay, target: "rock and roll"}},

		// Saying what kind of thing it is.
		{"play the album abbey road", want{intent: IntentPlay, kind: KindAlbum, target: "abbey road"}},
		{"play abbey road album", want{intent: IntentPlay, kind: KindAlbum, target: "abbey road"}},
		{"play the song get lucky", want{intent: IntentPlay, kind: KindSong, target: "get lucky"}},
		{"play the track come together", want{intent: IntentPlay, kind: KindSong, target: "come together"}},
		{"play the artist daft punk", want{intent: IntentPlay, kind: KindArtist, target: "daft punk"}},
		{"play the playlist road trip", want{intent: IntentPlay, kind: KindPlaylist, target: "road trip"}},
		{"play my gym playlist", want{intent: IntentPlay, kind: KindPlaylist, target: "gym"}},
		{"play songs by daft punk", want{intent: IntentPlay, kind: KindArtist, target: "daft punk"}},
		{"play some music by queen", want{intent: IntentPlay, kind: KindArtist, target: "queen"}},
		{"play me something by radiohead", want{intent: IntentPlay, kind: KindArtist, target: "radiohead"}},
		{"play the best of the beatles", want{intent: IntentPlay, target: "the best of the beatles"}},

		// A title and an artist.
		{"play get lucky by daft punk", want{intent: IntentPlay, target: "get lucky by daft punk", artist: "daft punk"}},
		{"play the album abbey road by the beatles", want{intent: IntentPlay, kind: KindAlbum, target: "abbey road by the beatles", artist: "the beatles"}},

		// Shuffle.
		{"shuffle my chill vibes playlist", want{intent: IntentPlay, kind: KindPlaylist, target: "chill vibes", shuffle: true}},
		{"play the beatles on shuffle", want{intent: IntentPlay, target: "the beatles", shuffle: true}},

		// Queue.
		{"play get lucky next", want{intent: IntentPlayNext, target: "get lucky"}},
		{"play get lucky after this", want{intent: IntentPlayNext, target: "get lucky"}},
		{"add instant crush to the queue", want{intent: IntentQueue, target: "instant crush"}},
		{"add instant crush to my queue", want{intent: IntentQueue, target: "instant crush"}},
		{"put come together on the queue", want{intent: IntentQueue, target: "come together"}},
		{"queue up come together", want{intent: IntentQueue, target: "come together"}},
		{"queue come together", want{intent: IntentQueue, target: "come together"}},
		{"clear the queue", want{intent: IntentClearQueue}},
		{"clear queue", want{intent: IntentClearQueue}},
		{"empty my queue", want{intent: IntentClearQueue}},

		// Library actions on what is playing.
		{"what is playing", want{intent: IntentWhatIsPlaying}},
		{"what's playing", want{intent: IntentWhatIsPlaying}},
		{"what song is this", want{intent: IntentWhatIsPlaying}},
		{"what is this song", want{intent: IntentWhatIsPlaying}},
		{"what am i listening to", want{intent: IntentWhatIsPlaying}},
		{"who sings this", want{intent: IntentWhatIsPlaying}},
		{"like this song", want{intent: IntentLike}},
		{"i like this", want{intent: IntentLike}},
		{"love this song", want{intent: IntentLike}},
		{"add this to my road trip playlist", want{intent: IntentAddToPlaylist, playlist: "road trip"}},
		{"add this song to gym", want{intent: IntentAddToPlaylist, playlist: "gym"}},
		{"add this to playlist chill vibes", want{intent: IntentAddToPlaylist, playlist: "chill vibes"}},
		{"put this in my workout playlist", want{intent: IntentAddToPlaylist, playlist: "workout"}},
		{"add the current song to favourites", want{intent: IntentAddToPlaylist, playlist: "favourites"}},

		// A title that starts like a command is still a title.
		{"play like a rolling stone", want{intent: IntentPlay, target: "like a rolling stone"}},
		{"play next to me", want{intent: IntentPlay, target: "next to me"}},
		{"play stand by me", want{intent: IntentPlay, target: "stand by me", artist: "me"}},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			got := ParseCommand(tc.say)
			if got.Intent != tc.want.intent {
				t.Fatalf("intent = %v (%s), want %v", got.Intent, got.Reason, tc.want.intent)
			}
			if got.Kind != tc.want.kind || got.Target != tc.want.target || got.Artist != tc.want.artist ||
				got.Playlist != tc.want.playlist || got.Shuffle != tc.want.shuffle {
				t.Errorf("got kind=%v target=%q artist=%q playlist=%q shuffle=%v\nwant kind=%v target=%q artist=%q playlist=%q shuffle=%v",
					got.Kind, got.Target, got.Artist, got.Playlist, got.Shuffle,
					tc.want.kind, tc.want.target, tc.want.artist, tc.want.playlist, tc.want.shuffle)
			}
		})
	}
}

// Requests that are not for the resolver come back with no intent and a reason.
// Moods, similar music, history, genres and decades stay with the assistant.
func TestParseCommandLeavesTheRestToTheAssistant(t *testing.T) {
	tests := []struct {
		say    string
		reason string
	}{
		{"", "empty"},
		{"play", "no target"},
		{"play it", "no target"},
		{"play something", "no target"},
		{"play some music", "no target"},
		{"play a song", "no target"},
		{"play next song", "no target"},
		{"play something relaxing", "mood"},
		{"play some happy songs", "mood"},
		{"play sad songs", "mood"},
		{"play workout music", "mood"},
		{"play songs like get lucky", "similar"},
		{"play something similar to radiohead", "similar"},
		{"play music that sounds like coldplay", "similar"},
		{"play my most played songs", "history"},
		{"play what i listened to last week", "history"},
		{"play my recently played", "history"},
		{"play my top artists", "history"},
		{"play songs from the 90s", "decade"},
		{"play music from the nineties", "decade"},
		{"play 2000s hits", "decade"},
		{"play pop music", "genre"},
		{"play some jazz", "genre"},
		{"play some relaxing jazz", "mood"},
		{"pause", "not a command"},
		{"next song", "not a command"},
		{"volume up", "not a command"},
		{"what's the weather", "not a command"},
		{"tell me a joke", "not a command"},
		{"make me a playlist for a road trip", "not a command"},
		{"add this to the queue", "not a command"},
	}
	for _, tc := range tests {
		t.Run(tc.say, func(t *testing.T) {
			got := ParseCommand(tc.say)
			if got.Intent != IntentNone {
				t.Fatalf("intent = %v target=%q soft=%q, want none (%s)", got.Intent, got.Target, got.Soft, tc.reason)
			}
			if got.Reason != tc.reason {
				t.Errorf("reason = %q, want %q", got.Reason, tc.reason)
			}
		})
	}
}

// A genre or a mood word on its own is only a soft refusal: it may be the exact
// name of a song, an album or a playlist, so the resolver looks first and
// refuses only when nothing carries that exact name. With a quantifier
// ("some", "music", "songs") it is a request for a kind of music and always
// goes to the assistant. Naming a playlist makes it a playlist.
func TestParseCommandBareGenreWordIsSoft(t *testing.T) {
	tests := []struct {
		say    string
		target string
		soft   string
	}{
		{"play happy", "happy", "mood"},
		{"play jazz", "jazz", "genre"},
		{"play hip hop", "hip hop", "genre"},
		{"play the chill", "chill", "mood"},
		{"play workout", "workout", "mood"},
	}
	for _, tc := range tests {
		got := ParseCommand(tc.say)
		if got.Intent != IntentPlay || got.Target != tc.target || got.Soft != tc.soft {
			t.Errorf("%q = intent %v target %q soft %q, want a play of %q with a soft %s refusal",
				tc.say, got.Intent, got.Target, got.Soft, tc.target, tc.soft)
		}
	}
	for _, say := range []string{"play my workout playlist", "play the playlist chill", "play the album happy"} {
		if got := ParseCommand(say); got.Intent != IntentPlay || got.Soft != "" {
			t.Errorf("%q = intent %v soft %q, want a plain play: the kind is named", say, got.Intent, got.Soft)
		}
	}
}
