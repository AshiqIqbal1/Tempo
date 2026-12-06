// Package waveform computes the peak waveform of a track: Points values from
// 0 to MaxPeak, one per slice of the track, computed once and stored.
package waveform

import (
	"bufio"
	"errors"
	"io"
)

const (
	// Points is the number of peak values in a waveform.
	Points = 120
	// MaxPeak is the largest peak value.
	MaxPeak = 255

	// sampleRate is the rate the audio is decoded to. Peaks do not need
	// full fidelity, so a low rate keeps the decode cheap.
	sampleRate = 8000
	// windowSamples is the size of one analysis window: 100 ms.
	windowSamples = sampleRate / 10
)

// ErrNoAudio means the input held no samples at all.
var ErrNoAudio = errors.New("the file has no decodable audio")

// Peaks reduces mono 16-bit little-endian PCM at sampleRate to Points values.
// Each window of 100 ms keeps its largest absolute sample; the windows are
// then grouped into Points slices, each keeping its largest window. The
// values are scaled so that full-scale audio gives MaxPeak and silence gives
// 0. A short input still gives Points values: the windows are reused.
func Peaks(r io.Reader) ([]byte, error) {
	windows, err := windowMaxima(r)
	if err != nil {
		return nil, err
	}
	if len(windows) == 0 {
		return nil, ErrNoAudio
	}
	out := make([]byte, Points)
	n := len(windows)
	for i := range out {
		lo := i * n / Points
		hi := (i + 1) * n / Points
		if lo >= n {
			lo = n - 1
		}
		if hi <= lo {
			hi = lo + 1
		}
		var peak int
		for _, w := range windows[lo:hi] {
			peak = max(peak, w)
		}
		out[i] = scale(peak)
	}
	return out, nil
}

// windowMaxima returns the largest absolute sample of each window, in order.
// A window that is not full at the end of the input is kept.
func windowMaxima(r io.Reader) ([]int, error) {
	var (
		windows []int
		maxAbs  int
		inWin   int
		buf     [2]byte
		have    int
	)
	br := bufio.NewReaderSize(r, 64<<10)
	for {
		b, err := br.ReadByte()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		buf[have] = b
		have++
		if have < 2 {
			continue
		}
		have = 0
		s := int(int16(uint16(buf[0]) | uint16(buf[1])<<8))
		if s < 0 {
			s = -s // -32768 gives 32768, which scale clamps
		}
		maxAbs = max(maxAbs, s)
		inWin++
		if inWin == windowSamples {
			windows = append(windows, maxAbs)
			maxAbs, inWin = 0, 0
		}
	}
	if inWin > 0 {
		windows = append(windows, maxAbs)
	}
	return windows, nil
}

// scale maps an absolute sample value (0..32768) to 0..MaxPeak, rounding to
// the nearest value.
func scale(abs int) byte {
	v := (abs*MaxPeak + 1<<14) / (1 << 15)
	return byte(min(v, MaxPeak))
}
