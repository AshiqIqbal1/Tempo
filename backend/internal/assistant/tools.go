package assistant

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"math"
	"slices"
	"sort"
	"strings"
)

// The assistant has eight tools. None takes a URL, a path or a user, and none
// deletes, scans or reads files. Their definitions and their argument checks
// come from the same table, so what the model is told and what the server
// accepts cannot drift apart.

type argKind int

const (
	kString argKind = iota
	kInt
	kNumber
	kBool
	kIDs
)

type argSpec struct {
	name     string
	kind     argKind
	desc     string
	enum     []string
	required bool
}

type toolSpec struct {
	name string
	desc string
	args []argSpec
	// status is the line the app shows while the tool runs.
	status string
}

const (
	maxSearchRows = 25
	maxPlayIDs    = 100
	maxCallsEach  = 8   // tool calls the model may make in one step
	cellRunes     = 120 // the most characters of a title, an artist, an album or a facet value
	genreRunes    = 60
	maxAlbumRows  = 100
)

var (
	sortValues   = []string{"relevance", "year_asc", "year_desc", "title", "random"}
	periodValues = []string{"week", "month", "year", "all"}
	byValues     = []string{"tracks", "artists", "recent"}
	modeValues   = []string{"replace", "next", "append"}
	actionValues = []string{"pause", "resume", "next", "previous", "stop", "seek", "volume_up", "volume_down", "set_volume", "shuffle_on", "shuffle_off", "repeat_off", "repeat_all", "repeat_one"}
)

func toolSpecs(caps Capabilities) []toolSpec {
	search := []argSpec{
		{name: "query", kind: kString, desc: "Free text matched against title, artist and album (all words must match)."},
		{name: "artist", kind: kString, desc: "Artist name, partial match."},
		{name: "album", kind: kString, desc: "Album title, partial match."},
	}
	if caps.Genre {
		search = append(search, argSpec{name: "genre", kind: kString,
			desc: "Genre tag, partial case-insensitive match. Use list_facets with kind genre for the exact tag names."})
	}
	search = append(search,
		argSpec{name: "year_min", kind: kInt, desc: "Earliest release year."},
		argSpec{name: "year_max", kind: kInt, desc: "Latest release year."},
		argSpec{name: "sort", kind: kString, enum: sortValues, desc: "Sort order. Default relevance."},
		argSpec{name: "limit", kind: kInt, desc: "Rows to return, default 20, maximum 25."},
	)
	kinds := []string{"artist", "decade"}
	if caps.Genre {
		kinds = append([]string{"genre"}, kinds...)
	}
	return []toolSpec{
		{name: "search_library", status: "Searching your library", args: search,
			desc: "Search the user's music library. All filters are optional and combine with AND. Returns at most 25 rows plus the total number of matches."},
		{name: "get_album", status: "Opening the album",
			desc: "List the tracks of one album in track order. Give album_id (from a search row) or the album title.",
			args: []argSpec{
				{name: "album_id", kind: kInt, desc: "Album id from a search row."},
				{name: "title", kind: kString, desc: "Album title, partial match."},
				{name: "artist", kind: kString, desc: "Artist, to tell apart albums with the same title."},
			}},
		{name: "list_facets", status: "Checking what is in your library",
			desc: "List the values that exist in the library for a field, with counts, so exact names can be used in filters.",
			args: []argSpec{
				{name: "kind", kind: kString, enum: kinds, required: true, desc: "Which field."},
				{name: "limit", kind: kInt, desc: "Most values to return, default 30."},
			}},
		{name: "get_listening_history", status: "Looking at your listening history",
			desc: "The current user's listening history: most played tracks or artists, or recent plays. It may be empty when plays are not recorded.",
			args: []argSpec{
				{name: "period", kind: kString, enum: periodValues, required: true, desc: "Time window."},
				{name: "by", kind: kString, enum: byValues, required: true, desc: "What to rank."},
				{name: "limit", kind: kInt, desc: "Rows, default 10, maximum 25."},
			}},
		{name: "get_now_playing", status: "Checking what is playing",
			desc: "The current track, the player's state and the upcoming queue."},
		{name: "play", status: "Starting playback",
			desc: "Start playback on the user's phone with track ids that earlier tool calls in this conversation returned. At least 1 and at most 100 ids.",
			args: []argSpec{
				{name: "track_ids", kind: kIDs, required: true, desc: "Track ids in the order to play."},
				{name: "mode", kind: kString, enum: modeValues, desc: "replace (default) starts these now; next puts them after the current track; append adds them to the end of the queue."},
				{name: "shuffle", kind: kBool, desc: "Turn shuffle on for this queue."},
			}},
		{name: "control_playback", status: "Controlling playback",
			desc: "Control the player: pause, resume, next, previous, stop, seek (value is seconds), volume_up, volume_down, set_volume (value 0 to 100), shuffle_on, shuffle_off, repeat_off, repeat_all, repeat_one.",
			args: []argSpec{
				{name: "action", kind: kString, enum: actionValues, required: true, desc: "The control action."},
				{name: "value", kind: kNumber, desc: "Seconds for seek, 0 to 100 for set_volume. Not used by other actions."},
			}},
		{name: "propose_playlist", status: "Drafting a playlist",
			desc: "Draft a playlist for the user to review. Nothing is saved: the user taps Save on a card. Use track ids that tools returned.",
			args: []argSpec{
				{name: "name", kind: kString, required: true, desc: "Playlist name."},
				{name: "track_ids", kind: kIDs, required: true, desc: "Track ids in order, at most 100."},
				{name: "description", kind: kString, desc: "A one-line description."},
			}},
	}
}

