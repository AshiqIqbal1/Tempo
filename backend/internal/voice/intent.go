package voice

import (
	"regexp"
	"strings"
	"unicode"

	"github.com/AshiqIqbal1/Tempo/backend/internal/db"
)

// Intent is what the person asked for.
type Intent int

const (
	IntentNone Intent = iota
	IntentPlay
	IntentPlayNext
	IntentQueue
	IntentClearQueue
	IntentLike
	IntentAddToPlaylist
	IntentWhatIsPlaying
)

func (i Intent) String() string {
	switch i {
	case IntentPlay:
		return "play"
	case IntentPlayNext:
		return "play_next"
	case IntentQueue:
		return "queue"
	case IntentClearQueue:
		return "clear_queue"
	case IntentLike:
		return "like"
	case IntentAddToPlaylist:
		return "add_to_playlist"
	case IntentWhatIsPlaying:
		return "what_is_playing"
	}
	return "none"
}

// Kind is the kind of thing that was named, when the sentence says.
type Kind int

const (
	KindAny Kind = iota
	KindSong
	KindAlbum
	KindArtist
	KindPlaylist
)

func (k Kind) String() string {
	switch k {
	case KindSong:
		return "song"
	case KindAlbum:
		return "album"
	case KindArtist:
		return "artist"
	case KindPlaylist:
		return "playlist"
	}
	return "any"
}

// Command is a spoken sentence taken apart. Everything in it is normalized: lower
// case, without punctuation, accents or apostrophes.
type Command struct {
	Intent Intent
	Kind   Kind
	// Target is the name to look up for play, play next and queue. When the
	// sentence has a "by" in it, Target is all of it and Artist is what follows
	// the last "by": "get lucky by daft punk" or "stand by me".
	Target string
	Artist string
	// Playlist is the playlist an "add this to" names.
	Playlist string
	Shuffle  bool
	// Bare is set when the sentence has no play word and was read as a title to
	// play only because it was said in voice mode (see ParseSpoken). The resolver
	// then asks for more than it does after a play word.
	Bare bool
	// Soft is set when the target is a bare genre or mood word ("play jazz",
	// "play happy"), which is a request for a kind of music unless something
	// carries exactly that name. It is "genre" or "mood". The resolver looks
	// first and refuses only when nothing is named exactly that.
	Soft string
	// Reason says why Intent is none: "empty", "no target", "mood", "genre",
	// "similar", "history", "decade", "everyday phrase" or "not a command".
	Reason string
	// Whole is set on a "play ... next" command: the same sentence read as a
	// plain play of everything after "play", for a title that ends in "next"
	// ("play thank u next"). The resolver prefers it when it names something.
	Whole *Command
}

func none(reason string) Command { return Command{Reason: reason} }

