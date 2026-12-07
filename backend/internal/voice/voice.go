// Package voice turns what a person said into an action on their music,
// without a model. "play munbe vaa", "add this to my gym playlist" and "clear
// the queue" are read by a small grammar (ParseCommand), and the names in them
// are looked up in the library by sound and by spelling.
//
// The resolver does not run anything. It answers with the action, what it
// chose and how sure it is, and the app carries the action out on its player.
// What it cannot read, or does not own (a mood, music like something, a genre,
// the listening history), it answers with no match, which the app hands to the
// assistant.
//
// A sentence needs its play word, with one exception. Said in voice mode (see
// Options), a title with no play word is played when the resolver is sure which
// song it is; typed chat never gets this.
//
// When two or three songs are as near as each other, the resolver does not
// choose one for the person: it answers with ChooseSong and the songs, and the
// app asks which.
package voice

import (
	"cmp"
	"context"
	"log/slog"
	"slices"
	"strings"
	"sync"
	"time"
)

// How sure the resolver must be. They are named so they can be tuned, and a
// test pins the defaults.
const (
	// ConfidentScore is the score the best match must reach, out of 100, for the
	// resolver to be confident.
	ConfidentScore = 85
	// ConfidentMargin is how far the best match must be ahead of the best match
	// that is a different thing, in points. A song named like another song by
	// someone else is a tie, and a tie is never confident.
	ConfidentMargin = 10
	// BareScore is the lowest score a title said with no play word may have, in
	// voice mode, to be played. There is no play word to vouch for the sentence,
	// so only the same name (100, 99) or the same sound spelled differently (95)
	// is enough: a typo, or a part of a longer name, is not, and goes to the
	// assistant. It must also be confident, like any other answer.
	BareScore = 95
	// MinScore is the lowest score that still counts as a match. Between this
	// and ConfidentScore the resolver gives its best guess and says it is not
	// sure; under it there is no match and the assistant answers.
	MinScore = 65
	// MaxTracks is the most tracks one action carries, the same cap as the
	// assistant's play tool.
	MaxTracks = 100
	// MaxChoices is the most songs a question offers.
	MaxChoices = 3
)

// confident reports whether a best score and the runner-up's are enough to act
// without hedging.
func confident(top, runnerUp int) bool {
	return top >= ConfidentScore && top-runnerUp >= ConfidentMargin
}

// Action is what the app should do.
type Action string

const (
	PlaySong      Action = "play_song"
	PlayAlbum     Action = "play_album"
	PlayArtist    Action = "play_artist"
	PlayPlaylist  Action = "play_playlist"
	PlayNext      Action = "play_next"
	AddToQueue    Action = "add_to_queue"
	ClearQueue    Action = "clear_queue"
	Like          Action = "like"
	AddToPlaylist Action = "add_to_playlist"
	WhatIsPlaying Action = "what_is_playing"
	// ChooseSong is a question: the sentence may mean any of the songs in Tracks.
	ChooseSong Action = "choose_song"
)

// LikedSongs is the playlist that "like this" adds to. It is an ordinary
// playlist of the person's, which the app creates the first time.
const LikedSongs = "Liked Songs"

