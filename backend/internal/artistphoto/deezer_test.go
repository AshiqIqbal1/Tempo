package artistphoto

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

// roundTripFunc is a fake network: the tests never open a socket.
type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func reply(status int, body string, header ...string) *http.Response {
	h := http.Header{}
	for i := 0; i+1 < len(header); i += 2 {
		h.Set(header[i], header[i+1])
	}
	return &http.Response{StatusCode: status, Header: h, Body: io.NopCloser(strings.NewReader(body))}
}

func jpegBytes(t testing.TB, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for x := 0; x < w; x++ {
		for y := 0; y < h; y++ {
			img.Set(x, y, color.RGBA{R: uint8(x), G: uint8(y), B: 90, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// fakeClock stands in for time and sleeping: Sleep moves the clock instead of
// waiting, and records what was asked.
type fakeClock struct {
	mu     sync.Mutex
	now    time.Time
	sleeps []time.Duration
}

func newFakeClock() *fakeClock { return &fakeClock{now: time.Date(2026, 12, 5, 9, 0, 0, 0, time.UTC)} }

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *fakeClock) Sleep(ctx context.Context, d time.Duration) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.sleeps = append(c.sleeps, d)
	c.now = c.now.Add(d)
	return nil
}

func (c *fakeClock) slept() []time.Duration {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]time.Duration(nil), c.sleeps...)
}

func newTestClient(t *testing.T, rt roundTripFunc, clock *fakeClock, mutate ...func(*ClientOptions)) *Client {
	t.Helper()
	opts := ClientOptions{
		HTTP:        &http.Client{Transport: rt},
		MinInterval: time.Second,
		Backoff:     time.Second,
		Now:         clock.Now,
		Sleep:       clock.Sleep,
	}
	for _, m := range mutate {
		m(&opts)
	}
	return NewClient(opts)
}

const searchBody = `{"data":[
 {"id":75798,"name":"Adele","picture_big":"https://cdn-images.dzcdn.net/images/artist/e5fc/500x500-000000-80-0-0.jpg","nb_fan":15551183},
 {"id":384236,"name":"Ed Sheeran","picture_big":"https://cdn-images.dzcdn.net/images/artist//500x500-000000-80-0-0.jpg","nb_fan":20994596}
],"total":2}`

func TestSearchArtistsAsksForTheNameAndReadsTheCandidates(t *testing.T) {
	var got *http.Request
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		got = r
		return reply(200, searchBody), nil
	}, newFakeClock())

	cands, err := c.SearchArtists(context.Background(), "Adele & Co?")
	if err != nil {
		t.Fatal(err)
	}
	if got.Method != http.MethodGet || got.URL.Host != "api.deezer.com" || got.URL.Path != "/search/artist" {
		t.Errorf("request = %s %s", got.Method, got.URL)
	}
	if q := got.URL.Query().Get("q"); q != "Adele & Co?" {
		t.Errorf("q = %q, want the name exactly, escaped on the wire", q)
	}
	if got.URL.Query().Get("limit") == "" {
		t.Error("the search has no limit")
	}
	if ua := got.Header.Get("User-Agent"); ua != "Tempo" {
		t.Errorf("User-Agent = %q, want a generic client name", ua)
	}
	if len(got.Header.Get("Authorization")) != 0 || len(got.Header.Get("Cookie")) != 0 {
		t.Error("the request carries credentials")
	}
	if len(cands) != 2 {
		t.Fatalf("candidates = %+v", cands)
	}
	if c0 := cands[0]; c0.ID != "75798" || c0.Name != "Adele" || c0.Fans != 15551183 || !strings.HasSuffix(c0.PictureURL, "500x500-000000-80-0-0.jpg") {
		t.Errorf("first candidate = %+v", c0)
	}
	if hasPicture(cands[1].PictureURL) {
		t.Errorf("the stand-in picture was taken for a photo: %q", cands[1].PictureURL)
	}
}

func TestSearchRetriesWhatMayWorkLaterWithABackoff(t *testing.T) {
	clock := newFakeClock()
	calls := 0
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		switch calls {
		case 1:
			return reply(503, "busy"), nil
		case 2:
			return reply(200, `{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}`), nil
		}
		return reply(200, searchBody), nil
	}, clock, func(o *ClientOptions) { o.MinInterval = time.Nanosecond })

	cands, err := c.SearchArtists(context.Background(), "Adele")
	if err != nil || len(cands) != 2 || calls != 3 {
		t.Fatalf("SearchArtists = %v, %v after %d calls, want 2 candidates after 3", cands, err, calls)
	}
	if s := clock.slept(); len(s) < 2 || s[0] != time.Second || s[1] != 2*time.Second {
		t.Errorf("slept %v, want backoffs of 1s then 2s", s)
	}
}

