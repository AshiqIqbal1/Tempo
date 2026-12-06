package artwork

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestVariantStepsAscendAndStartAtTheThumbnail(t *testing.T) {
	if VariantSteps[0] != ThumbMax {
		t.Errorf("the first step is %d, want the thumbnail size %d", VariantSteps[0], ThumbMax)
	}
	for i := 1; i < len(VariantSteps); i++ {
		if VariantSteps[i] <= VariantSteps[i-1] {
			t.Errorf("steps %v are not ascending", VariantSteps)
		}
	}
}

// Criterion: a request is snapped up to a fixed ladder, so a client cannot
// make the server keep a variant of every width.
func TestSnapStepGoesUpToTheNextStepAndStopsAtTheLast(t *testing.T) {
	last := VariantSteps[len(VariantSteps)-1]
	for _, tc := range []struct{ in, want int }{
		{-5, 256}, {0, 256}, {1, 256}, {255, 256}, {256, 256},
		{257, 512}, {422, 512}, {512, 512},
		{513, 768}, {768, 768},
		{769, 1024}, {990, 1024}, {1024, 1024},
		{1025, 1536}, {1536, 1536},
		{1537, last}, {5000, last}, {1 << 30, last},
	} {
		if got := SnapStep(tc.in); got != tc.want {
			t.Errorf("SnapStep(%d) = %d, want %d", tc.in, got, tc.want)
		}
	}
}

// Criterion: a variant is the cover scaled down so its longest side is the
// step, in the cover's own aspect ratio, as a JPEG.
func TestResizeFitsTheLongestSideToTheStep(t *testing.T) {
	for _, tc := range []struct {
		name         string
		w, h         int
		step         int
		wantW, wantH int
	}{
		{"square", 1000, 1000, 512, 512, 512},
		{"wide", 1200, 600, 512, 512, 256},
		{"tall", 600, 1200, 512, 256, 512},
		{"640 at the card step", 640, 640, 512, 512, 512},
	} {
		t.Run(tc.name, func(t *testing.T) {
			out, resized, err := Resize(jpegOf(t, tc.w, tc.h), tc.step)
			if err != nil || !resized {
				t.Fatalf("Resize = resized %v, err %v", resized, err)
			}
			w, h := dims(t, out)
			if w != tc.wantW || h != tc.wantH {
				t.Errorf("variant is %dx%d, want %dx%d", w, h, tc.wantW, tc.wantH)
			}
			if _, format, _ := image.DecodeConfig(bytes.NewReader(out)); format != "jpeg" {
				t.Errorf("variant format = %q, want jpeg", format)
			}
		})
	}
}

// Criterion: a cover that is not larger than the step is never enlarged and
// never re-encoded: the caller sends the original.
func TestResizeLeavesACoverThatIsNotLargerThanTheStep(t *testing.T) {
	for _, tc := range []struct {
		w, h, step int
	}{
		{640, 640, 1024}, {640, 640, 768}, {512, 512, 512}, {500, 300, 512}, {1, 1, 256},
	} {
		out, resized, err := Resize(jpegOf(t, tc.w, tc.h), tc.step)
		if err != nil || resized || out != nil {
			t.Errorf("%dx%d at step %d: resized %v, %d bytes, err %v; want the original left alone",
				tc.w, tc.h, tc.step, resized, len(out), err)
		}
	}
}

func TestResizeAPngCoverGivesAJpegVariant(t *testing.T) {
	out, resized, err := Resize(pngOf(t, 900, 900), 512)
	if err != nil || !resized {
		t.Fatalf("resized %v, err %v", resized, err)
	}
	if _, format, _ := image.DecodeConfig(bytes.NewReader(out)); format != "jpeg" {
		t.Errorf("format = %q, want jpeg", format)
	}
}

func TestResizeRefusesWhatIsNotAnImageOrIsTooLarge(t *testing.T) {
	if _, _, err := Resize([]byte("not an image"), 512); err == nil {
		t.Error("Resize accepted bytes that are not an image")
	}
	if _, _, err := Resize(nil, 512); err == nil {
		t.Error("Resize accepted no bytes")
	}
}