// Card is a track as the app plays and shows it. It has the shape of the
// assistant's cards.
type Card struct {
	ID      int64  `json:"id"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
	Album   string `json:"album"`
	Year    int    `json:"year,omitempty"`
	Seconds int    `json:"seconds,omitempty"`
	// Accent is the dominant colour of the track's cover as "#RRGGBB", left out
	// for a track whose cover has no colour or that has no cover.
	Accent string `json:"accent,omitempty"`
}

// Result is the answer to a sentence.
type Result struct {
	// Match is false when there is nothing to do: the sentence is not a command
	// for the resolver, or nothing in the library is close to what it names.
	Match  bool   `json:"match"`
	Action Action `json:"action,omitempty"`
	// Confident is true when Confidence is at least ConfidentScore and the
	// runner-up is at least ConfidentMargin behind. When it is false the app
	// still acts, and says what it chose, unless the Action is ChooseSong: then
	// two or three songs are as near as each other and the app asks which.
	Confident  bool `json:"confident"`
	Confidence int  `json:"confidence"` // 0 to 100
	RunnerUp   int  `json:"runner_up"`  // the best score of a different thing, 0 to 100
	// Name is what it chose, as the library writes it: a title, an album, an
	// artist or a playlist. Subtitle is the artist of a song or an album.
	Name     string `json:"name,omitempty"`
	Subtitle string `json:"subtitle,omitempty"`
	// Mode is how the tracks join the queue: replace, next or append.
	Mode    string `json:"mode,omitempty"`
	Shuffle bool   `json:"shuffle,omitempty"`
	// Tracks are what to play or queue, at most MaxTracks, and Total is how many
	// there are in all. For ChooseSong they are the songs to ask about, best
	// first, and Mode and Shuffle say how the one that is picked is to join the
	// queue.
	Tracks []Card `json:"tracks,omitempty"`
	Total  int    `json:"total,omitempty"`
	// PlaylistID is the playlist to play, or to add to. It is 0 for a like when
	// the person has no Liked Songs playlist yet.
	PlaylistID int64 `json:"playlist_id,omitempty"`
}

// Stages of a lookup, for the timing log.
const (
	// StageNone: the sentence needed no lookup, or was refused before one.
	StageNone = "none"
	// StageIndex: the search index found names that settled it.
	StageIndex = "index"
	// StageScan: the names were compared by sound and spelling, because the
	// index alone could not settle it.
	StageScan = "scan"
)

// Trace is how a sentence was resolved and how long each part took. It holds no
// words of the sentence or of the library, so it is safe to log.
type Trace struct {
	Intent  string // see Intent.String
	Kind    string // see Kind.String
	Stage   string
	Outcome string // "match" or "no match"
	// Reason says why there is no match, when there is not.
	Reason     string
	Action     Action
	Confident  bool
	Confidence int
	RunnerUp   int
	// Candidates is how many names were scored.
	Candidates int
	// Voice says the sentence was said in voice mode, so a bare title was tried.
	Voice bool
	// Parse, Index, Scan and Build are the time spent reading the sentence,
	// searching the index, comparing every name and fetching the tracks.
	Parse, Index, Scan, Build, Total time.Duration
}

// Attrs returns the trace as log attributes, with times in milliseconds.
func (t Trace) Attrs() []any {
	ms := func(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }
	return []any{
		slog.String("intent", t.Intent), slog.String("kind", t.Kind), slog.String("stage", t.Stage),
		slog.String("outcome", t.Outcome), slog.String("reason", t.Reason), slog.String("action", string(t.Action)),
		slog.Bool("confident", t.Confident), slog.Int("confidence", t.Confidence), slog.Int("runner_up", t.RunnerUp),
		slog.Int("candidates", t.Candidates), slog.Bool("voice", t.Voice),
		slog.Float64("parse_ms", ms(t.Parse)), slog.Float64("index_ms", ms(t.Index)),
		slog.Float64("scan_ms", ms(t.Scan)), slog.Float64("build_ms", ms(t.Build)), slog.Float64("total_ms", ms(t.Total)),
	}
}

// Resolver resolves sentences against a library. It is safe for concurrent use.
type Resolver struct {
	lib Library

	mu  sync.Mutex
	idx *index // the names of the whole library, for the scan; see indexFor
}

// NewResolver returns a resolver over a library.
func NewResolver(lib Library) *Resolver { return &Resolver{lib: lib} }

// Options say how a sentence reached the resolver.
type Options struct {
	// Spoken is set for a sentence said in voice mode. A title with no play word
	// is then played when the resolver is sure of it (see BareScore). It is left
	// unset for typed chat, which keeps reading a sentence with no play word as
	// no command.
	Spoken bool
}

// Resolve reads what userID typed and looks it up. It is ResolveWith with no
// options. A sentence the resolver does not own or cannot match is a Result with
// Match false and no error; an error is a failure of the library.
func (r *Resolver) Resolve(ctx context.Context, userID int64, say string) (Result, Trace, error) {
	return r.ResolveWith(ctx, userID, say, Options{})
}

// ResolveWith reads what userID said, as opt says it was said, and looks it up.
func (r *Resolver) ResolveWith(ctx context.Context, userID int64, say string, opt Options) (Result, Trace, error) {
	start := time.Now()
	cmd := ParseCommand(say)
	if opt.Spoken {
		cmd = ParseSpoken(say)
	}
	tr := Trace{Intent: cmd.Intent.String(), Kind: cmd.Kind.String(), Stage: StageNone, Outcome: "no match", Reason: cmd.Reason, Voice: opt.Spoken, Parse: time.Since(start)}
	res, err := r.resolve(ctx, userID, cmd, &tr)
	tr.Total = time.Since(start)
	if err != nil {
		tr.Outcome, tr.Reason = "error", "library"
		return Result{}, tr, err
	}
	if res.Match {
		tr.Outcome, tr.Reason = "match", ""
	}
	tr.Action, tr.Confident, tr.Confidence, tr.RunnerUp = res.Action, res.Confident, res.Confidence, res.RunnerUp
	return res, tr, nil
}

func (r *Resolver) resolve(ctx context.Context, userID int64, cmd Command, tr *Trace) (Result, error) {
	switch cmd.Intent {
	case IntentClearQueue:
		return Result{Match: true, Action: ClearQueue, Confident: true, Confidence: 100}, nil
	case IntentWhatIsPlaying:
		return Result{Match: true, Action: WhatIsPlaying, Confident: true, Confidence: 100}, nil
	case IntentLike:
		return r.like(ctx, userID, tr)
	case IntentAddToPlaylist:
		return r.addToPlaylist(ctx, userID, cmd, tr)
	case IntentPlay, IntentPlayNext, IntentQueue:
		res, err := r.music(ctx, userID, cmd, tr)
		if err != nil || cmd.Whole == nil {
			return res, err
		}
		wtr := *tr
		whole, err := r.music(ctx, userID, *cmd.Whole, &wtr)
		if err != nil {
			return Result{}, err
		}
		if whole.Match && (!res.Match || whole.Confidence >= 99 || whole.Confidence > res.Confidence) {
			wtr.Intent, wtr.Kind = cmd.Whole.Intent.String(), cmd.Whole.Kind.String()
			*tr = wtr
			return whole, nil
		}
		return res, nil
	}
	return Result{}, nil
}

// likedSongs finds the person's Liked Songs playlist, or returns id 0.
func (r *Resolver) likedSongs(ctx context.Context, userID int64) (int64, error) {
	lists, err := r.lib.Playlists(ctx, userID)
	if err != nil {
		return 0, err
	}
	want := newText(LikedSongs).squash
	for _, p := range lists {
		if p.Owned && newText(p.Name).squash == want {
			return p.ID, nil
		}
	}
	return 0, nil
}

func (r *Resolver) like(ctx context.Context, userID int64, tr *Trace) (Result, error) {
	start := time.Now()
	id, err := r.likedSongs(ctx, userID)
	tr.Build += time.Since(start)
	if err != nil {
		return Result{}, err
	}
	return Result{Match: true, Action: Like, Confident: true, Confidence: 100, Name: LikedSongs, PlaylistID: id}, nil
}

// likeNames are what people call the likes when they say "add this to ...".
var likeNames = map[string]bool{"favorites": true, "favourites": true, "favorite": true, "favourite": true, "liked songs": true, "liked": true, "likes": true, "liked music": true, "loved songs": true}

// addToPlaylist finds the playlist, among the person's own, that an "add this
// to" names. A shared playlist is not one of them: only an administrator may
// change it.
func (r *Resolver) addToPlaylist(ctx context.Context, userID int64, cmd Command, tr *Trace) (Result, error) {
	start := time.Now()
	lists, err := r.lib.Playlists(ctx, userID)
	tr.Index += time.Since(start)
	if err != nil {
		return Result{}, err
	}
	var owned []*entity
	for _, p := range lists {
		if p.Owned {
			owned = append(owned, playlistEntity(p))
		}
	}
	cands := scoreAll([]interp{{q: newText(cmd.Playlist)}}, owned)
	tr.Candidates = len(cands)
	top, runner := pick(cands)
	if top == nil || top.score < MinScore {
		if likeNames[strings.Join(strings.Fields(normalize(cmd.Playlist)), " ")] {
			return r.like(ctx, userID, tr)
		}
		return Result{}, nil
	}
	return Result{
		Match: true, Action: AddToPlaylist, Confident: confident(top.score, runner),
		Confidence: top.score, RunnerUp: runner, Name: top.e.name, PlaylistID: top.e.id,
	}, nil
}

// music resolves a sentence that names something to play or queue.
func (r *Resolver) music(ctx context.Context, userID int64, cmd Command, tr *Trace) (Result, error) {
	interps := cmd.interps()
	if len(interps) == 0 {
		return Result{}, nil
	}

	// The playlists are few, so they are always compared.
	var playlists []*entity
	if cmd.Kind == KindAny || cmd.Kind == KindPlaylist {
		start := time.Now()
		lists, err := r.lib.Playlists(ctx, userID)
		tr.Index += time.Since(start)
		if err != nil {
			return Result{}, err
		}
		for _, p := range lists {
			if p.Tracks > 0 {
				playlists = append(playlists, playlistEntity(p))
			}
		}
	}

	// A playlist is named among the playlists alone, which are already in hand.
	groups := [][]*entity{playlists}
	tr.Stage = StageNone
	if cmd.Kind != KindPlaylist {
		// First the search index, which is cheap and finds every name that has the
		// words in it. A name spelled differently is not found by it.
		start := time.Now()
		ix, err := r.fromIndex(ctx, interps)
		tr.Index += time.Since(start)
		if err != nil {
			return Result{}, err
		}
		tr.Stage = StageIndex
		groups = append(ix.groups(cmd.Kind), playlists)
	}
	cands := scoreAll(interps, groups...)
	tr.Candidates = len(cands)
	top, runner := pick(cands)

	// When that does not settle it, compare every name by spelling and by sound.
	// A title with no play word is settled only by a score that reaches BareScore.
	settled := top != nil && confident(top.score, runner) && (!cmd.Bare || top.score >= BareScore)
	if cmd.Kind != KindPlaylist && !settled {
		start := time.Now()
		all, err := r.indexFor(ctx)
		if err != nil {
			return Result{}, err
		}
		cands = scoreAll(interps, append(all.groups(cmd.Kind), playlists)...)
		tr.Scan += time.Since(start)
		tr.Stage = StageScan
		tr.Candidates = len(cands)
		top, runner = pick(cands)
	}
	if top == nil || top.score < MinScore {
		// Nothing is named by all the words: try the title without the "song" after it.
		tail := cmd.withoutSongTail()
		if tail == nil {
			return Result{}, nil
		}
		start := time.Now()
		all, err := r.indexFor(ctx)
		if err != nil {
			return Result{}, err
		}
		cands = scoreAll(tail, all.groups(KindSong)...)
		tr.Scan += time.Since(start)
		tr.Stage = StageScan
		tr.Candidates = len(cands)
		if top, runner = pick(cands); top == nil || top.score < MinScore {
			return Result{}, nil
		}
	}
	if cmd.Soft != "" && top.score < 100 {
		tr.Reason = cmd.Soft
		return Result{}, nil
	}
	// Two or three songs as near as each other are asked about, not chosen for
	// the person. A title said with no play word is asked about only when each
	// song is the same name or sound; anything less is left to the assistant.
	if !confident(top.score, runner) {
		floor := MinScore
		if cmd.Bare {
			floor = BareScore
		}
		if ask := closeSongs(cands, top, floor); len(ask) >= 2 {
			start := time.Now()
			res, err := r.ask(ctx, cmd, ask)
			tr.Build += time.Since(start)
			if err != nil || res.Match {
				return res, err
			}
		}
	}
	if cmd.Bare && (top.score < BareScore || !confident(top.score, runner)) {
		tr.Reason = "not sure"
		return Result{}, nil
	}

	start := time.Now()
	res, err := r.build(ctx, cmd, top.e)
	tr.Build += time.Since(start)
	if err != nil || !res.Match {
		return Result{}, err
	}
	res.Confidence, res.RunnerUp, res.Confident = top.score, runner, confident(top.score, runner)
	return res, nil
}

// closeSongs returns the songs that are as near what was said as the best one:
// within ConfidentMargin of it, at least floor, at most MaxChoices, the best
// first. It returns none when the best match is not a song, since a question
// is about songs only.
func closeSongs(cands []*cand, top *cand, floor int) []*cand {
	if top.e.kind != KindSong {
		return nil
	}
	var out []*cand
	for _, c := range cands {
		if c.e.kind == KindSong && c.score >= floor && c.score > top.score-ConfidentMargin {
			out = append(out, c)
		}
	}
	slices.SortFunc(out, func(a, b *cand) int {
		switch {
		case better(a, b):
			return -1
		case better(b, a):
			return 1
		}
		return 0
	})
	return out[:min(len(out), MaxChoices)]
}

// ask makes the songs a sentence may mean into a question. The tracks are the
// songs, best first, and the mode is how the one that is chosen is to join
// the queue. It returns no match when a song went missing and fewer than two
// are left, and the sentence is then settled as if it had not been asked.
func (r *Resolver) ask(ctx context.Context, cmd Command, songs []*cand) (Result, error) {
	ids := make([]int64, len(songs))
	for i, c := range songs {
		ids[i] = c.e.id
	}
	found, err := r.lib.Songs(ctx, ids)
	if err != nil {
		return Result{}, err
	}
	byID := make(map[int64]Card, len(found))
	for _, c := range found {
		byID[c.ID] = c
	}
	var cards []Card
	for _, id := range ids {
		if c, ok := byID[id]; ok {
			cards = append(cards, c)
		}
	}
	if len(cards) < 2 {
		return Result{}, nil
	}
	res := Result{
		Match: true, Action: ChooseSong, Confident: false,
		Confidence: songs[0].score, Mode: modeOf(cmd.Intent), Shuffle: cmd.Shuffle,
		Tracks: cards, Total: len(cards),
	}
	for _, c := range songs[1:] {
		res.RunnerUp = max(res.RunnerUp, c.score)
	}
	return res, nil
}

// modeOf is how the tracks of an intent join the queue.
func modeOf(i Intent) string {
	switch i {
	case IntentPlayNext:
		return "next"
	case IntentQueue:
		return "append"
	}
	return "replace"
}

// build makes the tracks of what was chosen into an action.
func (r *Resolver) build(ctx context.Context, cmd Command, e *entity) (Result, error) {
	var cards []Card
	var total int
	var err error
	switch e.kind {
	case KindSong:
		cards, err = r.lib.Songs(ctx, []int64{e.id})
		total = len(cards)
	case KindAlbum:
		cards, total, err = r.lib.AlbumTracks(ctx, e.album, e.rawArtist, MaxTracks)
	case KindArtist:
		cards, total, err = r.lib.ArtistTracks(ctx, e.name, MaxTracks)
	case KindPlaylist:
		cards, _, err = r.lib.PlaylistTracks(ctx, e.id, MaxTracks)
		total = e.tracks
	}
	if err != nil || len(cards) == 0 {
		return Result{}, err // a track that went missing since the names were read
	}
	res := Result{Match: true, Name: e.name, Subtitle: e.subtitle, Tracks: cards, Total: max(total, len(cards)), Shuffle: cmd.Shuffle}
	res.Mode = modeOf(cmd.Intent)
	switch cmd.Intent {
	case IntentPlayNext:
		res.Action = PlayNext
	case IntentQueue:
		res.Action = AddToQueue
	default:
		res.Action = map[Kind]Action{KindSong: PlaySong, KindAlbum: PlayAlbum, KindArtist: PlayArtist, KindPlaylist: PlayPlaylist}[e.kind]
	}
	if e.kind == KindPlaylist {
		res.PlaylistID = e.id
	}
	return res, nil
}

// fromIndex looks the words of every reading of the sentence up in the search
// index and prepares the names it finds.
func (r *Resolver) fromIndex(ctx context.Context, interps []interp) (*index, error) {
	seen := map[string]bool{}
	var rows []Row
	have := map[int64]bool{}
	for _, in := range interps {
		// The words as written: the index knows "Mr.", not the "mister" it is said as.
		words := strings.Join(in.q.plain, " ")
		if words == "" || seen[words] {
			continue
		}
		seen[words] = true
		found, err := r.lib.Matches(ctx, words)
		if err != nil {
			return nil, err
		}
		for _, row := range found {
			if !have[row.ID] {
				have[row.ID] = true
				rows = append(rows, row)
			}
		}
	}
	slices.SortFunc(rows, func(a, b Row) int { return cmp.Compare(a.ID, b.ID) })
	return buildIndex(rows), nil
}

// indexFor returns the prepared names of the whole library. They are read and
// prepared once and kept until the library changes.
func (r *Resolver) indexFor(ctx context.Context) (*index, error) {
	snap, err := r.lib.Names(ctx)
	if err != nil {
		return nil, err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.idx == nil || r.idx.version != snap.Version {
		r.idx = buildIndex(snap.Rows)
		r.idx.version = snap.Version
	}
	return r.idx, nil
}

// interps are the readings of a command's target: all of it as a name, and, at
// each "by" in it, the words before as a name and the words after as an artist.
// "stand by me" is a title and also a song called "stand" by "me"; the scores
// say which.
func (c Command) interps() []interp {
	whole := newText(c.Target)
	if whole.squash == "" {
		return nil
	}
	out := []interp{{q: whole}}
	if c.Kind == KindArtist || c.Kind == KindPlaylist {
		return out
	}

	parts := strings.Split(c.Target, " by ")
	for i := 1; i < len(parts); i++ {
		title, artist := newText(strings.Join(parts[:i], " by ")), newText(strings.Join(parts[i:], " by "))
		if title.squash != "" && artist.squash != "" {
			out = append(out, interp{q: title, artist: artist})
		}
	}
	return out
}

// songTails are the words a person may add after a title.
var songTails = []string{" song", " track", " tune"}

// withoutSongTail reads "nethu song" as the song "nethu". It is only a second
// reading, tried when the whole sentence names nothing, so a title that ends in
// "song" is still found by its whole name, and it is never used for a title
// said with no play word.
func (c Command) withoutSongTail() []interp {
	if c.Kind != KindAny || c.Bare {
		return nil
	}
	for _, tail := range songTails {
		if title, ok := strings.CutSuffix(c.Target, tail); ok {
			if t := newText(title); t.squash != "" {
				return []interp{{q: t}}
			}
		}
	}
	return nil
}

// interp is one reading of what was said: a name, and maybe an artist.
type interp struct {
	q      *text
	artist *text
}
