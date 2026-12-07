package waveform

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"time"
)

// decodeTimeout bounds one decode. A two-hour audiobook decodes to 8 kHz mono
// in a few seconds, so this only stops a stuck ffmpeg.
const decodeTimeout = 5 * time.Minute

// stderrLimit is how much of ffmpeg's error output is kept for the log.
const stderrLimit = 300

// ErrUndecodable means ffmpeg read the file and could not decode it, so trying
// again before the file changes would fail the same way.
var ErrUndecodable = errors.New("ffmpeg could not decode the file")

// ffmpegDecoder decodes with the ffmpeg binary at path. Arguments go through
// exec without a shell, and the input is named with the file: prefix so a
// file name that starts with a dash is never read as an option.
func ffmpegDecoder(path string) DecodeFunc {
	return func(ctx context.Context, file string) ([]byte, error) {
		// A file that cannot be read now may be readable later; only what
		// ffmpeg says about a file it could read is final.
		f, err := os.Open(file)
		if err != nil {
			return nil, err
		}
		f.Close()
		ctx, cancel := context.WithTimeout(ctx, decodeTimeout)
		defer cancel()
		cmd := exec.CommandContext(ctx, path,
			"-v", "error", "-nostdin",
			"-i", "file:"+file,
			"-map", "0:a:0", "-vn",
			"-ac", "1", "-ar", strconv.Itoa(sampleRate),
			"-f", "s16le", "-")
		cmd.WaitDelay = time.Second
		var stderr tailWriter
		cmd.Stderr = &stderr
		stdout, err := cmd.StdoutPipe()
		if err != nil {
			return nil, err
		}
		if err := cmd.Start(); err != nil {
			return nil, fmt.Errorf("starting ffmpeg: %w", err)
		}
		// Peaks reads to the end of stdout, which Wait requires.
		peaks, perr := Peaks(stdout)
		_, _ = io.Copy(io.Discard, stdout)
		if err := cmd.Wait(); err != nil {
			if ctx.Err() != nil {
				return nil, fmt.Errorf("ffmpeg: %w", ctx.Err())
			}
			var exit *exec.ExitError
			if errors.As(err, &exit) {
				return nil, fmt.Errorf("%w: %v: %s", ErrUndecodable, err, stderr.buf)
			}
			return nil, fmt.Errorf("ffmpeg: %w: %s", err, stderr.buf)
		}
		if perr != nil {
			return nil, perr
		}
		return peaks, nil
	}
}

// tailWriter keeps the last stderrLimit bytes written to it.
type tailWriter struct{ buf []byte }

func (t *tailWriter) Write(p []byte) (int, error) {
	t.buf = append(t.buf, p...)
	if len(t.buf) > stderrLimit {
		t.buf = append(t.buf[:0], t.buf[len(t.buf)-stderrLimit:]...)
	}
	return len(p), nil
}