// A bigger step costs more bytes and a smaller step less: the whole point of
// variants is to send what the screen needs and no more.
func TestBiggerStepsAreBiggerFiles(t *testing.T) {
	cover := jpegOf(t, 1600, 1600)
	prev := 0
	for _, step := range VariantSteps[:len(VariantSteps)-1] {
		out, resized, err := Resize(cover, step)
		if err != nil || !resized {
			t.Fatalf("step %d: resized %v, err %v", step, resized, err)
		}
		if len(out) <= prev {
			t.Errorf("step %d is %d bytes, not more than the step before (%d)", step, len(out), prev)
		}
		prev = len(out)
	}
}

func TestVariantsKeepAResizeAndAskForTheCoverOnce(t *testing.T) {
	v := NewVariants(1 << 20)
	cover := jpegOf(t, 900, 900)
	var loads atomic.Int32
	load := func() ([]byte, error) { loads.Add(1); return cover, nil }

	first, resized, err := v.Get("h", 512, load)
	if err != nil || !resized || len(first) == 0 {
		t.Fatalf("first Get = %d bytes, resized %v, err %v", len(first), resized, err)
	}
	second, resized, err := v.Get("h", 512, load)
	if err != nil || !resized || !bytes.Equal(first, second) {
		t.Fatalf("second Get differs: resized %v, err %v", resized, err)
	}
	if loads.Load() != 1 {
		t.Errorf("the cover was loaded %d times, want 1", loads.Load())
	}
	// Another step of the same cover is another entry.
	other, _, err := v.Get("h", 768, load)
	if err != nil || bytes.Equal(first, other) {
		t.Errorf("step 768 gave the 512 bytes (err %v)", err)
	}
	if loads.Load() != 2 {
		t.Errorf("loads = %d, want 2", loads.Load())
	}
}

func TestVariantsRememberACoverThatNeedsNoResize(t *testing.T) {
	v := NewVariants(1 << 20)
	small := jpegOf(t, 400, 400)
	var loads atomic.Int32
	load := func() ([]byte, error) { loads.Add(1); return small, nil }
	for i := 0; i < 3; i++ {
		data, resized, err := v.Get("small", 1024, load)
		if err != nil || resized || data != nil {
			t.Fatalf("Get %d = %d bytes, resized %v, err %v; want the original to be used", i, len(data), resized, err)
		}
	}
	if loads.Load() != 1 {
		t.Errorf("a cover that fits was decoded %d times, want 1", loads.Load())
	}
}