func TestSearchHonoursRetryAfterAndGivesUpOnALongOne(t *testing.T) {
	clock := newFakeClock()
	calls := 0
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		if calls == 1 {
			return reply(429, "slow down", "Retry-After", "7"), nil
		}
		return reply(200, searchBody), nil
	}, clock, func(o *ClientOptions) { o.MinInterval = time.Nanosecond })
	if _, err := c.SearchArtists(context.Background(), "Adele"); err != nil {
		t.Fatal(err)
	}
	if s := clock.slept(); len(s) == 0 || s[0] != 7*time.Second {
		t.Errorf("slept %v, want the 7s the service asked for", s)
	}

	calls = 0
	long := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		return reply(429, "later", "Retry-After", "3600"), nil
	}, newFakeClock())
	_, err := long.SearchArtists(context.Background(), "Adele")
	if !errors.Is(err, ErrTransient) || calls != 1 {
		t.Errorf("a one hour Retry-After: err = %v after %d calls, want a transient error without waiting", err, calls)
	}
}

func TestSearchStopsAfterTheLastAttemptAndSaysTransient(t *testing.T) {
	calls := 0
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		return nil, errors.New("connection reset")
	}, newFakeClock(), func(o *ClientOptions) { o.Attempts = 3 })
	_, err := c.SearchArtists(context.Background(), "Adele")
	if !errors.Is(err, ErrTransient) || calls != 3 {
		t.Errorf("err = %v after %d calls, want a transient error after 3", err, calls)
	}
}

func TestSearchRetriesOnlyWhatMayChange(t *testing.T) {
	tests := []struct {
		name      string
		resp      func() *http.Response
		transient bool
	}{
		{"not found", func() *http.Response { return reply(404, "no") }, false},
		{"forbidden", func() *http.Response { return reply(403, "no") }, false},
		{"a service error", func() *http.Response {
			return reply(200, `{"error":{"type":"DataException","message":"no data","code":800}}`)
		}, false},
		// A page that is not the service's JSON may be a captive portal, which
		// clears later, so it is retried and never taken for "no photo".
		{"not even json", func() *http.Response { return reply(200, "<html>sign in to the wifi</html>") }, true},
		{"an empty reply", func() *http.Response { return reply(200, "") }, true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
				calls++
				return tc.resp(), nil
			}, newFakeClock(), func(o *ClientOptions) { o.Attempts = 3 })
			_, err := c.SearchArtists(context.Background(), "Adele")
			if err == nil {
				t.Fatal("no error")
			}
			if errors.Is(err, ErrTransient) != tc.transient {
				t.Errorf("transient = %v, want %v (%v)", errors.Is(err, ErrTransient), tc.transient, err)
			}
			if want := map[bool]int{false: 1, true: 3}[tc.transient]; calls != want {
				t.Errorf("%d calls, want %d", calls, want)
			}
		})
	}
}

func TestAnAnswerWithNoArtistsIsNotAnError(t *testing.T) {
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		return reply(200, `{"data":[],"total":0}`), nil
	}, newFakeClock())
	cands, err := c.SearchArtists(context.Background(), "Nobody")
	if err != nil || len(cands) != 0 {
		t.Errorf("SearchArtists = %v, %v, want no candidates and no error", cands, err)
	}
}

func TestARequestThatHangsTimesOutAndIsRetried(t *testing.T) {
	calls := 0
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		<-r.Context().Done() // the service never answers
		return nil, r.Context().Err()
	}, newFakeClock(), func(o *ClientOptions) {
		o.RequestTimeout = 20 * time.Millisecond
		o.Attempts = 2
	})
	start := time.Now()
	_, err := c.SearchArtists(context.Background(), "Adele")
	if !errors.Is(err, ErrTransient) || calls != 2 {
		t.Errorf("err = %v after %d calls, want a transient error after 2", err, calls)
	}
	if time.Since(start) > 5*time.Second {
		t.Error("the timeout did not cut the request short")
	}
}

func TestCancelingStopsTheRequestAtOnceWithoutRetrying(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	calls := 0
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		calls++
		cancel()
		return nil, r.Context().Err()
	}, newFakeClock())
	_, err := c.SearchArtists(ctx, "Adele")
	if !errors.Is(err, context.Canceled) || errors.Is(err, ErrTransient) || calls != 1 {
		t.Errorf("err = %v after %d calls, want context.Canceled after 1", err, calls)
	}
}

