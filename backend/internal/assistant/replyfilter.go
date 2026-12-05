package assistant

import "strings"

// toolsUsedMarker begins the log line that earlier versions of this assistant
// wrote into their own messages and that models copy into their replies.
const toolsUsedMarker = "(tools used"

// replyFilter passes the model's reply through line by line and drops every
// line that starts with "(tools used" (ignoring case and leading blanks). It
// holds back a line only while its start could still turn out to be that
// marker, so ordinary text streams without delay.
type replyFilter struct {
	emit    func(string)
	held    strings.Builder // the start of the current line, not yet passed on
	state   lineState
	dropped bool
	sent    strings.Builder
}

type lineState int

const (
	lineUndecided lineState = iota
	linePassing
	lineDropping
)

func newReplyFilter(emit func(string)) *replyFilter { return &replyFilter{emit: emit} }

// Write filters one piece of the reply. It calls emit at most once, with the
// text that may be passed on.
func (f *replyFilter) Write(chunk string) {
	var out strings.Builder
	for _, r := range chunk {
		f.push(r, &out)
	}
	f.flushTo(&out)
}

// Flush passes on a held line that turned out not to be a log line.
func (f *replyFilter) Flush() {
	var out strings.Builder
	if f.state == lineUndecided && f.held.Len() > 0 {
		out.WriteString(f.held.String())
		f.held.Reset()
	}
	f.flushTo(&out)
}

// Dropped reports whether a log line was removed.
func (f *replyFilter) Dropped() bool { return f.dropped }

// Text is everything that was passed on.
func (f *replyFilter) Text() string { return f.sent.String() }

func (f *replyFilter) flushTo(out *strings.Builder) {
	if out.Len() == 0 {
		return
	}
	f.sent.WriteString(out.String())
	f.emit(out.String())
}

func (f *replyFilter) push(r rune, out *strings.Builder) {
	if r == '\n' {
		switch f.state {
		case lineDropping:
			// the whole line, including its break, is removed
		case linePassing:
			out.WriteRune('\n')
		default:
			out.WriteString(f.held.String())
			out.WriteRune('\n')
		}
		f.held.Reset()
		f.state = lineUndecided
		return
	}
	switch f.state {
	case linePassing:
		out.WriteRune(r)
	case lineDropping:
	default:
		f.held.WriteRune(r)
		trimmed := strings.ToLower(strings.TrimLeft(f.held.String(), " \t"))
		switch {
		case trimmed == "":
			// only blanks so far: wait for the first character that counts
		case len(trimmed) >= len(toolsUsedMarker):
			if strings.HasPrefix(trimmed, toolsUsedMarker) {
				f.state, f.dropped = lineDropping, true
				f.held.Reset()
			} else {
				f.pass(out)
			}
		case strings.HasPrefix(toolsUsedMarker, trimmed):
			// might still become the marker
		default:
			f.pass(out)
		}
	}
}

func (f *replyFilter) pass(out *strings.Builder) {
	out.WriteString(f.held.String())
	f.held.Reset()
	f.state = linePassing
}