var (
	clearQueueRe = regexp.MustCompile(`^(?:clear|empty|reset|flush) (?:the |my |this |our )?(?:up next|queue|play queue|playing queue)(?: list)?$`)

	whatIsPlayingRes = []*regexp.Regexp{
		regexp.MustCompile(`^what(?:s| is)? (?:this|that)(?: song| track| tune)?(?: called)?(?: right now| now)?$`),
		regexp.MustCompile(`^what(?: song| track| tune| music)?(?:s| is| was)? (?:playing|on)(?: right now| now)?$`),
		regexp.MustCompile(`^what(?: song| track| tune)? is (?:this|that)(?: called)?$`),
		regexp.MustCompile(`^what(?: song| track)? am i listening to(?: right now| now)?$`),
		regexp.MustCompile(`^who(?: is| sings| sung| plays)? (?:this|that)(?: song| track)?(?: by)?$`),
		regexp.MustCompile(`^who(?: is| s)? (?:singing|playing)(?: this| that)?$`),
		regexp.MustCompile(`^whats (?:the )?name of (?:this|that|the current)(?: song| track)?$`),
	}

	likeRe = regexp.MustCompile(`^(?:i )?(?:really |just )?(?:like|love|heart|favorite|favourite|enjoy) (?:this|that|it|the current|the current song|the current track)(?: song| track| one)?$`)

	// currentRef is how a sentence points at what is playing.
	currentRef = `(?:this|that|it|this song|this track|that song|that track|this one|the current song|the current track|current song|current track|the song thats playing|the song playing|whats playing|the playing song)`

	addToPlaylistRe = regexp.MustCompile(`^(?:add|put|save|stick) ` + currentRef + ` (?:to|in|into|on) (?:my |the |a )?(?:playlist )?(.+?)(?: playlist)?$`)
	currentRefRe    = regexp.MustCompile(`^` + currentRef + `$`)

	queueRes = []*regexp.Regexp{
		regexp.MustCompile(`^(?:add|put|throw|stick|queue up|queue) (.+?) (?:to|onto|on|in|into) (?:the |my |our |this )?(?:up next|queue|play queue|playing queue)$`),
		regexp.MustCompile(`^queue(?: up)? (.+)$`),
	}
	nextRes = []*regexp.Regexp{
		regexp.MustCompile(`^play (.+?) (?:next|after this|after this one|after this song|after this track|up next|right after this)$`),
		regexp.MustCompile(`^(?:add|put) (.+?) (?:next|up next|after this|after this song|after this one)$`),
	}

	playVerbs = []string{"play me", "play", "put on", "start playing", "start", "listen to", "hear", "shuffle", "stream", "turn on"}

	shuffleTailRe = regexp.MustCompile(`^(.+?) (?:on shuffle|shuffled|in shuffle mode|on random)$`)
	artistRe      = regexp.MustCompile(`^(?:some |any |a few |a bit of |a little )?(?:songs|music|tracks|tunes|something|anything|stuff|hits|more|all songs|all the songs|all music|everything) (?:by|from|of) (.+)$`)
	kindLeadRe    = regexp.MustCompile(`^(?:the |my |a |an )?(album|song|track|artist|band|singer|playlist|tune)(?: called| named| titled)? (.+)$`)
	kindTailRe    = regexp.MustCompile(`^(?:the |my )?(.+?) (playlist|album)$`)

	// What is for the assistant: music like something, what was played, a decade.
	similarRe = regexp.MustCompile(`\b(?:(?:songs?|music|something|anything|tracks?|stuff|artists?|bands?|more|tunes?) (?:like|similar to)|similar to|sounds? like|more like|same vibe|reminds? me of|in the style of|in the vein of)\b`)
	historyRe = regexp.MustCompile(`\b(?:most played|recently played|recent|recently added|last (?:week|month|year|night)|this (?:week|month|year)|top (?:songs|tracks|artists|albums|hits)|my top|on repeat|listened|listening history|play history|my history|new releases)\b`)
	decadeRe  = regexp.MustCompile(`\b(?:(?:19|20)\d0s|\d0s|fifties|sixties|seventies|eighties|nineties|noughties)\b`)

	nextOnly = map[string]bool{"next": true, "next song": true, "next track": true, "the next song": true, "the next track": true, "next one": true}
)

var (
	// Words that stand for "any music" on their own.
	quantifiers = wordSet("some any a an the my music songs song tracks track tunes tune stuff something anything playlist album artist it this that me good nice hits")
	// Words that join a request for a kind of music: "some really good rock and roll".
	connectors = wordSet("of and for to with really very kind")

	moods  = wordSet("happy sad chill chilled relaxing relaxed relax calm calming mellow upbeat energetic energizing lively party workout running study studying focus focused sleep sleepy romantic angry aggressive dark moody melancholy melancholic nostalgic cozy dreamy sexy cheerful peaceful soothing motivational motivating intense hype vibe vibes feelgood")
	genres = wordSet("rock pop jazz blues classical hip hop rap rnb r b metal punk country folk reggae electronic edm house techno trance dance disco funk soul indie alternative acoustic instrumental lofi lo fi ambient opera gospel latin kpop k bollywood carnatic ghazal sufi hindustani tamil telugu malayalam hindi punjabi arabic spanish french korean japanese chinese")

	leadFillers = []string{"hey tempo", "ok tempo", "okay tempo", "tempo", "please", "can you", "could you", "would you", "will you", "can u", "i want you to", "i want to", "i wanna", "i would like to", "id like to", "i need you to", "lets", "let us", "go ahead and"}
	// A tail is only taken off when something is left: "play thank you" is a song.
	tailFillers = []string{"please", "for me", "right now", "thanks", "thank you", "if you can"}
)

