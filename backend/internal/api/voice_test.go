package api

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
	"github.com/AshiqIqbal1/Tempo/backend/internal/voice"
)

const resolvePath = "/api/v1/voice/resolve"

// useVoice switches the voice resolver on in the environment's router.
func (e *testEnv) useVoice() {
	e.t.Helper()
	e.opts.Voice = voice.NewResolver(voice.NewStoreLibrary(e.store))
	e.handler = NewRouter(e.opts)
}

func (e *testEnv) resolve(text string, headers ...string) (voice.Result, int) {
	e.t.Helper()
	body, _ := json.Marshal(map[string]string{"text": text})
	rec := e.postJSON(resolvePath, string(body), headers...)
	var res voice.Result
	if rec.Code == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
			e.t.Fatalf("reply is not a result: %q: %v", rec.Body.String(), err)
		}
	}
	return res, rec.Code
}

func TestVoiceResolveAnswersAPhrase(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	id := e.addTrack(models.Track{Title: "Get Lucky", Artist: "Daft Punk", Album: "Random Access Memories", Year: 2013, Duration: 248})
	e.addTrack(models.Track{Title: "Instant Crush", Artist: "Daft Punk", Album: "Random Access Memories"})

	rec := e.postJSON(resolvePath, `{"text":"Play get lucky."}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body %q", rec.Code, rec.Body.String())
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store: what a person said is not for a cache", cc)
	}
	var raw map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"match", "action", "confident", "confidence", "runner_up", "name", "subtitle", "mode", "tracks", "total"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("the reply has no %q: %v", field, raw)
		}
	}
	var res voice.Result
	if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
		t.Fatal(err)
	}
	want := voice.Card{ID: id, Title: "Get Lucky", Artist: "Daft Punk", Album: "Random Access Memories", Year: 2013, Seconds: 248}
	if !res.Match || res.Action != voice.PlaySong || !res.Confident || res.Confidence != 100 || res.RunnerUp != 0 ||
		res.Name != "Get Lucky" || res.Subtitle != "Daft Punk" || res.Mode != "replace" ||
		len(res.Tracks) != 1 || res.Tracks[0] != want || res.Total != 1 {
		t.Errorf("result = %+v, want a confident play of %+v", res, want)
	}

	// A spelling by sound still finds it.
	res, _ = e.resolve("play get luckee")
	if !res.Match || res.Name != "Get Lucky" {
		t.Errorf("play get luckee = %+v", res)
	}
}

// resolveSpoken asks the way voice mode does: with "voice":true.
func (e *testEnv) resolveSpoken(text string) (voice.Result, int) {
	e.t.Helper()
	body, _ := json.Marshal(map[string]any{"text": text, "voice": true})
	rec := e.postJSON(resolvePath, string(body))
	var res voice.Result
	if rec.Code == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
			e.t.Fatalf("reply is not a result: %q: %v", rec.Body.String(), err)
		}
	}
	return res, rec.Code
}

// A title said alone is a request to play it in voice mode, and only there. The
// typed chat sends no "voice", or false, and is read as before.
func TestVoiceResolveBareTitleIsForVoiceModeOnly(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	id := e.addTrack(models.Track{Title: "Aye Mr. Minor!", Artist: "Asha Rao", Album: "Moonlit Reels", Year: 2020, Duration: 200})
	e.addTrack(models.Track{Title: "Thank You", Artist: "Dido", Album: "No Angel"})

	res, code := e.resolveSpoken("hey mister minor")
	if code != http.StatusOK || !res.Match || res.Action != voice.PlaySong || !res.Confident || res.Name != "Aye Mr. Minor!" ||
		len(res.Tracks) != 1 || res.Tracks[0].ID != id {
		t.Errorf(`{"voice":true} "hey mister minor" = %d %+v, want a confident play of the song`, code, res)
	}

	for name, body := range map[string]string{
		"no voice field": `{"text":"hey mister minor"}`,
		"voice false":    `{"text":"hey mister minor","voice":false}`,
		"voice null":     `{"text":"hey mister minor","voice":null}`,
	} {
		rec := e.postJSON(resolvePath, body)
		var got voice.Result
		if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &got) != nil || got.Match {
			t.Errorf("%s: %s = %d %s, want 200 and no match, as before", name, body, rec.Code, rec.Body.String())
		}
	}
	if res, _ := e.resolve("hey mister minor"); res.Match {
		t.Errorf("typed chat played %q for a title with no play word", res.Name)
	}

	// With its own play word a sentence reads the same in both.
	typed, _ := e.resolve("play hey mister minor")
	spoken, _ := e.resolveSpoken("play hey mister minor")
	if !typed.Match || typed.Name != spoken.Name || typed.Confidence != spoken.Confidence {
		t.Errorf("typed %+v, spoken %+v, want the same", typed, spoken)
	}

	// Everyday words are never a song, even with a song of that name.
	for _, say := range []string{"thank you", "never mind", "goodbye", "hello"} {
		if res, _ := e.resolveSpoken(say); res.Match {
			t.Errorf("voice mode %q played %q", say, res.Name)
		}
	}
	if res, _ := e.resolveSpoken("play thank you"); !res.Match || res.Name != "Thank You" {
		t.Errorf("voice mode play thank you = %+v, want the song", res)
	}
}

func TestVoiceResolveWithNoMatchIsStillA200(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	e.addTrack(models.Track{Title: "Get Lucky", Artist: "Daft Punk"})
	for _, say := range []string{"tell me a joke", "play despacito", "play something relaxing", "pause"} {
		res, code := e.resolve(say)
		if code != http.StatusOK || res.Match || res.Action != "" || res.Confidence != 0 || res.Tracks != nil {
			t.Errorf("%q = %d %+v, want 200 and no match", say, code, res)
		}
	}
	rec := e.postJSON(resolvePath, `{"text":"tell me a joke"}`)
	if got := strings.TrimSpace(rec.Body.String()); got != `{"match":false,"confident":false,"confidence":0,"runner_up":0}` {
		t.Errorf("no-match body = %s", got)
	}
}

func TestVoiceResolveNeedsASession(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	assertError(t, e.postJSON(resolvePath, `{"text":"play get lucky"}`, anonymous...), http.StatusUnauthorized, "unauthorized")
	assertError(t, e.postJSON(resolvePath, `{"text":"play get lucky"}`, bearer("not-a-token")...), http.StatusUnauthorized, "session_expired")
}

func TestVoiceResolveChecksTheRequest(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	tests := []struct {
		name string
		body string
	}{
		{"not json", `play get lucky`},
		{"no text", `{}`},
		{"empty text", `{"text":""}`},
		{"blank text", `{"text":"   \n "}`},
		{"text is not a string", `{"text":7}`},
		{"unknown field", `{"text":"play get lucky","user_id":2}`},
		{"voice is not a bool", `{"text":"play get lucky","voice":"yes"}`},
		{"voice is a number", `{"text":"play get lucky","voice":1}`},
		{"a NUL", `{"text":"play get\u0000 lucky"}`},
		{"too long", `{"text":"` + strings.Repeat("play ", 100) + `"}`},
		{"two documents", `{"text":"play get lucky"}{"text":"x"}`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			assertError(t, e.postJSON(resolvePath, tc.body), http.StatusBadRequest, "bad_request")
		})
	}
	big := strings.NewReader(`{"text":"` + strings.Repeat("a", 100<<10) + `"}`)
	rec := e.do(http.MethodPost, resolvePath, big, "Content-Type", "application/json")
	assertError(t, rec, http.StatusRequestEntityTooLarge, "payload_too_large")
}

func TestVoiceResolveIsOffUntilTheServerHasIt(t *testing.T) {
	e := newEnv(t) // no resolver
	assertError(t, e.postJSON(resolvePath, `{"text":"play get lucky"}`), http.StatusServiceUnavailable, "voice_unavailable")
}

// It does not need the assistant: no provider, no key, nothing leaves the server.
func TestVoiceResolveWorksWithTheAssistantOff(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	if e.opts.Assistant != nil {
		t.Fatal("the test needs the assistant off")
	}
	e.addTrack(models.Track{Title: "Get Lucky", Artist: "Daft Punk"})
	if res, code := e.resolve("play get lucky"); code != http.StatusOK || !res.Match {
		t.Errorf("= %d %+v", code, res)
	}
}

// A person only ever hears their own playlists, and the shared ones.
func TestVoiceResolveNeverUsesAnotherUsersPlaylist(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	id := e.addTrack(models.Track{Title: "Get Lucky", Artist: "Daft Punk"})
	e.addPlaylist("Private Mix", id) // the admin's
	_, bobToken := e.newAccount("bob", "bob-password-1", models.RoleUser)

	if res, _ := e.resolve("play my private mix playlist"); !res.Match || res.Action != voice.PlayPlaylist || res.Name != "Private Mix" {
		t.Errorf("the owner asking = %+v", res)
	}
	if res, _ := e.resolve("play my private mix playlist", bearer(bobToken)...); res.Match {
		t.Errorf("another user asking = %+v, want no match", res)
	}
	if res, _ := e.resolve("add this to private mix", bearer(bobToken)...); res.Match {
		t.Errorf("another user adding to it = %+v, want no match", res)
	}
}

// The timing log says how long it took and what it decided, and never what was
// said or what the library holds.
func TestVoiceResolveLogsTimingsNotWords(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	e.addTrack(models.Track{Title: "Zanzibar Sunrise", Artist: "Quokka Orchestra"})

	e.resolve("play zanzibar sunrise")
	e.resolve("play zanzibar sunrize")
	e.resolve("tell me a quokka joke")

	var lines []map[string]any
	for _, entry := range e.logs.entries(t) {
		if entry["msg"] == "voice resolve" {
			lines = append(lines, entry)
		}
	}
	if len(lines) != 3 {
		t.Fatalf("%d voice resolve log lines, want 3:\n%s", len(lines), e.logs.String())
	}
	first := lines[0]
	for _, key := range []string{"request_id", "intent", "kind", "stage", "outcome", "action", "confident", "confidence", "runner_up",
		"candidates", "voice", "parse_ms", "index_ms", "scan_ms", "build_ms", "total_ms"} {
		if _, ok := first[key]; !ok {
			t.Errorf("the log line has no %q: %v", key, first)
		}
	}
	if first["outcome"] != "match" || first["action"] != "play_song" || first["stage"] != "index" || first["confident"] != true {
		t.Errorf("first line = %v", first)
	}
	if total, _ := first["total_ms"].(float64); total <= 0 {
		t.Errorf("total_ms = %v, want a time", first["total_ms"])
	}
	if lines[1]["stage"] != "scan" {
		t.Errorf("a misspelling should have needed the scan: %v", lines[1])
	}
	if lines[2]["outcome"] != "no match" || lines[2]["reason"] != "not a command" {
		t.Errorf("third line = %v", lines[2])
	}
	for _, secret := range []string{"zanzibar", "sunrise", "sunrize", "quokka", "orchestra", "joke"} {
		if strings.Contains(strings.ToLower(e.logs.String()), secret) {
			t.Errorf("the log holds %q:\n%s", secret, e.logs.String())
		}
	}
}

// A single and its song are one thing, so a title on both is played at once
// (this was a tie that left every such song unsure). Two songs that are as near
// as each other come back as a question: the action is choose_song and the
// tracks are the songs to pick from, with how the pick is to join the queue.
func TestVoiceResolveAsksWhichSong(t *testing.T) {
	e := newEnv(t)
	e.useVoice()
	nethu := e.addTrack(models.Track{Title: `Nethu (From "Jagame Thandhiram")`, Artist: "Santhosh Narayanan/Dhanush", Album: `Nethu (From "Jagame Thandhiram")`, Duration: 200})
	e.addTrack(models.Track{Title: "Nethu Adicha Sarakku", Artist: "Ratty Adhiththan/Sathyan Ilanko", Album: "Nethu Adicha Sarakku", Duration: 200})
	first := e.addTrack(models.Track{Title: "Netru Aval Irundhaal", Artist: "A.R. Rahman/Chinmayi/Vijay Prakash", Album: "Maryan (Original Motion Picture Soundtrack)", Duration: 200})
	second := e.addTrack(models.Track{Title: "Netru Illatha Maatram", Artist: "A.R. Rahman/Sujatha", Album: "Pudhiya Mugam (Original Motion Picture Soundtrack)", Duration: 200})

	res, code := e.resolve("play nethu")
	if code != http.StatusOK || !res.Match || res.Action != voice.PlaySong || !res.Confident || len(res.Tracks) != 1 || res.Tracks[0].ID != nethu {
		t.Errorf("play nethu = %d %+v, want the song played at once", code, res)
	}
	if res, _ := e.resolveSpoken("netu"); !res.Match || res.Action != voice.PlaySong || !res.Confident || res.Tracks[0].ID != nethu {
		t.Errorf(`{"voice":true} "netu" = %+v, want the song played at once`, res)
	}

	res, code = e.resolve("play netru next")
	if code != http.StatusOK || !res.Match || res.Action != voice.ChooseSong || res.Confident || res.Mode != "next" {
		t.Fatalf("play netru next = %d %+v, want a question with mode next", code, res)
	}
	ids := map[int64]bool{}
	for _, c := range res.Tracks {
		ids[c.ID] = true
	}
	if len(res.Tracks) < 2 || len(res.Tracks) > voice.MaxChoices || !ids[first] || !ids[second] || res.Total != len(res.Tracks) {
		t.Errorf("choices = %+v, want two or three songs, with both Netru songs, and total %d", res.Tracks, len(res.Tracks))
	}
}