func TestRequestsAreSpacedByTheMinimumInterval(t *testing.T) {
	clock := newFakeClock()
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		return reply(200, `{"data":[]}`), nil
	}, clock, func(o *ClientOptions) { o.MinInterval = 500 * time.Millisecond })

	for i := 0; i < 4; i++ {
		if _, err := c.SearchArtists(context.Background(), "Adele"); err != nil {
			t.Fatal(err)
		}
	}
	// The first goes at once; each next waits out the rest of the interval.
	s := clock.slept()
	if len(s) != 3 {
		t.Fatalf("slept %v, want 3 pauses for 4 requests", s)
	}
	for _, d := range s {
		if d != 500*time.Millisecond {
			t.Errorf("slept %v, want 500ms each", s)
		}
	}

	// Time that passed by itself counts: no pause is added after a long gap.
	clock.mu.Lock()
	clock.now = clock.now.Add(time.Minute)
	clock.mu.Unlock()
	before := len(clock.slept())
	if _, err := c.SearchArtists(context.Background(), "Adele"); err != nil {
		t.Fatal(err)
	}
	if after := len(clock.slept()); after != before {
		t.Errorf("a request after a long gap paused %d more times", after-before)
	}
}

func TestFetchImageReturnsTheBytesOfAPhoto(t *testing.T) {
	photo := jpegBytes(t, 500, 500)
	var got *http.Request
	c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
		got = r
		return reply(200, string(photo), "Content-Type", "image/jpeg"), nil
	}, newFakeClock())
	data, err := c.FetchImage(context.Background(), "https://cdn-images.dzcdn.net/images/artist/e5fc/500x500-000000-80-0-0.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, photo) {
		t.Error("the bytes differ")
	}
	if got.URL.Host != "cdn-images.dzcdn.net" {
		t.Errorf("host = %q", got.URL.Host)
	}
}

func TestFetchImageRefusesWhatIsNotAPhotoFromTheService(t *testing.T) {
	const photoURL = "https://cdn-images.dzcdn.net/a.jpg"
	tests := []struct {
		name      string
		url       string
		resp      *http.Response
		noRequest bool // the address is refused before anything goes out
	}{
		{"a plain http address", "http://cdn-images.dzcdn.net/a.jpg", reply(200, "x"), true},
		{"another host", "https://evil.example/a.jpg", reply(200, "x"), true},
		{"a look-alike host", "https://cdn-images.dzcdn.net.evil.example/a.jpg", reply(200, "x"), true},
		{"an address inside the network", "https://169.254.169.254/latest/meta-data", reply(200, "x"), true},
		{"a file address", "file:///etc/passwd", reply(200, "x"), true},
		{"not an address", "::not a url", reply(200, "x"), true},
		{"an empty address", "", reply(200, "x"), true},
		{"a page, not an image", photoURL, reply(200, "<html>hello</html>", "Content-Type", "image/jpeg"), false},
		{"too large", photoURL, reply(200, strings.Repeat("x", maxImageBytes+1)), false},
		{"a speck of a picture", photoURL, reply(200, string(jpegBytes(t, 8, 8))), false},
		{"not found", photoURL, reply(404, "gone"), false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			c := newTestClient(t, func(r *http.Request) (*http.Response, error) {
				calls++
				return tc.resp, nil
			}, newFakeClock())
			data, err := c.FetchImage(context.Background(), tc.url)
			if err == nil || data != nil {
				t.Fatalf("FetchImage = %d bytes, %v, want an error", len(data), err)
			}
			if errors.Is(err, ErrTransient) {
				t.Errorf("%v: this will not get better by trying again", err)
			}
			if tc.noRequest && calls != 0 {
				t.Errorf("%d requests went out to %q", calls, tc.url)
			}
		})
	}
}

func TestTheRealHTTPClientOnlyFollowsRedirectsToTheServiceAndItsImages(t *testing.T) {
	c := NewHTTPClient()
	mk := func(rawURL string) *http.Request {
		r, err := http.NewRequest(http.MethodGet, rawURL, nil)
		if err != nil {
			t.Fatal(err)
		}
		return r
	}
	if err := c.CheckRedirect(mk("https://cdn-images.dzcdn.net/a.jpg"), []*http.Request{mk("https://api.deezer.com/x")}); err != nil {
		t.Errorf("a redirect to the image host was refused: %v", err)
	}
	for _, bad := range []string{"https://evil.example/a.jpg", "http://api.deezer.com/a", "https://127.0.0.1/a"} {
		if err := c.CheckRedirect(mk(bad), []*http.Request{mk("https://api.deezer.com/x")}); err == nil {
			t.Errorf("a redirect to %s was followed", bad)
		}
	}
	via := make([]*http.Request, 3)
	for i := range via {
		via[i] = mk("https://api.deezer.com/x")
	}
	if err := c.CheckRedirect(mk("https://api.deezer.com/y"), via); err == nil {
		t.Error("a fourth redirect was followed")
	}
}