// ToolDefs describes the tools to the model. The library's capabilities decide
// which arguments are offered: genre only exists when the library has genres.
func ToolDefs(caps Capabilities) []ToolDef {
	specs := toolSpecs(caps)
	defs := make([]ToolDef, 0, len(specs))
	for _, s := range specs {
		props := map[string]any{}
		var required []string
		for _, a := range s.args {
			p := map[string]any{"description": a.desc}
			switch a.kind {
			case kString:
				p["type"] = "string"
				if a.enum != nil {
					p["enum"] = a.enum
				}
			case kInt:
				p["type"] = "integer"
			case kNumber:
				p["type"] = "number"
			case kBool:
				p["type"] = "boolean"
			case kIDs:
				p["type"] = "array"
				p["items"] = map[string]any{"type": "integer"}
			}
			props[a.name] = p
			if a.required {
				required = append(required, a.name)
			}
		}
		params := map[string]any{"type": "object", "properties": props, "additionalProperties": false}
		if required != nil {
			params["required"] = required
		}
		defs = append(defs, ToolDef{Name: s.name, Description: s.desc, Parameters: params})
	}
	return defs
}

// toolArgs are the arguments of a call after they passed the checks.
type toolArgs map[string]any

func (a toolArgs) str(name string) string { s, _ := a[name].(string); return s }
func (a toolArgs) integer(name string) int {
	n, _ := a[name].(int)
	return n
}
func (a toolArgs) number(name string) (float64, bool) { f, ok := a[name].(float64); return f, ok }
func (a toolArgs) flag(name string) bool              { b, _ := a[name].(bool); return b }
func (a toolArgs) ids(name string) []int64            { v, _ := a[name].([]int64); return v }

// parseArgs checks the JSON arguments of a call against the tool's table. It
// rejects anything the model was not told about, and says what is allowed so
// that the model can correct the call.
func parseArgs(spec toolSpec, raw string) (toolArgs, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		raw = "{}"
	}
	if len(raw) > 32<<10 {
		return nil, fmt.Errorf("the arguments are too long")
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &fields); err != nil || fields == nil {
		return nil, fmt.Errorf("the arguments must be a JSON object")
	}

	known := map[string]argSpec{}
	var allowed []string
	for _, a := range spec.args {
		known[a.name] = a
		allowed = append(allowed, a.name)
	}
	sort.Strings(allowed)
	var unknown []string
	for k := range fields {
		if _, ok := known[k]; !ok {
			unknown = append(unknown, fmt.Sprintf("%q", Field(k, 40)))
		}
	}
	if len(unknown) > 0 {
		sort.Strings(unknown)
		list := "none"
		if len(allowed) > 0 {
			list = strings.Join(allowed, ", ")
		}
		noun := "argument"
		if len(unknown) > 1 {
			noun = "arguments"
		}
		return nil, fmt.Errorf("unknown %s %s; allowed arguments: %s", noun, strings.Join(unknown, ", "), list)
	}

	out := toolArgs{}
	for _, a := range spec.args {
		rawVal, present := fields[a.name]
		if present && bytes.Equal(bytes.TrimSpace(rawVal), []byte("null")) {
			present = false
		}
		if !present {
			if a.required {
				return nil, fmt.Errorf("%s is required", a.name)
			}
			continue
		}
		v, err := parseArg(a, rawVal)
		if err != nil {
			return nil, err
		}
		if v != nil {
			out[a.name] = v
		}
	}
	return out, nil
}

