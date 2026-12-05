package assistant

import (
	"strings"
	"testing"
)

func filterChunks(chunks ...string) (emitted []string, text string) {
	f := newReplyFilter(func(s string) { emitted = append(emitted, s) })
	for _, c := range chunks {
		f.Write(c)
	}
	f.Flush()
	return emitted, strings.Join(emitted, "")
}

// Criterion: do not write "(tools used: ...)" into assistant messages, and
// reject reply lines that start with that text.
func TestReplyFilterDropsLinesThatStartWithToolsUsed(t *testing.T) {
	tests := []struct {
		name   string
		chunks []string
		want   string
	}{
		{"clean text passes through", []string{"Playing ", "Get Lucky."}, "Playing Get Lucky."},
		{"a trailing log line", []string{"Abbey Road is from 1969.\n(tools used: get_now_playing{})"}, "Abbey Road is from 1969.\n"},
		{"log line split across chunks", []string{"Once is playing.\n(tools", " used: get_now_playing{})\nEnjoy."}, "Once is playing.\nEnjoy."},
		{"character by character", strings.Split("Hi.\n(tools used: x)\nBye.", ""), "Hi.\nBye."},
		{"case and indent do not matter", []string{"  (Tools Used: play)\nok"}, "ok"},
		{"log line first", []string{"(tools used: play(track_ids=[1]))"}, ""},
		{"a similar line is not dropped", []string{"(tools are great)\nfine"}, "(tools are great)\nfine"},
		{"parenthesis in the middle is kept", []string{"Yes (tools used for that) works."}, "Yes (tools used for that) works."},
		{"a short held line is flushed at the end", []string{"(too"}, "(too"},
		{"blank lines survive", []string{"a\n\nb"}, "a\n\nb"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			_, got := filterChunks(tc.chunks...)
			if got != tc.want {
				t.Errorf("filtered text = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestReplyFilterStreamsOrdinaryTextWithoutWaiting(t *testing.T) {
	emitted, _ := filterChunks("Playing", " your", " music.")
	if len(emitted) != 3 {
		t.Errorf("emitted %d pieces %q, want one per chunk so the reply streams", len(emitted), emitted)
	}
}

func TestReplyFilterReportsWhatItDropped(t *testing.T) {
	f := newReplyFilter(func(string) {})
	f.Write("ok\n(tools used: x)\n")
	f.Flush()
	if !f.Dropped() {
		t.Error("Dropped() = false after a log line was removed")
	}
	g := newReplyFilter(func(string) {})
	g.Write("ok")
	g.Flush()
	if g.Dropped() {
		t.Error("Dropped() = true for clean text")
	}
}