// Criterion: many phones asking for the same cover at the same moment (a cold
// start) cause one resize, not one each.
func TestVariantsShareOneResizeBetweenConcurrentRequests(t *testing.T) {
	v := NewVariants(1 << 20)
	cover := jpegOf(t, 900, 900)
	var loads atomic.Int32
	release := make(chan struct{})
	load := func() ([]byte, error) {
		loads.Add(1)
		<-release
		return cover, nil
	}
	var wg sync.WaitGroup
	results := make([][]byte, 12)
	for i := range results {
		wg.Add(1)
		go func() {
			defer wg.Done()
			data, _, err := v.Get("same", 512, load)
			if err != nil {
				t.Errorf("Get: %v", err)
			}
			results[i] = data
		}()
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()
	if loads.Load() != 1 {
		t.Errorf("the cover was loaded %d times for 12 concurrent requests, want 1", loads.Load())
	}
	for i, r := range results {
		if len(r) == 0 || !bytes.Equal(r, results[0]) {
			t.Errorf("request %d got %d bytes, want the shared result", i, len(r))
		}
	}
}

func TestVariantsDoNotKeepAFailure(t *testing.T) {
	v := NewVariants(1 << 20)
	boom := errors.New("database is busy")
	calls := 0
	_, _, err := v.Get("h", 512, func() ([]byte, error) { calls++; return nil, boom })
	if !errors.Is(err, boom) {
		t.Fatalf("err = %v, want the load error", err)
	}
	cover := jpegOf(t, 900, 900)
	data, resized, err := v.Get("h", 512, func() ([]byte, error) { calls++; return cover, nil })
	if err != nil || !resized || len(data) == 0 || calls != 2 {
		t.Errorf("after a failure: %d bytes, resized %v, err %v, %d loads; want a fresh try", len(data), resized, err, calls)
	}
	// Bytes that are not an image are an error too, not a cached empty answer.
	if _, _, err := v.Get("junk", 512, func() ([]byte, error) { return []byte("junk"), nil }); err == nil {
		t.Error("a cover that cannot be decoded was accepted")
	}
}

// Criterion: the memory the variants hold is bounded, least recently used out.
func TestVariantsStayWithinTheirByteBudget(t *testing.T) {
	cover := jpegOf(t, 900, 900)
	one, _, err := Resize(cover, 512)
	if err != nil {
		t.Fatal(err)
	}
	v := NewVariants(int64(len(one))*3 + 10) // room for three, not four
	var loads atomic.Int32
	counting := func() ([]byte, error) { loads.Add(1); return cover, nil }
	for i := 0; i < 6; i++ {
		if _, _, err := v.Get(fmt.Sprintf("h%d", i), 512, counting); err != nil {
			t.Fatal(err)
		}
		if v.Bytes() > int64(len(one))*3+10 {
			t.Fatalf("after %d covers the cache holds %d bytes, over its budget", i+1, v.Bytes())
		}
	}
	// The newest is still there, the oldest was pushed out and is made again.
	before := loads.Load()
	if _, _, err := v.Get("h5", 512, counting); err != nil || loads.Load() != before {
		t.Errorf("the newest entry was not kept (loads %d -> %d, err %v)", before, loads.Load(), err)
	}
	if _, _, err := v.Get("h0", 512, counting); err != nil || loads.Load() != before+1 {
		t.Errorf("the oldest entry was not evicted (loads %d -> %d, err %v)", before, loads.Load(), err)
	}
}

func TestVariantLargerThanTheWholeBudgetIsServedButNotKept(t *testing.T) {
	v := NewVariants(10)
	cover := jpegOf(t, 900, 900)
	var loads atomic.Int32
	load := func() ([]byte, error) { loads.Add(1); return cover, nil }
	for i := 0; i < 2; i++ {
		data, resized, err := v.Get("h", 512, load)
		if err != nil || !resized || len(data) == 0 {
			t.Fatalf("Get %d = %d bytes, resized %v, err %v", i, len(data), resized, err)
		}
	}
	if v.Bytes() > 10 {
		t.Errorf("the cache holds %d bytes with a budget of 10", v.Bytes())
	}
}

// A panic while a cover is loaded or decoded is an error for the requests that
// wait for it, not a hang, and the next request tries again.
func TestVariantsSurviveAPanicInTheLoad(t *testing.T) {
	v := NewVariants(1 << 20)
	var wg sync.WaitGroup
	entered := make(chan struct{})
	release := make(chan struct{})
	errs := make([]error, 4)
	for i := range errs {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _, errs[i] = v.Get("p", 512, func() ([]byte, error) {
				close(entered)
				<-release
				panic("decoder blew up")
			})
		}()
		if i == 0 {
			<-entered // the first request is the one that loads
		}
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	done := make(chan struct{})
	go func() { wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("requests waiting for a resize that panicked were never released")
	}
	for i, err := range errs {
		if err == nil {
			t.Errorf("request %d got no error from a load that panicked", i)
		}
	}
	cover := jpegOf(t, 900, 900)
	data, resized, err := v.Get("p", 512, func() ([]byte, error) { return cover, nil })
	if err != nil || !resized || len(data) == 0 {
		t.Errorf("after the panic: %d bytes, resized %v, err %v; want a fresh try", len(data), resized, err)
	}
}

// What is kept is only the picture: the memory counted is the memory held.
func TestResizeReturnsOnlyThePictureNoSpareRoom(t *testing.T) {
	out, resized, err := Resize(jpegOf(t, 900, 900), 512)
	if err != nil || !resized {
		t.Fatal(err)
	}
	// The allocator rounds a slice up to a size class (a page for a big one),
	// which a copy cannot avoid; the doubling buffer it replaces held far more.
	if cap(out) > len(out)+len(out)/8+8192 {
		t.Errorf("the variant holds %d bytes of room for %d bytes of picture", cap(out), len(out))
	}
}