func parseArg(a argSpec, raw json.RawMessage) (any, error) {
	switch a.kind {
	case kString:
		var s string
		if err := json.Unmarshal(raw, &s); err != nil {
			return nil, fmt.Errorf("%s must be a string", a.name)
		}
		s = Clean(s, 200)
		if s == "" {
			if a.required {
				return nil, fmt.Errorf("%s must not be empty", a.name)
			}
			return nil, nil
		}
		if a.enum != nil {
			s = strings.ToLower(s)
			if !slices.Contains(a.enum, s) {
				return nil, fmt.Errorf("%s must be one of: %s", a.name, strings.Join(a.enum, ", "))
			}
		}
		return s, nil
	case kInt:
		n, err := wholeNumber(raw)
		if err != nil {
			return nil, fmt.Errorf("%s must be a whole number", a.name)
		}
		return int(n), nil
	case kNumber:
		var f float64
		if err := json.Unmarshal(raw, &f); err != nil || math.IsNaN(f) || math.IsInf(f, 0) {
			return nil, fmt.Errorf("%s must be a number", a.name)
		}
		return f, nil
	case kBool:
		var b bool
		if err := json.Unmarshal(raw, &b); err != nil {
			return nil, fmt.Errorf("%s must be true or false", a.name)
		}
		return b, nil
	case kIDs:
		var list []json.RawMessage
		if err := json.Unmarshal(raw, &list); err != nil {
			return nil, fmt.Errorf("%s must be a list of whole numbers", a.name)
		}
		if len(list) > maxPlayIDs {
			return nil, fmt.Errorf("%s has %d ids but at most %d are allowed", a.name, len(list), maxPlayIDs)
		}
		ids := make([]int64, 0, len(list))
		for _, item := range list {
			n, err := wholeNumber(item)
			if err != nil || n <= 0 {
				return nil, fmt.Errorf("%s must be a list of track ids (positive whole numbers)", a.name)
			}
			ids = append(ids, n)
		}
		return ids, nil
	}
	return nil, nil
}

// wholeNumber reads a JSON number that has no fraction.
func wholeNumber(raw json.RawMessage) (int64, error) {
	var f float64
	if err := json.Unmarshal(raw, &f); err != nil {
		return 0, err
	}
	if f != math.Trunc(f) || math.Abs(f) > 1<<53 {
		return 0, fmt.Errorf("not a whole number")
	}
	return int64(f), nil
}

func specByName(caps Capabilities, name string) (toolSpec, bool) {
	for _, s := range toolSpecs(caps) {
		if s.name == name {
			return s, true
		}
	}
	return toolSpec{}, false
}

// ---- results the model reads ----

func trackRow(t Track) map[string]any {
	row := map[string]any{
		"id":       t.ID,
		"title":    Field(t.Title, cellRunes),
		"artist":   Field(t.Artist, cellRunes),
		"album":    Field(t.Album, cellRunes),
		"album_id": t.AlbumID,
	}
	if t.Year > 0 {
		row["year"] = t.Year
	}
	if t.Seconds > 0 {
		row["seconds"] = t.Seconds
	}
	if g := Field(t.Genre, genreRunes); g != "" {
		row["genre"] = g
	}
	return row
}

func trackRows(ts []Track) []map[string]any {
	rows := make([]map[string]any, 0, len(ts))
	for _, t := range ts {
		rows = append(rows, trackRow(t))
	}
	return rows
}

func trackCard(t Track) Card {
	return Card{
		ID: t.ID, Title: Clean(t.Title, cellRunes), Artist: Clean(t.Artist, cellRunes),
		Album: Clean(t.Album, cellRunes), Year: t.Year, Seconds: t.Seconds, Accent: t.Accent,
	}
}

func toolError(msg string) map[string]any { return map[string]any{"error": msg} }

