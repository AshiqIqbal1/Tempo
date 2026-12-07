// Package artistphoto fetches a photo for each artist of the library from the
// public Deezer API, keeps the photos on disk, and tells the artist lists which
// artists have one. It sends artist names to an outside service, so the server
// does nothing here until an admin turns it on (see Service).
package artistphoto

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	// Decoders for the formats an artist photo may come in.
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
)

// ErrTransient marks a failure that may clear by itself: the service did not
// answer, was too busy, or answered something that is not its own reply. It is
// never taken for "this artist has no photo".
var ErrTransient = errors.New("the photo service did not give an answer")

const (
	defaultBaseURL        = "https://api.deezer.com"
	defaultMinInterval    = 500 * time.Millisecond
	defaultRequestTimeout = 10 * time.Second
	defaultAttempts       = 3
	defaultBackoff        = time.Second
	// maxRetryAfter is the longest pause the service may ask for. A longer
	// one is not waited out: the request fails as transient and the artist is
	// tried again at the next refresh.
	maxRetryAfter = 30 * time.Second
	// searchLimit is how many artists a search asks for. The right artist is
	// among the first few; more would only add namesakes.
	searchLimit = 10
	// maxJSONBytes and maxImageBytes cap what is read from the service.
	maxJSONBytes  = 1 << 20
	maxImageBytes = 4 << 20
	// minImageSide and maxImageSide bound the photos kept: a smaller picture
	// is an icon, and a larger one is not what was asked for.
	minImageSide = 100
	maxImageSide = 5000
)

// imageHostSuffix is the end of the host names a photo may be downloaded from.
const imageHostSuffix = ".dzcdn.net"

// Doer is the part of *http.Client the service needs, so a test can stand in
// for the network.
type Doer interface {
	Do(*http.Request) (*http.Response, error)
}

// ClientOptions configures a Client. Zero fields take the defaults.
type ClientOptions struct {
	HTTP    Doer
	BaseURL string
	// UserAgent names this client to the service. It is a generic name and
	// never carries anything about the server's owner.
	UserAgent string
	// MinInterval is the shortest time between two requests of any kind.
	MinInterval time.Duration
	// RequestTimeout cuts one request, reading its body included.
	RequestTimeout time.Duration
	// Attempts is how many times a request that may work later is tried.
	Attempts int
	// Backoff is the pause before the second attempt; it doubles after each.
	Backoff time.Duration
	// Now and Sleep are the clock; tests replace them so nothing waits.
	Now   func() time.Time
	Sleep func(ctx context.Context, d time.Duration) error
}

// Client talks to the Deezer API. It is safe for concurrent use, and spaces
// every request it makes, whoever asks.
type Client struct {
	opts ClientOptions

	mu   sync.Mutex
	next time.Time // the earliest start of the next request
}

// NewClient returns a Client for opts.
func NewClient(opts ClientOptions) *Client {
	if opts.HTTP == nil {
		opts.HTTP = NewHTTPClient()
	}
	if opts.BaseURL == "" {
		opts.BaseURL = defaultBaseURL
	}
	if opts.UserAgent == "" {
		opts.UserAgent = "Tempo"
	}
	if opts.MinInterval == 0 {
		opts.MinInterval = defaultMinInterval
	}
	if opts.RequestTimeout == 0 {
		opts.RequestTimeout = defaultRequestTimeout
	}
	if opts.Attempts == 0 {
		opts.Attempts = defaultAttempts
	}
	if opts.Backoff == 0 {
		opts.Backoff = defaultBackoff
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}
	if opts.Sleep == nil {
		opts.Sleep = sleep
	}
	return &Client{opts: opts}
}

func sleep(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// NewHTTPClient returns the HTTP client the server uses for the photo service.
// It follows at most three redirects, and only to https addresses at the
// service itself or its image host.
func NewHTTPClient() *http.Client {
	return &http.Client{
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 3 {
				return errors.New("too many redirects")
			}
			host := strings.ToLower(req.URL.Hostname())
			if req.URL.Scheme != "https" || !(host == "deezer.com" || strings.HasSuffix(host, ".deezer.com") || strings.HasSuffix(host, imageHostSuffix)) {
				return fmt.Errorf("redirect to %s is not followed", req.URL.Redacted())
			}
			return nil
		},
	}
}

// pace waits until this request may start, and reserves the slot after it.
func (c *Client) pace(ctx context.Context) error {
	c.mu.Lock()
	now := c.opts.Now()
	wait := max(c.next.Sub(now), 0)
	c.next = now.Add(wait + c.opts.MinInterval)
	c.mu.Unlock()
	if wait == 0 {
		return nil
	}
	return c.opts.Sleep(ctx, wait)
}

