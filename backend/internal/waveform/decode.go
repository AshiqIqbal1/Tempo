package waveform

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"os/exec"
	"strconv"
	"time"
)

// decodeTimeout bounds one decode. A two-hour audiobook decodes to 8 kHz mono
// in a few seconds, so this only stops a stuck ffmpeg.
const decodeTimeout = 5 * time.Minute

// stderrLimit is how much of ffmpeg's error output is kept for the log.
const stderrLimit = 300

// ffmpegDecoder decodes with the ffmpeg binary at path. Arguments go through
// exec without a shell, and the input is named with the file: prefix so a
// file name that starts with a dash is never read as an option.
func ffmpegDecoder(path string) DecodeFunc {
	return func(ctx context.Context, file string) ([]byte, error) {
		ctx, cancel := context.WithTimeout(ctx, decodeTimeout)
		defer cancel()
		cmd := exec.CommandContext(ctx, path,
			"-v", "error", "-nostdin",
			"-i", "file:"+file,
			"-map", "0:a:0", "-vn",
			"-ac", "1", "-ar", strconv.Itoa(sampleRate),
			"-f", "s16le", "-")
		cmd.WaitDelay = time.Second
		var stderr bytes.Buffer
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
			return nil, fmt.Errorf("ffmpeg: %w: %s", err, tailOf(stderr.Bytes()))
		}
		if perr != nil {
			return nil, perr
		}
		return peaks, nil
	}
}

func tailOf(b []byte) []byte {
	if len(b) > stderrLimit {
		return b[len(b)-stderrLimit:]
	}
	return b
}