// toolOutcome is what one tool call did.
type toolOutcome struct {
	body    map[string]any
	failed  bool
	action  *ActionEvent
	confirm *ConfirmEvent
	// tracks are the tracks the call returned, played or drafted.
	tracks []Track
}

func failure(msg string) toolOutcome { return toolOutcome{body: toolError(msg), failed: true} }

// toolCallRecord is what is kept of a tool call after the turn: its name, its
// checked arguments, and the ids it returned. It never holds titles, rows or
// anything else the library said.
type toolCallRecord struct {
	Tool  string         `json:"tool"`
	Args  map[string]any `json:"args,omitempty"`
	Count int            `json:"count,omitempty"`
	IDs   []int64        `json:"ids,omitempty"`
}

// nowPlaying is the app's snapshot with its track ids resolved in the library.
type nowPlaying struct {
	NowPlaying
	track *Track
	queue []Track
}

// runner executes the tool calls of one turn.
type runner struct {
	lib    LibraryQuery
	caps   Capabilities
	userID int64
	newID  func() string
	logf   func(msg string, args ...any)

	// seen holds the track ids that tools returned in this conversation. play
	// and propose_playlist accept nothing else.
	seen map[int64]bool
	now  *nowPlaying

	called  map[string]bool
	records []toolCallRecord

	// what the turn did, for the end of it
	lastRows    []Track
	lastTotal   int
	played      []Track
	playMode    string
	drafted     bool
	controls    []controlDone
	playedCount int
}

// controlDone is a control action that was sent to the app.
type controlDone struct {
	action string
	value  float64
	has    bool
}

func newRunner(lib LibraryQuery, userID int64, seen map[int64]bool, now *nowPlaying, newID func() string, logf func(string, ...any)) *runner {
	if seen == nil {
		seen = map[int64]bool{}
	}
	return &runner{lib: lib, caps: lib.Capabilities(), userID: userID, seen: seen, now: now, newID: newID, logf: logf, called: map[string]bool{}}
}

func (r *runner) noteSeen(ts []Track) {
	for _, t := range ts {
		r.seen[t.ID] = true
	}
}

func idsOf(ts []Track) []int64 {
	ids := make([]int64, 0, len(ts))
	for _, t := range ts {
		ids = append(ids, t.ID)
	}
	return ids
}

// status is the line to show while a tool runs.
func (r *runner) status(name string) string {
	if s, ok := specByName(r.caps, name); ok {
		return s.status
	}
	return "Working"
}

// run checks and executes one tool call.
func (r *runner) run(ctx context.Context, call ToolCall, index int) toolOutcome {
	if index >= maxCallsEach {
		return failure(fmt.Sprintf("too many tool calls in one step; at most %d are run", maxCallsEach))
	}
	spec, ok := specByName(r.caps, call.Name)
	if !ok {
		var names []string
		for _, s := range toolSpecs(r.caps) {
			names = append(names, s.name)
		}
		return failure(fmt.Sprintf("unknown tool %q; available tools: %s", Field(call.Name, 40), strings.Join(names, ", ")))
	}
	args, err := parseArgs(spec, call.Arguments)
	if err != nil {
		return failure(err.Error())
	}
	key := call.Name + canonical(args)
	if call.Name != "control_playback" && r.called[key] {
		return failure("this exact call was already made in this turn; use the earlier result")
	}

	var out toolOutcome
	switch call.Name {
	case "search_library":
		out = r.search(ctx, args)
	case "get_album":
		out = r.album(ctx, args)
	case "list_facets":
		out = r.facets(ctx, args)
	case "get_listening_history":
		out = r.history(ctx, args)
	case "get_now_playing":
		out = r.nowPlaying()
	case "play":
		out = r.play(ctx, args)
	case "control_playback":
		out = r.control(args)
	case "propose_playlist":
		out = r.propose(ctx, args)
	}
	if !out.failed {
		r.called[key] = true
		r.record(call.Name, args, out)
	}
	return out
}

// canonical writes args in a fixed order, so the same call written twice is
// recognised as a repeat.
func canonical(a toolArgs) string {
	b, _ := json.Marshal(map[string]any(a))
	return string(b)
}

// libraryFailed tells the model the library failed. The error itself is not
// logged: it may carry what was searched for.
func (r *runner) libraryFailed(tool string) toolOutcome {
	r.logf("assistant library call failed", "tool", tool)
	return failure("the library could not answer that right now")
}