// get returns the body of a GET, at most limit bytes of it. A failure that may
// clear (no connection, a time-out, 429, 5xx) is retried with a growing pause,
// then returned wrapping ErrTransient. Any other status is a plain error. If
// check is given it judges the body, and an error of it that wraps ErrTransient
// is retried like the others.
func (c *Client) get(ctx context.Context, rawURL string, limit int, check func([]byte) error) ([]byte, error) {
	var last error
	for attempt := 0; attempt < c.opts.Attempts; attempt++ {
		if attempt > 0 {
			if err := c.opts.Sleep(ctx, c.pause(last, attempt)); err != nil {
				return nil, err
			}
		}
		if err := c.pace(ctx); err != nil {
			return nil, err
		}
		body, err := c.getOnce(ctx, rawURL, limit)
		if err == nil && check != nil {
			err = check(body)
		}
		if err == nil {
			return body, nil
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if !errors.Is(err, ErrTransient) {
			return nil, err
		}
		var wait *retryAfterError
		if errors.As(err, &wait) && wait.after > maxRetryAfter {
			return nil, err
		}
		last = err
	}
	return nil, last
}

// pause is how long to wait before the given retry: what the service asked
// for, or the backoff, which doubles each time.
func (c *Client) pause(last error, attempt int) time.Duration {
	var wait *retryAfterError
	if errors.As(last, &wait) && wait.after > 0 {
		return wait.after
	}
	return c.opts.Backoff << (attempt - 1)
}

// retryAfterError is a transient failure that carries the pause the service asked for.
type retryAfterError struct {
	after time.Duration
	err   error
}

func (e *retryAfterError) Error() string { return e.err.Error() }
func (e *retryAfterError) Unwrap() error { return e.err }

func transient(format string, args ...any) error {
	return fmt.Errorf("%w: %s", ErrTransient, fmt.Sprintf(format, args...))
}

func (c *Client) getOnce(ctx context.Context, rawURL string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, c.opts.RequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", c.opts.UserAgent)
	resp, err := c.opts.HTTP.Do(req)
	if err != nil {
		return nil, transient("%v", err)
	}
	defer resp.Body.Close()

	switch {
	case resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500:
		err := transient("status %d", resp.StatusCode)
		if secs, convErr := strconv.Atoi(strings.TrimSpace(resp.Header.Get("Retry-After"))); convErr == nil && secs > 0 {
			return nil, &retryAfterError{after: time.Duration(secs) * time.Second, err: err}
		}
		return nil, err
	case resp.StatusCode != http.StatusOK:
		return nil, fmt.Errorf("the photo service answered status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, int64(limit)+1))
	if err != nil {
		return nil, transient("reading the reply: %v", err)
	}
	if len(body) > limit {
		return nil, fmt.Errorf("the reply is larger than %d bytes", limit)
	}
	return body, nil
}

// searchReply is the part of Deezer's answer to /search/artist that is used.
type searchReply struct {
	Data []struct {
		ID         json.Number `json:"id"`
		Name       string      `json:"name"`
		PictureBig string      `json:"picture_big"`
		Fans       int         `json:"nb_fan"`
	} `json:"data"`
	Error *struct {
		Message string `json:"message"`
		Code    int    `json:"code"`
	} `json:"error"`
}

// Deezer reports its quota and its busy state with status 200 and an error
// object. These codes clear by themselves.
const (
	errCodeQuota = 4
	errCodeBusy  = 700
)

// SearchArtists returns the artists the service finds for name, most relevant
// first. It returns no candidates, and no error, when the service finds none.
func (c *Client) SearchArtists(ctx context.Context, name string) ([]Candidate, error) {
	u := c.opts.BaseURL + "/search/artist?" + url.Values{
		"q":     {name},
		"limit": {strconv.Itoa(searchLimit)},
	}.Encode()
	var reply searchReply
	_, err := c.get(ctx, u, maxJSONBytes, func(body []byte) error {
		reply = searchReply{}
		if err := json.Unmarshal(body, &reply); err != nil {
			// A page that is not the service's JSON may be a captive portal
			// or a proxy's error page, which says nothing about the artist.
			return transient("the reply is not JSON: %v", err)
		}
		if e := reply.Error; e != nil {
			if e.Code == errCodeQuota || e.Code == errCodeBusy {
				return transient("%s (code %d)", e.Message, e.Code)
			}
			return fmt.Errorf("the photo service reported an error: %s (code %d)", e.Message, e.Code)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	out := make([]Candidate, 0, len(reply.Data))
	for _, d := range reply.Data {
		out = append(out, Candidate{ID: d.ID.String(), Name: d.Name, Fans: d.Fans, PictureURL: d.PictureBig})
	}
	return out, nil
}

// allowedImageURL checks that a photo address points at the service's image
// host over https. The address comes from a reply of the service, and the
// server must not be sent anywhere else because of it.
func allowedImageURL(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, errors.New("the photo address is not a valid address")
	}
	if u.Scheme != "https" || u.User != nil || !strings.HasSuffix(strings.ToLower(u.Hostname()), imageHostSuffix) {
		return nil, fmt.Errorf("the photo address %q is not on the photo service's image host", u.Redacted())
	}
	return u, nil
}

// FetchImage downloads a photo and checks that it is a picture of a sensible
// size. It returns the bytes unchanged.
func (c *Client) FetchImage(ctx context.Context, rawURL string) ([]byte, error) {
	u, err := allowedImageURL(rawURL)
	if err != nil {
		return nil, err
	}
	data, err := c.get(ctx, u.String(), maxImageBytes, nil)
	if err != nil {
		return nil, err
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, errors.New("the download is not a picture")
	}
	if cfg.Width < minImageSide || cfg.Height < minImageSide || cfg.Width > maxImageSide || cfg.Height > maxImageSide {
		return nil, fmt.Errorf("the picture is %dx%d pixels, outside what a photo should be", cfg.Width, cfg.Height)
	}
	return data, nil
}