func wordSet(s string) map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(s) {
		m[w] = true
	}
	return m
}

// normalize writes a sentence in the form the grammar reads: lower case, no
// accents or apostrophes, "&" as "and", every other mark a space.
func normalize(s string) string {
	folded := strings.ReplaceAll(db.Fold(s), "&", " and ")
	return strings.Join(strings.FieldsFunc(folded, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) }), " ")
}

// stripFillers removes the polite words around a command.
func stripFillers(t string) string {
	for changed := true; changed; {
		changed = false
		for _, f := range leadFillers {
			if rest, ok := strings.CutPrefix(t, f+" "); ok {
				t, changed = rest, true
			}
		}
		for _, f := range tailFillers {
			if rest, ok := strings.CutSuffix(t, " "+f); ok && strings.Contains(rest, " ") {
				t, changed = rest, true
			}
		}
	}
	return t
}

// ParseCommand reads a sentence as typed chat sends it. It never fails: what it
// does not understand, or what is for the assistant, comes back with no intent
// and a reason. Fixed phrases make the commands that name no music; the others
// name a song, an album, an artist or a playlist, which the resolver looks up.
// A title with no play word in front of it is not a command here.
func ParseCommand(say string) Command { return parse(say, false) }

// ParseSpoken reads a sentence said in voice mode. It reads everything
// ParseCommand reads in the same way, and one thing more: a sentence that no
// command reads and that is only a name ("hey mister minor") is a request to
// play it, as if it began with "play". The resolver plays it only when it is
// sure; see BareScore. Everyday phrases ("never mind", "goodbye", "thanks") are
// never read as a name; see everydayPhrases.
func ParseSpoken(say string) Command { return parse(say, true) }

func parse(say string, spoken bool) Command {
	t := stripFillers(normalize(say))
	if t == "" {
		return none("empty")
	}
	switch {
	case clearQueueRe.MatchString(t):
		return Command{Intent: IntentClearQueue}
	case likeRe.MatchString(t):
		return Command{Intent: IntentLike}
	}
	for _, re := range whatIsPlayingRes {
		if re.MatchString(t) {
			return Command{Intent: IntentWhatIsPlaying}
		}
	}
	if m := addToPlaylistRe.FindStringSubmatch(t); m != nil {
		switch m[1] {
		case "queue", "up next", "play queue", "playing queue", "repeat", "shuffle", "loop", "random":
			return none("not a command")
		}
		return Command{Intent: IntentAddToPlaylist, Playlist: m[1]}
	}
	for _, re := range queueRes {
		if m := re.FindStringSubmatch(t); m != nil {
			if currentRefRe.MatchString(m[1]) {
				return none("not a command")
			}
			return musicCommand(IntentQueue, m[1], t)
		}
	}
	for i, re := range nextRes {
		if m := re.FindStringSubmatch(t); m != nil {
			c := musicCommand(IntentPlayNext, m[1], t)
			if i == 0 && c.Intent == IntentPlayNext {
				if w := musicCommand(IntentPlay, strings.TrimPrefix(t, "play "), t); w.Intent == IntentPlay {
					c.Whole = &w
				}
			}
			return c
		}
	}
	for _, verb := range playVerbs {
		if t == verb {
			return none("no target")
		}
		if rest, ok := strings.CutPrefix(t, verb+" "); ok {
			c := musicCommand(IntentPlay, rest, t)
			c.Shuffle = c.Shuffle || verb == "shuffle"
			return c
		}
	}
	if spoken {
		return bareCommand(t)
	}
	return none("not a command")
}

// bareCommand reads a sentence with no play word as the name of a song, an
// album, an artist or a playlist, which is all of it: it is not taken apart for
// "the album ...", "songs by ..." or "... on shuffle", and a bare name is always
// the person's own word for something they have. What a play word would leave
// to the assistant it leaves there too: music like something, the listening
// history, a decade, "this" and "it", and a bare mood or genre ("jazz",
// "happy"), which asks for a kind of music far more often than it names a song.
func bareCommand(t string) Command {
	if everyday(t) {
		return none("everyday phrase")
	}
	if reason := forAssistant(t); reason != "" {
		return none(reason)
	}
	words := strings.Fields(t)
	if nextOnly[t] || allIn(words, quantifiers) {
		return none("no target")
	}
	if reason, _ := kindOfMusic(words); reason != "" {
		return none(reason)
	}
	c := Command{Intent: IntentPlay, Target: t, Bare: true}
	if i := strings.LastIndex(t, " by "); i > 0 && i+4 < len(t) {
		c.Artist = t[i+4:]
	}
	return c
}