func (r *runner) search(ctx context.Context, a toolArgs) toolOutcome {
	p := SearchParams{
		Query: a.str("query"), Artist: a.str("artist"), Album: a.str("album"), Genre: a.str("genre"),
		YearMin: a.integer("year_min"), YearMax: a.integer("year_max"), Sort: a.str("sort"), Limit: a.integer("limit"),
	}
	if p.YearMin > 0 && p.YearMax > 0 && p.YearMin > p.YearMax {
		return failure("year_min must not be greater than year_max")
	}
	if p.Sort == "" {
		p.Sort = "relevance"
	}
	switch {
	case p.Limit <= 0:
		p.Limit = 20
	case p.Limit > maxSearchRows:
		p.Limit = maxSearchRows
	}
	res, err := r.lib.Search(ctx, p)
	if err != nil {
		return r.libraryFailed("search_library")
	}
	r.noteSeen(res.Tracks)
	r.lastRows, r.lastTotal = res.Tracks, res.Total
	body := map[string]any{"total_matches": res.Total, "returned": len(res.Tracks), "rows": trackRows(res.Tracks)}
	if res.Total == 0 {
		body["note"] = "Nothing in the library matches. Relax a filter or check names with list_facets."
	}
	return toolOutcome{body: body, tracks: res.Tracks}
}

func (r *runner) album(ctx context.Context, a toolArgs) toolOutcome {
	p := AlbumParams{AlbumID: int64(a.integer("album_id")), Title: a.str("title"), Artist: a.str("artist")}
	if p.AlbumID <= 0 && p.Title == "" {
		return failure("give album_id (from a search row) or title")
	}
	res, err := r.lib.Album(ctx, p)
	if err != nil {
		return r.libraryFailed("get_album")
	}
	switch {
	case res.Album != nil:
		tracks := res.Tracks
		if len(tracks) > maxAlbumRows {
			tracks = tracks[:maxAlbumRows]
		}
		r.noteSeen(tracks)
		r.lastRows, r.lastTotal = tracks, len(res.Tracks)
		body := albumRow(*res.Album)
		body["album"] = body["title"]
		delete(body, "title")
		body["rows"] = trackRows(tracks)
		return toolOutcome{body: body, tracks: tracks}
	case len(res.Candidates) > 0:
		var cands []map[string]any
		for _, c := range res.Candidates[:min(len(res.Candidates), 10)] {
			cands = append(cands, albumRow(c))
		}
		return toolOutcome{body: map[string]any{
			"candidates": cands,
			"note":       "Several albums match. Ask the user which one, or call get_album again with an album_id.",
		}}
	}
	return toolOutcome{body: map[string]any{"rows": []any{}, "note": "No album matches."}}
}

func albumRow(a AlbumRef) map[string]any {
	row := map[string]any{"album_id": a.ID, "title": Field(a.Title, cellRunes), "artist": Field(a.Artist, cellRunes), "track_count": a.TrackCount}
	if a.Year > 0 {
		row["year"] = a.Year
	}
	return row
}

func (r *runner) facets(ctx context.Context, a toolArgs) toolOutcome {
	limit := a.integer("limit")
	switch {
	case limit <= 0:
		limit = 30
	case limit > 50:
		limit = 50
	}
	kind := a.str("kind")
	fs, err := r.lib.Facets(ctx, kind, limit)
	if err != nil {
		return r.libraryFailed("list_facets")
	}
	values := make([]map[string]any, 0, len(fs))
	for _, f := range fs {
		values = append(values, map[string]any{"name": Field(f.Name, cellRunes), "count": f.Count})
	}
	return toolOutcome{body: map[string]any{"kind": kind, "values": values}}
}

const noHistoryNote = "Listening history is not recorded on this server yet."

