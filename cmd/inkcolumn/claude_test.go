package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func mockBridge(t *testing.T, handler http.HandlerFunc) *bridge {
	t.Helper()
	mock := httptest.NewServer(handler)
	t.Cleanup(mock.Close)
	c := newClaudeClient("private-key", "mock-model")
	c.endpoint = mock.URL + "/v1/messages"
	return &bridge{api: c}
}

func TestClaudeMessagesAndPNG(t *testing.T) {
	wire := make(chan []byte, 1)
	b := mockBridge(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.RequestURI() != "/v1/messages" || r.Header.Get("x-api-key") != "private-key" ||
			r.Header.Get("anthropic-version") != "2023-06-01" || r.Header.Get("Content-Type") != "application/json" {
			t.Error("unexpected method, URL or headers")
		}
		data, err := io.ReadAll(r.Body)
		if err != nil {
			t.Error(err)
		}
		wire <- data
		_, _ = io.WriteString(w, `{"type":"message","content":[{"type":"text","text":"Answer"},`+
			`{"type":"thinking","text":"do not display"},{"type":"text","text":"continued"}],"usage":{"output_tokens":3}}`)
	})
	w := post(b, `{"messages":[
		{"role":"user","text":"text only"},
		{"role":"assistant","text":"previous reply"},
		{"role":"user","ink":{"width":1,"height":1,"strokes":[[[1,1]]]}},
		{"role":"assistant","text":"ink reply"},
		{"role":"user","text":"also text","ink":{"width":80,"height":40,"strokes":[[[0,0],[30,30],[30,30],[40,20]],[[80,40]],[[0,40]]]}}
	]}`)
	checkResponse(t, w, 200, "Answer\ncontinued")
	if strings.Contains(w.Body.String(), "do not display") {
		t.Fatal("non-text block leaked")
	}
	var req struct {
		Model, System string
		MaxTokens     int `json:"max_tokens"`
		Messages      []struct {
			Role    string
			Content []struct {
				Type, Text string
				Source     *struct {
					Type, Data string
					MediaType  string `json:"media_type"`
				}
			}
		}
	}
	data := <-wire
	if bytes.Contains(data, []byte("private-key")) || json.Unmarshal(data, &req) != nil ||
		req.Model != "mock-model" || req.MaxTokens != 1024 || req.System == "" || len(req.Messages) != 5 {
		t.Fatal("invalid Claude request")
	}
	for i, want := range []string{"text only", "previous reply", "handwritten", "ink reply", "also text"} {
		m := req.Messages[i]
		if m.Role != []string{"user", "assistant"}[i%2] {
			t.Fatalf("message %d has wrong role", i)
		}
		blocks := m.Content
		if i == 2 || i == 4 {
			if len(blocks) != 2 || blocks[0].Type != "image" || blocks[0].Source == nil {
				t.Fatalf("message %d lacks image", i)
			}
			src := blocks[0].Source
			if src.Type != "base64" || src.MediaType != "image/png" {
				t.Fatal("invalid source metadata")
			}
			img, err := png.Decode(base64.NewDecoder(base64.StdEncoding, strings.NewReader(src.Data)))
			if err != nil {
				t.Fatal(err)
			}
			if i == 2 {
				if img.Bounds() != image.Rect(0, 0, 1, 1) {
					t.Fatal("ink-only image has wrong size")
				}
				checkPixel(t, img, 0, 0, 0)
			} else {
				if img.Bounds() != image.Rect(0, 0, 80, 40) {
					t.Fatal("wrong image size")
				}
				for _, p := range []image.Point{{0, 0}, {15, 15}, {35, 25}, {79, 39}, {0, 39}} {
					checkPixel(t, img, p.X, p.Y, 0)
				}
				checkPixel(t, img, 60, 30, 0xffff) // no line between pen lifts
				checkPixel(t, img, 40, 39, 0xffff)
			}
			blocks = blocks[1:]
		}
		if len(blocks) != 1 || blocks[0].Type != "text" || !strings.Contains(blocks[0].Text, want) || blocks[0].Source != nil {
			t.Fatalf("message %d has incorrect text block", i)
		}
	}
}

func checkPixel(t *testing.T, img image.Image, x, y int, want uint32) {
	t.Helper()
	r, g, b, a := img.At(x, y).RGBA()
	if r != want || g != want || b != want || a != 0xffff {
		t.Fatalf("pixel (%d,%d) got %d,%d,%d,%d; want opaque gray %d", x, y, r, g, b, a, want)
	}
}

func TestProviderFailuresArePrivate(t *testing.T) {
	var logs bytes.Buffer
	defer log.SetOutput(log.Writer())
	log.SetOutput(&logs)
	const private = `{"error":{"message":"private-key, private question"}}`
	for _, tc := range []struct {
		status int
		data   string
		want   int
		clue   string
	}{
		{307, private, 502, "Unexpected"}, {400, private, 502, "credits"}, {401, private, 502, "ANTHROPIC_API_KEY"},
		{403, private, 502, "access"}, {404, private, 502, "ANTHROPIC_MODEL"}, {413, private, 413, "too large"},
		{429, private, 429, "rate limit"}, {529, private, 503, "unavailable"},
		{200, private, 502, "text reply"}, {200, "private-key", 502, "Invalid"},
		{200, `{"content":[{"type":"text","text":"` + strings.Repeat("x", maxReplyBytes+1) + `"}]}`, 502, "text reply"},
		{200, strings.Repeat(" ", 256<<10) + `{"content":[{"type":"text","text":"private-key"}]}`, 502, "Invalid"},
	} {
		b := mockBridge(t, func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != "/v1/messages" {
				t.Error("client followed a redirect")
			}
			w.Header().Set("Location", "/redirect-target")
			w.WriteHeader(tc.status)
			_, _ = io.WriteString(w, tc.data)
		})
		w := post(b, textChat)
		checkResponse(t, w, tc.want, tc.clue)
		if strings.Contains(w.Body.String(), "private") {
			t.Fatal("exposed request or provider details")
		}
	}
	if strings.Contains(logs.String(), "private") {
		t.Fatal("logged request or provider details")
	}
}

type timeoutTransport struct{}

func (timeoutTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	_ = r.Body.Close()
	return nil, fmt.Errorf("private connection detail: %w", context.DeadlineExceeded)
}

func TestTimeout(t *testing.T) {
	b := &bridge{api: newClaudeClient("private-key", "model")}
	b.api.http.Transport = timeoutTransport{}
	w := post(b, textChat)
	checkResponse(t, w, 504, "timed out")
	if strings.Contains(w.Body.String(), "private") {
		t.Fatal("exposed network details")
	}
}
