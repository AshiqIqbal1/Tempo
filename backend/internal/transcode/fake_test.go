package transcode

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

// The test binary doubles as a fake ffmpeg and ffprobe. Tests point
// Config.FFmpegPath and Config.FFprobePath at os.Args[0]; the child process
// sees fakeEnv and behaves as described by a JSON sidecar next to the source
// file ("<source>.fake"). This exercises the real exec, pipe, kill and file
// handling code paths without needing ffmpeg installed.
const fakeEnv = "TEMPO_TRANSCODE_FAKE_FFMPEG"

func TestMain(m *testing.M) {
	if os.Getenv(fakeEnv) == "1" {
		os.Exit(fakeMain(os.Args[1:]))
	}
	// Under -race every fake child would otherwise sleep 1 s at exit
	// (the race runtime's atexit_sleep_ms default).
	gorace := strings.TrimSpace(os.Getenv("GORACE") + " atexit_sleep_ms=0")
	for k, v := range map[string]string{fakeEnv: "1", "GORACE": gorace} {
		if err := os.Setenv(k, v); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
	}
	os.Exit(m.Run())
}

// fakeSpec controls one fake source file.
type fakeSpec struct {
	// Probe is the raw ffprobe JSON to print. Empty means a 10 s stereo FLAC.
	Probe string `json:"probe,omitempty"`
	// Packets are the audio packets ffprobe lists, in order. ProbeFail makes
	// that listing fail.
	Packets   []fakePackets `json:"packets,omitempty"`
	ProbeFail bool          `json:"probe_fail,omitempty"`
	// ProbeDelayMS delays the packet listing.
	ProbeDelayMS int `json:"probe_delay_ms,omitempty"`
	// Bytes is the total transcoded output size.
	Bytes int `json:"bytes"`
	// Chunk is the write size; DelayMS sleeps between chunks.
	Chunk   int `json:"chunk"`
	DelayMS int `json:"delay_ms"`
	// FailAfter makes the fake exit 1 after writing this many bytes (-1: never).
	FailAfter int `json:"fail_after"`
	// Gate makes the fake wait, after GateAfter bytes, until this file exists.
	Gate      string `json:"gate,omitempty"`
	GateAfter int    `json:"gate_after"`
}

// fakePackets is a run of Count audio packets of the same size and duration.
type fakePackets struct {
	Count   int     `json:"count"`
	Seconds float64 `json:"seconds"`
	Size    int     `json:"size"`
}

func defaultFakeSpec() fakeSpec {
	return fakeSpec{Bytes: 64 << 10, Chunk: 4 << 10, FailAfter: -1}
}

const defaultFakeProbe = `{"streams":[{"codec_name":"flac","channels":2}],"format":{"duration":"10.000000","bit_rate":"900000"}}`

// fakeOutput is the deterministic byte stream the fake ffmpeg writes.
func fakeOutput(n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte((i*7 + 3) % 251)
	}
	return b
}

func fakeMain(args []string) int {
	if len(args) > 0 && args[len(args)-1] == "encoder=libopus" {
		fmt.Println("Encoder libopus [libopus Opus]:")
		return 0
	}
	probe := containsArg(args, "-show_entries")
	var input string
	if probe {
		input = args[len(args)-1]
	} else {
		for i := 0; i+1 < len(args); i++ {
			if args[i] == "-i" {
				input = args[i+1]
			}
		}
	}
	path, ok := strings.CutPrefix(input, "file:")
	if !ok {
		fmt.Fprintf(os.Stderr, "fake: input %q lacks the file: prefix\n", input)
		return 2
	}
	if _, err := os.Stat(path); err != nil {
		fmt.Fprintf(os.Stderr, "fake: %v\n", err)
		return 1
	}
	spec := defaultFakeSpec()
	if raw, err := os.ReadFile(path + ".fake"); err == nil {
		if err := json.Unmarshal(raw, &spec); err != nil {
			fmt.Fprintf(os.Stderr, "fake: bad spec: %v\n", err)
			return 2
		}
	}
	if probe {
		appendLine(path+".probes", strings.Join(args, " "))
	}
	if probe && containsArg(args, "packet=size,duration_time") {
		return fakePacketProbe(args, spec)
	}
	if probe {
		if spec.Probe == "" {
			spec.Probe = defaultFakeProbe
		}
		fmt.Println(spec.Probe)
		return 0
	}

	appendLine(path+".runs", strconv.Itoa(os.Getpid()))
	if raw, err := json.Marshal(args); err == nil {
		_ = os.WriteFile(path+".args", raw, 0o644)
	}

	out := fakeOutput(spec.Bytes)
	chunk := max(spec.Chunk, 1)
	gated := spec.Gate == ""
	for off := 0; off < len(out); {
		if spec.FailAfter >= 0 && off >= spec.FailAfter {
			fmt.Fprintln(os.Stderr, "fake: simulated encoder failure")
			return 1
		}
		if !gated && off >= spec.GateAfter {
			for {
				if _, err := os.Stat(spec.Gate); err == nil {
					break
				}
				time.Sleep(2 * time.Millisecond)
			}
			gated = true
		}
		end := min(off+chunk, len(out))
		if spec.FailAfter >= 0 {
			end = min(end, max(spec.FailAfter, off+1))
		}
		if !gated {
			end = min(end, max(spec.GateAfter, off+1))
		}
		if _, err := os.Stdout.Write(out[off:end]); err != nil {
			return 1
		}
		off = end
		if spec.DelayMS > 0 {
			time.Sleep(time.Duration(spec.DelayMS) * time.Millisecond)
		}
	}
	if spec.FailAfter >= 0 && len(out) >= spec.FailAfter {
		fmt.Fprintln(os.Stderr, "fake: simulated encoder failure")
		return 1
	}
	return 0
}

func containsArg(args []string, want string) bool {
	for _, a := range args {
		if a == want {
			return true
		}
	}
	return false
}

func appendLine(path, line string) {
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.WriteString(line + "\n")
}

// fakePacketProbe prints packets as "ffprobe -of default=nw=1" does, honoring
// "-read_intervals %+N" by stopping at the first packet that starts at or
// after N seconds.
func fakePacketProbe(args []string, spec fakeSpec) int {
	time.Sleep(time.Duration(spec.ProbeDelayMS) * time.Millisecond)
	if spec.ProbeFail {
		fmt.Fprintln(os.Stderr, "fake: simulated ffprobe failure")
		return 1
	}
	limit := -1.0
	for i := 0; i+1 < len(args); i++ {
		if args[i] == "-read_intervals" {
			v, ok := strings.CutPrefix(args[i+1], "%+")
			n, err := strconv.ParseFloat(v, 64)
			if !ok || err != nil {
				fmt.Fprintf(os.Stderr, "fake: unsupported interval %q\n", args[i+1])
				return 2
			}
			limit = n
		}
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	pts := 0.0
	for _, run := range spec.Packets {
		for range run.Count {
			if limit >= 0 && pts >= limit {
				return 0
			}
			fmt.Fprintf(w, "duration_time=%f\nsize=%d\n", run.Seconds, run.Size)
			pts += run.Seconds
		}
	}
	return 0
}