func (r *runner) history(ctx context.Context, a toolArgs) toolOutcome {
	limit := a.integer("limit")
	switch {
	case limit <= 0:
		limit = 10
	case limit > maxSearchRows:
		limit = maxSearchRows
	}
	// The user comes from the session. No argument names one.
	res, err := r.lib.History(ctx, r.userID, HistoryParams{Period: a.str("period"), By: a.str("by"), Limit: limit})
	if err != nil {
		return r.libraryFailed("get_listening_history")
	}
	if !res.Available {
		note := Field(res.Note, 200)
		if note == "" {
			note = noHistoryNote
		}
		return toolOutcome{body: map[string]any{"rows": []any{}, "note": note}}
	}
	rows := make([]map[string]any, 0, len(res.Rows))
	var tracks []Track
	for _, hr := range res.Rows {
		row := map[string]any{"plays": hr.Plays, "last_played_days_ago": hr.LastPlayedDaysAgo}
		if hr.Track != nil {
			for k, v := range trackRow(*hr.Track) {
				row[k] = v
			}
			tracks = append(tracks, *hr.Track)
		} else {
			row["artist"] = Field(firstNonEmpty(hr.Name, hr.Artist), cellRunes)
		}
		rows = append(rows, row)
	}
	r.noteSeen(tracks)
	if len(tracks) > 0 {
		r.lastRows, r.lastTotal = tracks, len(tracks)
	}
	body := map[string]any{"rows": rows}
	if len(res.Rows) == 0 {
		body["note"] = "Nothing was played in that period."
	}
	if len(res.Rows) >= 2 && closeCall(res.Rows[0].Plays, res.Rows[1].Plays) {
		body["ambiguity"] = map[string]any{
			"note": "The top two results are close in plays. If the user means one of them, ask which, or say that you are guessing.",
		}
	}
	return toolOutcome{body: body, tracks: tracks}
}

func firstNonEmpty(ss ...string) string {
	for _, s := range ss {
		if s != "" {
			return s
		}
	}
	return ""
}

// closeCall reports whether the leader is less than one and a half times the
// runner up, so a guess between them would often be wrong.
func closeCall(top, second int) bool { return top*2 <= second*3 }

func (r *runner) nowPlaying() toolOutcome {
	n := r.now
	if n == nil {
		return toolOutcome{body: map[string]any{"state": "unknown", "note": "The app did not say what the player is doing."}}
	}
	body := map[string]any{"state": n.State}
	if n.track != nil {
		body["track"] = trackRow(*n.track)
		body["position_seconds"] = int(n.PositionSeconds)
	}
	if n.Repeat != "" {
		body["repeat"] = n.Repeat
	}
	body["shuffle"] = n.Shuffle
	body["volume"] = n.Volume
	if n.QueueLength > 0 {
		body["queue_length"] = n.QueueLength
	}
	body["up_next"] = trackRows(n.queue)
	return toolOutcome{body: body}
}

// unseen returns the ids that no tool returned in this conversation.
func (r *runner) unseen(ids []int64) []int64 {
	var bad []int64
	for _, id := range ids {
		if !r.seen[id] {
			bad = append(bad, id)
		}
	}
	return bad
}

func notReturned(bad []int64) string {
	shown := bad
	if len(shown) > 5 {
		shown = shown[:5]
	}
	parts := make([]string, len(shown))
	for i, id := range shown {
		parts[i] = fmt.Sprint(id)
	}
	more := ""
	if len(bad) > len(shown) {
		more = fmt.Sprintf(" and %d more", len(bad)-len(shown))
	}
	return fmt.Sprintf("track id %s%s was not returned by a tool in this conversation. Find tracks with search_library, get_album or get_listening_history first, and use only the ids they return",
		strings.Join(parts, ", "), more)
}

