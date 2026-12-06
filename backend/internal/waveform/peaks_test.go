package waveform

import (
	"bytes"
	"encoding/binary"
	"errors"
	"math"
	"testing"
)

// pcm encodes samples as 16-bit little-endian mono PCM, the format ffmpeg
// writes for the analyser.
func pcm(samples []int16) []byte {
	var b bytes.Buffer
	for _, s := range samples {
		_ = binary.Write(&b, binary.LittleEndian, s)
	}
	return b.Bytes()
}

// seconds returns n seconds of samples at the analyser's rate, from f.
func seconds(n float64, f func(i int) int16) []int16 {
	out := make([]int16, int(n*sampleRate))
	for i := range out {
		out[i] = f(i)
	}
	return out
}

func constant(v int16) func(int) int16 { return func(int) int16 { return v } }

func TestPeaksReturnsPointValuesInRange(t *testing.T) {
	samples := seconds(3, func(i int) int16 {
		return int16(30000 * math.Sin(2*math.Pi*440*float64(i)/sampleRate))
	})
	got, err := Peaks(bytes.NewReader(pcm(samples)))
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != Points {
		t.Fatalf("got %d values, want %d", len(got), Points)
	}
	for i, v := range got {
		if v > MaxPeak {
			t.Fatalf("value %d = %d, above %d", i, v, MaxPeak)
		}
	}
}

func TestPeaksFullScaleIsTheMaximum(t *testing.T) {
	got, err := Peaks(bytes.NewReader(pcm(seconds(1, constant(math.MaxInt16)))))
	if err != nil {
		t.Fatal(err)
	}
	for i, v := range got {
		if v != MaxPeak {
			t.Fatalf("bin %d = %d, want %d for full-scale audio", i, v, MaxPeak)
		}
	}
}

func TestPeaksScaleIsLinear(t *testing.T) {
	got, err := Peaks(bytes.NewReader(pcm(seconds(1, constant(16384)))))
	if err != nil {
		t.Fatal(err)
	}
	if got[0] != 128 {
		t.Fatalf("half-scale bin = %d, want 128", got[0])
	}
}

func TestPeaksUsesTheAbsoluteValue(t *testing.T) {
	// A negative full-scale sample is as loud as a positive one.
	got, err := Peaks(bytes.NewReader(pcm(seconds(1, constant(math.MinInt16)))))
	if err != nil {
		t.Fatal(err)
	}
	if got[0] != MaxPeak {
		t.Fatalf("bin = %d for a negative full-scale signal, want %d", got[0], MaxPeak)
	}
}

func TestPeaksSilentTrackIsAllZero(t *testing.T) {
	got, err := Peaks(bytes.NewReader(pcm(seconds(5, constant(0)))))
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != Points {
		t.Fatalf("got %d values, want %d", len(got), Points)
	}
	for i, v := range got {
		if v != 0 {
			t.Fatalf("bin %d = %d for silence, want 0", i, v)
		}
	}
}

func TestPeaksVeryShortTrackStillGivesPoints(t *testing.T) {
	// 10 ms: less than one analysis window, so every bin shows that window.
	got, err := Peaks(bytes.NewReader(pcm(seconds(0.01, constant(16384)))))
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != Points {
		t.Fatalf("got %d values, want %d", len(got), Points)
	}
	for i, v := range got {
		if v != 128 {
			t.Fatalf("bin %d = %d, want 128", i, v)
		}
	}
}

func TestPeaksSingleSampleIsValid(t *testing.T) {
	got, err := Peaks(bytes.NewReader(pcm([]int16{math.MaxInt16})))
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != Points || got[Points-1] != MaxPeak {
		t.Fatalf("single sample gave %d values, last %d", len(got), got[len(got)-1])
	}
}

func TestPeaksEmptyAudioIsNoAudio(t *testing.T) {
	_, err := Peaks(bytes.NewReader(nil))
	if !errors.Is(err, ErrNoAudio) {
		t.Fatalf("err = %v, want ErrNoAudio", err)
	}
}

func TestPeaksFollowTheShapeOfTheTrack(t *testing.T) {
	// One second loud, one second silent: the first half of the bins is
	// loud and the second half is silent.
	samples := append(seconds(1, constant(math.MaxInt16)), seconds(1, constant(0))...)
	got, err := Peaks(bytes.NewReader(pcm(samples)))
	if err != nil {
		t.Fatal(err)
	}
	for i := range Points / 2 {
		if got[i] != MaxPeak {
			t.Fatalf("bin %d = %d, want loud", i, got[i])
		}
	}
	for i := Points / 2; i < Points; i++ {
		if got[i] != 0 {
			t.Fatalf("bin %d = %d, want silent", i, got[i])
		}
	}
}

func TestPeaksDifferForDifferentTracks(t *testing.T) {
	tone := seconds(3, func(i int) int16 {
		return int16(20000 * math.Sin(2*math.Pi*220*float64(i)/sampleRate))
	})
	ramp := seconds(3, func(i int) int16 { return int16(i % 32000) })
	a, err := Peaks(bytes.NewReader(pcm(tone)))
	if err != nil {
		t.Fatal(err)
	}
	b, err := Peaks(bytes.NewReader(pcm(ramp)))
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Equal(a, b) {
		t.Fatal("two different tracks gave the same peaks")
	}
}

func TestPeaksIgnoresAnOddTrailingByte(t *testing.T) {
	data := append(pcm(seconds(1, constant(16384))), 0x7f)
	got, err := Peaks(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	if got[0] != 128 {
		t.Fatalf("bin = %d, want 128", got[0])
	}
}
