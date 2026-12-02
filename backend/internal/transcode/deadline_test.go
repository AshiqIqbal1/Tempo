package transcode

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// Criterion: a transcoded stream is not cut off by a short server
// WriteTimeout or ReadTimeout, whatever the caller did before Serve. Both the
// first play (progressive, from the growing temporary file) and a cached play
// last longer than the timeouts here. The output is larger than loopback
// socket buffers, so the cached play really blocks on the slow reader.
func TestStreamsOutliveServerTimeouts(t *testing.T) {
	m := newTestManager(t, nil)
	spec := defaultFakeSpec()
	spec.Bytes = 16 << 20
	spec.Chunk = 1 << 20
	spec.DelayMS = 30 // about 0.5 s for the whole transcode
	src, _ := writeSource(t, t.TempDir(), "long.flac", spec)
	want := fakeOutput(spec.Bytes)

	// Unlike the API handler, this caller does not lift any deadlines.
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !m.Serve(w, r, 1, src, Medium) {
			http.Error(w, "not transcoded", http.StatusInternalServerError)
		}
	}))
	const timeout = 200 * time.Millisecond
	srv.Config.WriteTimeout = timeout
	srv.Config.ReadTimeout = timeout
	srv.Start()
	t.Cleanup(srv.Close)

	get := func(label string, pause time.Duration) {
		t.Helper()
		begin := time.Now()
		resp, err := http.Get(srv.URL)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if got := resp.Header.Get(cacheHeader); got != label {
			t.Fatalf("%s: %s = %q", label, cacheHeader, got)
		}
		var body bytes.Buffer
		buf := make([]byte, 256<<10)
		for {
			n, err := resp.Body.Read(buf)
			body.Write(buf[:n])
			if err == io.EOF {
				break
			}
			if err != nil {
				t.Fatalf("%s: read %d of %d bytes: %v", label, body.Len(), len(want), err)
			}
			time.Sleep(pause)
		}
		if took := time.Since(begin); took < 2*timeout {
			t.Fatalf("%s: took %v, too fast to prove the %v timeouts were lifted", label, took, timeout)
		}
		if !bytes.Equal(body.Bytes(), want) {
			t.Fatalf("%s: got %d bytes, want the %d-byte transcode", label, body.Len(), len(want))
		}
	}
	get("MISS", 0)
	waitNoJobs(t, m)
	get("HIT", 20*time.Millisecond) // about 1.3 s for 16 MB
}
