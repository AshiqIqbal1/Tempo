package waveform

import (
	"bytes"
	"context"
	"encoding/binary"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

// These tests decode real files with ffmpeg. They skip where ffmpeg is not
// installed; CI's Ubuntu runners ship it.

func requireFFmpeg(t *testing.T) string {
	t.Helper()
	path, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg is not installed; the real decode tests are skipped here")
	}
	return path
}

// writeWAV writes samples as a 16-bit mono WAV file at 8 kHz and returns its path.
func writeWAV(t *testing.T, dir, name string, samples []int16) string {
	t.Helper()
	var data bytes.Buffer
	for _, s := range samples {
		_ = binary.Write(&data, binary.LittleEndian, s)
	}
	var buf bytes.Buffer
	buf.WriteString("RIFF")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(36+data.Len()))
	buf.WriteString("WAVEfmt ")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1)) // PCM
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1)) // mono
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate*2))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(2))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(16))
	buf.WriteString("data")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(data.Len()))
	buf.Write(data.Bytes())
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, buf.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func tone(seconds float64, hz float64, amp float64) []int16 {
	out := make([]int16, int(seconds*sampleRate))
	for i := range out {
		out[i] = int16(amp * math.Sin(2*math.Pi*hz*float64(i)/sampleRate))
	}
	return out
}

func realAnalyzer(t *testing.T, store Store, ffmpeg string) *Analyzer {
	t.Helper()
	return New(context.Background(), store, ffmpeg, WithWait(60*time.Second))
}

func fileSource(t *testing.T, id int64, path string) Source {
	t.Helper()
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return Source{TrackID: id, Path: path, Size: st.Size(), ModTime: st.ModTime().UnixNano()}
}

func TestFFmpegPeaksForAWAVTrack(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	store := newMemStore()
	p := writeWAV(t, dir, "tone.wav", tone(3, 440, 20000))

	got := realAnalyzer(t, store, ffmpeg).Get(context.Background(), fileSource(t, 1, p))
	if got.Status != Ready || len(got.Peaks) != Points {
		t.Fatalf("got %+v, want ready with %d peaks", got.Status, Points)
	}
	if got.Peaks[0] == 0 {
		t.Fatal("a loud tone gave a silent first bin")
	}
}

func TestFFmpegTwoTracksGetDifferentPeaks(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	store := newMemStore()
	a := realAnalyzer(t, store, ffmpeg)
	x := writeWAV(t, dir, "x.wav", tone(2, 220, 25000))
	y := writeWAV(t, dir, "y.wav", append(tone(1, 220, 25000), tone(1, 220, 3000)...))

	px := a.Get(context.Background(), fileSource(t, 1, x))
	py := a.Get(context.Background(), fileSource(t, 2, y))
	if px.Status != Ready || py.Status != Ready {
		t.Fatalf("statuses %v and %v, want ready", px.Status, py.Status)
	}
	if bytes.Equal(px.Peaks, py.Peaks) {
		t.Fatal("two different tracks gave identical peaks")
	}
}

func TestFFmpegSilentTrackIsAllZero(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	p := writeWAV(t, dir, "silence.wav", make([]int16, 2*sampleRate))
	got := realAnalyzer(t, newMemStore(), ffmpeg).Get(context.Background(), fileSource(t, 1, p))
	if got.Status != Ready {
		t.Fatalf("silent track status = %v, want ready", got.Status)
	}
	for i, v := range got.Peaks {
		if v != 0 {
			t.Fatalf("bin %d = %d for silence", i, v)
		}
	}
}

func TestFFmpegVeryShortTrackIsReady(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	p := writeWAV(t, dir, "blip.wav", tone(0.02, 1000, 20000))
	got := realAnalyzer(t, newMemStore(), ffmpeg).Get(context.Background(), fileSource(t, 1, p))
	if got.Status != Ready || len(got.Peaks) != Points {
		t.Fatalf("very short track = %v with %d peaks, want ready", got.Status, len(got.Peaks))
	}
}

func TestFFmpegCorruptFileFailsAndIsStored(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	p := filepath.Join(dir, "garbage.mp3")
	if err := os.WriteFile(p, bytes.Repeat([]byte("not audio at all "), 500), 0o644); err != nil {
		t.Fatal(err)
	}
	store := newMemStore()
	got := realAnalyzer(t, store, ffmpeg).Get(context.Background(), fileSource(t, 1, p))
	if got.Status != Failed || got.Peaks != nil {
		t.Fatalf("corrupt file = %v, want failed with no peaks", got.Status)
	}
	if w, ok, _ := store.GetWaveform(1); !ok || w.Failure == "" {
		t.Fatalf("corrupt file not recorded as a failure: %+v ok %v", w, ok)
	}
}

func TestFFmpegUnreadableFileIsPendingAndNotStored(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	p := writeWAV(t, dir, "song.wav", tone(1, 330, 15000))
	source := fileSource(t, 1, p)
	if err := os.Remove(p); err != nil {
		t.Fatal(err)
	}
	store := newMemStore()
	if got := realAnalyzer(t, store, ffmpeg).Get(context.Background(), source); got.Status != Pending {
		t.Fatalf("unreadable file = %v, want pending", got.Status)
	}
	if store.count() != 0 {
		t.Fatal("a file that could not be read was stored as a failure")
	}
}

func TestFFmpegFileNameStartingWithDashIsAFile(t *testing.T) {
	ffmpeg := requireFFmpeg(t)
	dir := t.TempDir()
	p := writeWAV(t, dir, "-option-like.wav", tone(1, 330, 15000))
	got := realAnalyzer(t, newMemStore(), ffmpeg).Get(context.Background(), fileSource(t, 1, p))
	if got.Status != Ready {
		t.Fatalf("a file named -option-like.wav = %v, want ready", got.Status)
	}
}
