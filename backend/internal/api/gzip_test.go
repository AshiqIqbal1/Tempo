package api

import (
	"bytes"
	"compress/gzip"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"testing"

	"github.com/AshiqIqbal1/Tempo/backend/internal/models"
)

// Criterion: JSON over 1 KB is gzip-encoded for clients that accept it; audio never is.
func TestGzipJSONOver1KB(t *testing.T) {
	e := newEnv(t)
	for i := range 50 {
		e.addTrack(models.Track{Title: fmt.Sprintf("A fairly long track title number %d", i)})
	}
	plain := e.get("/tracks?limit=50")
	if plain.Body.Len() <= 1024 {
		t.Fatalf("fixture too small: %d bytes", plain.Body.Len())
	}
	if ce := plain.Header().Get("Content-Encoding"); ce != "" {
		t.Fatalf("no Accept-Encoding but Content-Encoding = %q", ce)
	}

	for _, ae := range []string{"gzip", "gzip, deflate, br", "br;q=1.0, gzip;q=0.5", "*", "GZIP"} {
		t.Run(ae, func(t *testing.T) {
			rec := e.get("/tracks?limit=50", "Accept-Encoding", ae)
			if ce := rec.Header().Get("Content-Encoding"); ce != "gzip" {
				t.Fatalf("Content-Encoding = %q, want gzip", ce)
			}
			if !strings.Contains(rec.Header().Get("Vary"), "Accept-Encoding") {
				t.Errorf("Vary = %q, want Accept-Encoding", rec.Header().Get("Vary"))
			}
			if cl := rec.Header().Get("Content-Length"); cl != strconv.Itoa(rec.Body.Len()) {
				t.Errorf("Content-Length = %q, body is %d bytes", cl, rec.Body.Len())
			}
			zr, err := gzip.NewReader(rec.Body)
			if err != nil {
				t.Fatal(err)
			}
			got, err := io.ReadAll(zr)
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(got, plain.Body.Bytes()) {
				t.Fatalf("decompressed body differs from the identity body")
			}
			if rec.Body.Len() >= len(got) {
				t.Errorf("compressed %d bytes is not smaller than %d", rec.Body.Len(), len(got))
			}
		})
	}

	for _, ae := range []string{"identity", "gzip;q=0", "br", "*;q=0", "gzip;q=0, *"} {
		t.Run("not "+ae, func(t *testing.T) {
			rec := e.get("/tracks?limit=50", "Accept-Encoding", ae)
			if ce := rec.Header().Get("Content-Encoding"); ce != "" {
				t.Fatalf("Accept-Encoding %q gave Content-Encoding %q", ae, ce)
			}
		})
	}

	t.Run("small JSON stays identity", func(t *testing.T) {
		rec := e.get("/tracks?limit=1", "Accept-Encoding", "gzip")
		if rec.Body.Len() > 1024 {
			t.Fatalf("fixture too big")
		}
		if ce := rec.Header().Get("Content-Encoding"); ce != "" {
			t.Fatalf("small body Content-Encoding = %q", ce)
		}
	})
}

func TestGzipNeverAppliesToAudioOrArt(t *testing.T) {
	e := newEnv(t)
	audio := bytes.Repeat([]byte("ID3 compressible audio bytes "), 4096)
	p := e.addFile("A/B/song.mp3", audio)
	id := e.addTrack(models.Track{Title: "song", Path: p})

	rec := e.get(fmt.Sprintf("/tracks/%d/stream", id), "Accept-Encoding", "gzip")
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d %s", rec.Code, rec.Body.String())
	}
	if ce := rec.Header().Get("Content-Encoding"); ce != "" {
		t.Fatalf("audio stream Content-Encoding = %q", ce)
	}
	if !bytes.Equal(rec.Body.Bytes(), audio) {
		t.Fatalf("stream body differs from the file")
	}
}
