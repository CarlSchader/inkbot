package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"net/http"
	"strings"
	"testing"
)

func encodedPNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var out bytes.Buffer
	if err := png.Encode(&out, img); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestCurrentPageAndInk(t *testing.T) {
	page := image.NewNRGBA(image.Rect(0, 0, 2, 1))
	page.SetNRGBA(0, 0, color.NRGBA{A: 255})
	page.SetNRGBA(1, 0, color.NRGBA{R: 255}) // hidden under full transparency
	raw := append(encodedPNG(t, page), "hidden-metadata"...)
	const location = `{"title":"private title","page":4,"pages":10,"viewport":{"x":-5.5,"y":0,"width":1.25,"height":240}}`
	body := `{"context":` + location + `,"pageImage":"` + pagePrefix + base64.StdEncoding.EncodeToString(raw) + `","messages":[
		{"role":"user","text":"earlier"},{"role":"assistant","text":"prior reply"},
		{"role":"user","text":"explain","ink":{"width":7,"height":7,"strokes":[[[3,3]]]}}
	]}`
	w := post(&bridge{demo: true}, body)
	checkResponse(t, w, 200, "Offline demo: received your text and ink with context and page image.")
	if strings.Contains(w.Body.String(), "private") {
		t.Fatal("demo disclosed page details")
	}

	wire := make(chan []byte, 1)
	b := mockBridge(t, func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(r.Body)
		if err != nil {
			t.Error(err)
		}
		wire <- data
		_, _ = io.WriteString(w, `{"content":[{"type":"text","text":"ok"}]}`)
	})
	checkResponse(t, post(b, body), 200, "ok")
	var req struct {
		System   string
		Messages []apiMessage
	}
	if json.Unmarshal(<-wire, &req) != nil || req.System != systemPrompt || len(req.Messages) != 3 {
		t.Fatal("location must not affect Claude's system prompt or message count")
	}
	for _, m := range req.Messages[:2] {
		if len(m.Content) != 1 || m.Content[0].Type != "text" || strings.Contains(m.Content[0].Text, "private") {
			t.Fatal("page information added to earlier turns")
		}
	}
	last := req.Messages[2]
	blocks := last.Content
	if last.Role != "user" || len(blocks) != 6 || !strings.Contains(blocks[0].Text, location) ||
		!strings.Contains(blocks[1].Text, "page view") || blocks[2].Source == nil ||
		!strings.Contains(blocks[3].Text, "handwritten") || blocks[4].Source == nil || blocks[5].Text != "explain" {
		t.Fatal("missing or indistinguishable page and handwriting references")
	}
	pixels := blocks[2].Source.Data
	img, err := png.Decode(bytes.NewReader(pixels))
	if err != nil || img.Bounds() != page.Bounds() || bytes.Contains(pixels, []byte("hidden-metadata")) {
		t.Fatal("page pixels or metadata were mishandled")
	}
	checkPixel(t, img, 0, 0, 0)
	checkPixel(t, img, 1, 0, 0xffff)
	checkResponse(t, post(b, textChat), 200, "ok")
	next := <-wire
	if bytes.Contains(next, []byte("private title")) || bytes.Contains(next, []byte("image/png")) {
		t.Fatal("one-shot references carried over to an unrelated request")
	}
}

func TestPageLimits(t *testing.T) {
	b := &bridge{demo: true}
	prefix := strings.TrimSuffix(textChat, "}")
	uri := func(data []byte) string { return `"` + pagePrefix + base64.StdEncoding.EncodeToString(data) + `"` }
	pageBody := func(value string) string { return prefix + `,"pageImage":` + value + `}` }
	contextBody := func(value string) string { return prefix + `,"context":` + value + `}` }
	maxPage := encodedPNG(t, image.NewGray(image.Rect(0, 0, 1536, 1536)))
	checkResponse(t, post(b, pageBody(uri(maxPage))), 200, "with page image")
	checkResponse(t, post(b, contextBody(`{"title":"`+strings.Repeat("é", 256)+`","pages":10000000}`)), 200, "with context")
	checkResponse(t, post(b, contextBody(`{"viewport":{"x":-1e9,"y":1e9,"width":1,"height":1}}`)), 200, "with context")
	for _, value := range []string{
		`""`, `null`, `"file:///not-allowed"`, `"data:image/jpeg;base64,AA=="`, `"` + pagePrefix + `!!!"`,
		uri([]byte("not an image")), uri(maxPage[:len(maxPage)-10]),
		uri(encodedPNG(t, image.NewGray(image.Rect(0, 0, 1537, 1)))),
		uri(encodedPNG(t, image.NewGray(image.Rect(0, 0, 1, 1537)))),
		`"` + pagePrefix + strings.Repeat("A", base64.StdEncoding.EncodedLen(maxPageBytes)) + `"`,
	} {
		checkResponse(t, post(b, pageBody(value)), 400, "")
	}
	for _, value := range []string{
		`{"id":"not allowed"}`, `{"title":"` + strings.Repeat("é", 257) + `"}`, `{"page":0}`, `{"pages":10000001}`,
		`{"page":1.5}`, `{"page":3,"pages":2}`, `{"viewport":{"x":0,"width":1,"height":1}}`,
		`{"viewport":{"x":0,"y":0,"width":0,"height":1}}`, `{"viewport":{"x":-1e10,"y":0,"width":1,"height":1}}`,
	} {
		checkResponse(t, post(b, contextBody(value)), 400, "")
	}
}