// dedupe drops repeated ids and keeps the first occurrence of each.
func dedupe(ids []int64) []int64 {
	seen := make(map[int64]bool, len(ids))
	out := ids[:0:0]
	for _, id := range ids {
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	return out
}

// resolve returns the tracks for ids, all of them or an error message.
func (r *runner) resolve(ctx context.Context, tool string, ids []int64) ([]Track, string) {
	if len(ids) == 0 {
		return nil, "track_ids must contain at least one id"
	}
	if len(ids) > maxPlayIDs {
		return nil, fmt.Sprintf("track_ids has %d ids but at most %d are allowed", len(ids), maxPlayIDs)
	}
	if bad := r.unseen(ids); len(bad) > 0 {
		return nil, notReturned(bad)
	}
	ids = dedupe(ids)
	tracks, err := r.lib.Tracks(ctx, ids)
	if err != nil {
		r.logf("assistant library call failed", "tool", tool)
		return nil, "the library could not answer that right now"
	}
	if len(tracks) != len(ids) {
		have := map[int64]bool{}
		for _, t := range tracks {
			have[t.ID] = true
		}
		var gone []int64
		for _, id := range ids {
			if !have[id] {
				gone = append(gone, id)
			}
		}
		return nil, fmt.Sprintf("track id %d is no longer in the library; search again", gone[0])
	}
	return tracks, ""
}

func (r *runner) play(ctx context.Context, a toolArgs) toolOutcome {
	if r.playedCount > 0 {
		return failure("playback was already started in this turn; ask the user before starting something else")
	}
	tracks, msg := r.resolve(ctx, "play", a.ids("track_ids"))
	if msg != "" {
		return failure(msg)
	}
	mode := a.str("mode")
	if mode == "" {
		mode = "replace"
	}
	r.played, r.playMode, r.playedCount = tracks, mode, 1
	cards := make([]Card, len(tracks))
	for i, t := range tracks {
		cards[i] = trackCard(t)
	}
	act := &ActionEvent{
		ActionID: r.newID(), Type: "play", TrackIDs: idsOf(tracks), Tracks: cards, Mode: mode, Shuffle: a.flag("shuffle"),
	}
	return toolOutcome{
		action: act,
		tracks: tracks,
		body: map[string]any{
			"status": "started", "count": len(tracks), "mode": mode,
			"first": trackRow(tracks[0]),
			"note":  "The app has been asked to start these tracks. Say what you started, briefly.",
		},
	}
}

func (r *runner) control(a toolArgs) toolOutcome {
	action := a.str("action")
	value, hasValue := a.number("value")
	switch action {
	case "seek":
		if !hasValue || value < 0 {
			return failure("value is required for seek: the position in seconds, 0 or more")
		}
	case "set_volume":
		if !hasValue || value < 0 || value > 100 {
			return failure("value is required for set_volume: a number from 0 to 100")
		}
	default:
		if hasValue {
			return failure(fmt.Sprintf("value is not used by %s; leave it out", action))
		}
	}
	act := &ActionEvent{ActionID: r.newID(), Type: "control", Action: action}
	if hasValue {
		act.Value = &value
	}
	r.controls = append(r.controls, controlDone{action: action, value: value, has: hasValue})
	return toolOutcome{action: act, body: map[string]any{"status": "sent", "action": action,
		"note": "The app has been asked to do this."}}
}

func (r *runner) propose(ctx context.Context, a toolArgs) toolOutcome {
	name := a.str("name")
	tracks, msg := r.resolve(ctx, "propose_playlist", a.ids("track_ids"))
	if msg != "" {
		return failure(msg)
	}
	name = Field(name, 80)
	desc := Field(a.str("description"), 200)
	cards := make([]Card, len(tracks))
	for i, t := range tracks {
		cards[i] = trackCard(t)
	}
	r.drafted = true
	return toolOutcome{
		tracks:  tracks,
		confirm: &ConfirmEvent{DraftID: r.newID(), Name: name, Description: desc, TrackIDs: idsOf(tracks), Tracks: cards, Count: len(tracks)},
		body: map[string]any{
			"status": "draft_created", "name": name, "tracks": len(tracks),
			"note": "Not saved. The user must tap Save. Tell them it is a draft.",
		},
	}
}

// record keeps a short account of a call that worked.
func (r *runner) record(name string, args toolArgs, out toolOutcome) {
	rec := toolCallRecord{Tool: name}
	if len(args) > 0 {
		clean := map[string]any{}
		for k, v := range args {
			switch x := v.(type) {
			case string:
				clean[k] = Field(x, 80)
			case []int64:
				// the ids are recorded below
			default:
				clean[k] = x
			}
		}
		if b, _ := json.Marshal(clean); len(b) <= 400 && len(clean) > 0 {
			rec.Args = clean
		}
	}
	if name == "get_now_playing" {
		if r.now != nil {
			if r.now.track != nil {
				rec.IDs = append(rec.IDs, r.now.track.ID)
			}
			rec.IDs = append(rec.IDs, idsOf(r.now.queue)...)
		}
	} else {
		rec.IDs = idsOf(out.tracks)
	}
	rec.Count = len(rec.IDs)
	if len(rec.IDs) > 200 {
		rec.IDs = rec.IDs[:200]
	}
	r.records = append(r.records, rec)
}
