//go:build rmemu

// Test-only observer for synthetic notebooks in an isolated rmemu instance.
// Build with go test -tags=rmemu -c; see tests/rmemu/README.md. Never run on a tablet.
package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestRmemuObserver(t *testing.T) {
	if os.Getenv("INKBOT_RMEMU") != "1" {
		t.Skip("only for the isolated emulator")
	}
	server := http.Server{
		Addr:         listenAddr,
		Handler:      rmemuHandler(t),
		ReadTimeout:  15 * time.Second,
		WriteTimeout: 30 * time.Second,
		IdleTimeout:  30 * time.Second,
	}
	if err := serve(&server); err != nil {
		t.Fatal(err)
	}
}

type observedPage struct {
	Title    string    `json:"title"`
	Page     int       `json:"page"`
	Pages    int       `json:"pages"`
	Viewport *viewport `json:"viewport"`
}

type observation struct {
	observedPage
	Text           string         `json:"text"`
	InkStrokes     int            `json:"inkStrokes"`
	InkPoints      int            `json:"inkPoints"`
	InteriorPoints int            `json:"interiorPoints"`
	Image          *observedImage `json:"image"`
	Reply          string         `json:"reply"`
	Status         int            `json:"status"`
}

type observedImage struct {
	Width    int `json:"width"`
	Height   int `json:"height"`
	Nonwhite int `json:"nonwhite"`
	Dark     int `json:"dark"`
}

func rmemuHandler(t *testing.T) http.Handler {
	demo, err := newBridge(true)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(demo.views.close)
	var mu sync.Mutex
	records := make([]observation, 0, 8)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/test/observations" && r.Host == listenAddr &&
			len(r.Header.Values("Origin")) == 0 && r.Header.Get("Sec-Fetch-Site") == "" {
			w.Header().Set("Content-Type", "application/json")
			w.Header().Set("Cache-Control", "no-store")
			mu.Lock()
			snapshot := append([]observation{}, records...)
			mu.Unlock()
			writeJSON(w, http.StatusOK, snapshot)
			return
		}
		if r.Method != http.MethodPost || r.URL.Path != "/v1/chat" {
			demo.ServeHTTP(w, r)
			return
		}

		// Copy only what the real, size-limited demo handler reads. Publish the
		// summary before forwarding its response so the UI can't race the test.
		var body bytes.Buffer
		r.Body = io.NopCloser(io.TeeReader(r.Body, &body))
		response := httptest.NewRecorder()
		demo.ServeHTTP(response, r)
		record := summarize(body.Bytes(), response)
		mu.Lock()
		if len(records) == cap(records) {
			records = records[:copy(records, records[1:])]
		}
		records = append(records, record)
		mu.Unlock()
		for k, values := range response.Header() {
			w.Header()[k] = values
		}
		w.WriteHeader(response.Code)
		_, _ = w.Write(response.Body.Bytes())
	})
}

func summarize(body []byte, response *httptest.ResponseRecorder) observation {
	// Invalid attempts retain only their HTTP status. Only decode a PNG after
	// the real handler has checked its format, size and dimensions.
	out := observation{Status: response.Code}
	var req struct {
		Messages  history
		Context   observedPage
		PageImage string
	}
	if out.Status != http.StatusOK || json.Unmarshal(body, &req) != nil || len(req.Messages) == 0 {
		return out
	}
	_ = json.Unmarshal(response.Body.Bytes(), &out)
	last := req.Messages[len(req.Messages)-1]
	out.observedPage, out.Text = req.Context, last.Text
	if ink := last.Ink; ink != nil {
		out.InkStrokes = len(ink.Strokes)
		for _, stroke := range ink.Strokes {
			out.InkPoints += len(stroke)
			for _, p := range stroke {
				if p.x > 0 && p.x < ink.Width && p.y > 0 && p.y < ink.Height {
					out.InteriorPoints++
				}
			}
		}
	}
	if data, ok := strings.CutPrefix(req.PageImage, pagePrefix); ok {
		img, err := png.Decode(base64.NewDecoder(base64.StdEncoding, strings.NewReader(data)))
		if err == nil {
			bounds := img.Bounds()
			out.Image = &observedImage{Width: bounds.Dx(), Height: bounds.Dy()}
			for y := 0; y < bounds.Dy(); y++ {
				for x := 0; x < bounds.Dx(); x++ {
					r, g, b, a := img.At(x, y).RGBA()
					// Premultiplied 16-bit channels composited over white.
					white := 65535 - a
					if min(r, g, b)+white < 245*257 {
						out.Image.Nonwhite++
					}
					if (299*r+587*g+114*b)/1000+white < 120*257 {
						out.Image.Dark++
					}
				}
			}
		}
	}
	return out
}