// forAssistant is the reason a whole sentence is for the assistant whatever else
// it says: music like something, the listening history or a decade. It is ""
// for any other sentence.
func forAssistant(whole string) string {
	switch {
	case similarRe.MatchString(whole):
		return "similar"
	case historyRe.MatchString(whole):
		return "history"
	case decadeRe.MatchString(whole):
		return "decade"
	}
	return ""
}

// musicCommand reads the part of a sentence that names music. whole is the
// whole sentence, for the words that mean something wherever they are.
func musicCommand(intent Intent, rest, whole string) Command {
	if reason := forAssistant(whole); reason != "" {
		return none(reason)
	}
	if nextOnly[rest] {
		return none("no target")
	}
	c := Command{Intent: intent}
	if m := shuffleTailRe.FindStringSubmatch(rest); m != nil {
		rest, c.Shuffle = m[1], true
	}
	switch {
	case artistRe.MatchString(rest):
		c.Kind, c.Target = KindArtist, artistRe.FindStringSubmatch(rest)[1]
	case kindLeadRe.MatchString(rest):
		m := kindLeadRe.FindStringSubmatch(rest)
		c.Kind, c.Target = kindOf(m[1]), m[2]
	case kindTailRe.MatchString(rest):
		m := kindTailRe.FindStringSubmatch(rest)
		c.Kind, c.Target = kindOf(m[2]), m[1]
	default:
		c.Target = rest
	}
	words := strings.Fields(c.Target)
	if allIn(words, quantifiers) {
		return none("no target")
	}
	if c.Kind == KindAny {
		if reason, soft := kindOfMusic(words); reason != "" {
			if !soft {
				return none(reason)
			}
			c.Soft = reason
		}
	}
	if c.Kind == KindSong || c.Kind == KindAlbum || c.Kind == KindAny {
		if i := strings.LastIndex(c.Target, " by "); i > 0 && i+4 < len(c.Target) {
			c.Artist = c.Target[i+4:]
		}
	}
	if c.Soft != "" {
		c.Target = strings.Join(trimArticles(words), " ")
	}
	return c
}

func kindOf(word string) Kind {
	switch word {
	case "album":
		return KindAlbum
	case "song", "track", "tune":
		return KindSong
	case "artist", "band", "singer":
		return KindArtist
	case "playlist":
		return KindPlaylist
	}
	return KindAny
}

func allIn(words []string, set map[string]bool) bool {
	for _, w := range words {
		if !set[w] {
			return false
		}
	}
	return true
}

func trimArticles(words []string) []string {
	for len(words) > 1 && (words[0] == "the" || words[0] == "a" || words[0] == "an" || words[0] == "my") {
		words = words[1:]
	}
	return words
}

// kindOfMusic says whether the words ask for a genre or a mood rather than for
// something by name. reason is "genre" or "mood" then, and soft says the
// request is only the bare word, which may still be a name. It returns "" for
// anything else.
func kindOfMusic(words []string) (reason string, soft bool) {
	if mood, genre, other := classify(trimArticles(words), false); !other && (mood || genre) {
		return moodOrGenre(mood), true
	}
	if mood, genre, other := classify(words, true); !other && (mood || genre) {
		return moodOrGenre(mood), false
	}
	return "", false
}

func moodOrGenre(mood bool) string {
	if mood {
		return "mood"
	}
	return "genre"
}

// classify says whether the words include a mood, a genre, or any other word.
// With loose set, "some", "music" and the like are not other words.
func classify(words []string, loose bool) (mood, genre, other bool) {
	for _, w := range words {
		switch {
		case moods[w]:
			mood = true
		case genres[w]:
			genre = true
		case loose && (quantifiers[w] || connectors[w]):
		default:
			other = true
		}
	}
	return mood, genre, other
}
