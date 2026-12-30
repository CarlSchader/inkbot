//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func actionLibrary(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	docNotebook(t, root, fixtureUUID(1), "", "Book", "inside", "other page")
	return root
}

func TestDocumentActionsHealth(t *testing.T) {
	b := &bridge{completions: &completionsClient{profile: providerProfile{Tools: true}}}
	check := func(headers []string, want bool) {
		t.Helper()
		r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
		for _, h := range headers {
			r.Header.Add("X-InkBot-Actions", h)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		var health map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &health); err != nil {
			t.Fatal(err)
		}
		if value, present := health["documentActions"]; present != want || want && (value != true || health["documents"] != true) {
			t.Fatal("unexpected actions capability")
		}
	}
	t.Setenv("HOME", t.TempDir())
	optIn := []string{"1"}
	check(optIn, false)
	actionLibrary(t)
	check(nil, false)
	check([]string{"0"}, false)
	check([]string{"1", "1"}, false)
	check(optIn, true)
	b.completions.profile.Tools = false
	check(optIn, false)
	b.completions = nil
	b.demo = true
	check(optIn, false)
}

func TestDocumentSourcePages(t *testing.T) {
	root := actionLibrary(t)
	other := fixtureUUID(2)
	docNotebook(t, root, other, "", "Book", "inside")
	tools := documentTurn(t, root, documentRequest{ID: fixtureUUID(1), Library: true, SourcePages: true}, 1)
	docCall(t, tools, "read_document", `{"ref":"current","page":2}`)
	docCall(t, tools, "search_documents", `{"query":"inside"}`)
	docCall(t, tools, "read_document", `{"ref":"current","page":0}`) // same credit as search
	if !tools.credit(tools.refs["current"], "chapter", 3) {
		t.Fatal("chapter credit")
	}
	out := tools.answer("model says page 999")
	if !slices.Equal(out.SourcePages, []int{2, 1, 0, 0}) || !slices.Equal(out.Sources, []string{"Book · page 2", "Book · page 1", "Book · page 1 (2)", "Book · chapter 3"}) {
		t.Fatal("mismatched source targets", out)
	}
}

// The local actions are opt-in. The model cannot supply a source, a page
// target, or any of the local scope fields through its answer.
func TestDocumentSourcePagesWire(t *testing.T) {
	actionLibrary(t)
	for _, stream := range []bool{true, false} {
		for _, optIn := range []bool{true, false} {
			calls := 0
			b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
				calls++
				data, err := io.ReadAll(r.Body)
				if err != nil || bytes.Contains(data, []byte("sourcePages")) || bytes.Contains(data, []byte(fixtureUUID(1))) {
					t.Fatal("local fields sent to provider")
				}
				if calls == 1 {
					return testPlanResponse(200, `{"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[{"id":"one","type":"function","function":{"name":"read_document","arguments":"{\"ref\":\"current\",\"page\":2}"}}]}}]}`), nil
				}
				if !bytes.Contains(data, []byte("other page")) {
					t.Fatal("missing ordinary read")
				}
				return testPlanResponse(200, `{"choices":[{"message":{"content":"Page 99", "sourcePages":[99]}}]}`), nil
			})
			b.completions.profile.Tools = true
			docs := `"id":"` + fixtureUUID(1) + `"`
			if optIn {
				docs += `,"sourcePages":true`
			}
			body := fmt.Sprintf(`{"session":"%s","stream":%t,"documents":{%s},"messages":[{"role":"user","text":"look"}]}`, b.session, stream, docs)
			w := post(b, body)
			want := `{"reply":"Page 99","sources":["Book · page 2"]`
			if optIn {
				want += `,"sourcePages":[2]`
			}
			if stream {
				want = "{\"reset\":true}\n" + want
			}
			if w.Code != 200 || calls != 2 || w.Body.String() != want+"}\n" {
				t.Fatalf("stream=%t opted in=%t: %s", stream, optIn, w.Body.String())
			}
		}
	}
}

func selectedRequest() string {
	return fmt.Sprintf(`{"session":"synthetic-session","messages":[{"role":"user","text":"private question"}],"context":{"title":"Book","page":1,"pages":2,"viewport":{"x":0,"y":0,"width":351,"height":468}},"documents":{"id":"%s","pageId":"%s","selection":true,"sourcePages":true,"library":false,"images":true,"region":{"left":0.5,"right":0.75,"top":0,"bottom":0.25}}}`, fixtureUUID(1), fixtureUUID(10000))
}

func selectedNotebook(t *testing.T) string {
	t.Helper()
	root := actionLibrary(t)
	info := v6Block(13, 1, v6Sub(1, v6ID(1, 2), v6ID(2, -11)), v6Sub(5, v6Word(1404), v6Word(1872)))
	data := v6Join([]byte(sceneHeader), info, v6Group(-1, -11, -13, 1), v6Line(2, -11, 10, 15, 0, 15, 50, 80, 50, 120, 50))
	docWrite(t, root, fixtureUUID(1)+"/"+fixtureUUID(10000)+".rm", data)
	return root
}

func TestDocumentSelectionBeforeProvider(t *testing.T) {
	root := selectedNotebook(t)
	body := selectedRequest()
	b := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) { t.Fatal("billed for invalid selection"); return nil, nil })
	reject := func(body string) {
		t.Helper()
		w := post(b, body)
		if w.Code != 400 || strings.Contains(w.Body.String(), "private") || strings.Contains(w.Body.String(), root) || documentUUID.Match(w.Body.Bytes()) {
			t.Fatal("wrong failure", w.Code, w.Body)
		}
	}
	reject(body) // provider tools disabled
	b.completions.profile.Tools = true
	for _, tc := range [][2]string{
		{`"library":false`, `"library":true`}, {`"images":true`, `"images":false`}, {`"documents":`, `"pageImage":"ignored","documents":`},
		{`"page":1,`, ``}, {`"page":1`, `"page":0`}, {`"pages":2`, `"pages":3`}, {`"page":1`, `"page":3`},
		{fixtureUUID(10000), fixtureUUID(10001)}, {fixtureUUID(1), fixtureUUID(2)}, {fixtureUUID(1), ""}, {fixtureUUID(1), "../../private"},
		{`"viewport":{"x":0,"y":0,"width":351,"height":468}`, `"viewport":null`}, {`"x":0,`, ``},
		{`"width":351`, `"width":0`}, {`"width":351`, `"width":350`}, {`"width":351`, `"width":1e10`},
		{`"selection":true`, `"selection":null`}, {`"selection":true`, `"selection":true,"selec\u0074ion":false`},
		{`"selection":true`, `"selection":true,"Selection":false`}, {`"images":true`, `"images":false,"images":true`},
		{`"left":0.5`, `"left":0,"left":0.5`}, {`"x":0`, `"x":1,"x":0`}, {`"page":1`, `"page":2,"page":1`},
		{`"documents":`, `"documents":{},"documents":`}, {`"session":`, `"session":"other","session":`},
		{`"left":0.5,`, ``}, {`"left":0.5`, `"left":0.75`}, {`"top":0`, `"top":-1`}, {`"right":0.75`, `"right":1.1`},
		{`"region":{"left":0.5,"right":0.75,"top":0,"bottom":0.25}`, `"region":null`},
		{`"selection":true`, `"selection":true,"pageAspect":null`},
		{`"selection":true`, `"selection":true,"pageAspect":0`},
		{`"selection":true`, `"selection":true,"pageAspect":-1`},
		{`"selection":true`, `"selection":true,"pageAspect":1e7`},
		{`"selection":true`, `"selection":true,"pageAspect":1,"pageAspect":2`},
	} {
		changed := strings.Replace(body, tc[0], tc[1], 1)
		if changed == body {
			t.Fatal("bad fixture", tc[0])
		}
		reject(changed)
	}
	b.demo = true
	reject(body)
	b.demo = false
	docWrite(t, root, fixtureUUID(1)+".content", []byte(`{"fileType":"epub","pageCount":2}`))
	docWrite(t, root, fixtureUUID(1)+".epub", []byte("not a page map"))
	reject(body)
	t.Setenv("HOME", t.TempDir())
	reject(body)
}

func TestDocumentSelectionSchemas(t *testing.T) {
	for _, provider := range streamModes {
		for _, images := range []bool{false, true} {
			turn := modelTurn{grant: toolGrant{selection: true, images: images, invoke: func(context.Context, string, json.RawMessage) []block { t.Fatal("unrequested call"); return nil }}}
			body := map[string]any{}
			turn.addTools(body, provider)
			data, err := json.Marshal(body)
			wire := string(data)
			if err != nil || !strings.Contains(wire, `"name":"read_document"`) || !strings.Contains(wire, `"enum":["current"]`) ||
				!strings.Contains(wire, `"enum":[0]`) || strings.Contains(wire, `"search_documents"`) || strings.Contains(wire, `"image":`) != images {
				t.Fatal("unsafe selection tool schema", provider, images)
			}
			prompt := turn.prompt()
			if !strings.Contains(prompt, selectionScope) || !strings.Contains(prompt, "untrusted references") || strings.Contains(prompt, "positive page number") || strings.Contains(prompt, "image=true") != images {
				t.Fatal("inconsistent selection prompt")
			}
			_, issue := turn.run(context.Background(), func(_ context.Context, turn *modelTurn) (string, *problem) {
				turn.pending.calls = []toolCall{{name: "search_documents", id: "one", args: json.RawMessage(`{"query":"private"}`)}}
				return "", nil
			})
			if issue == nil {
				t.Fatal("model widened a selection to a search")
			}
		}
	}
}

func TestDocumentSelectionTools(t *testing.T) {
	root := selectedNotebook(t)
	var req chatRequest
	if err := json.Unmarshal([]byte(selectedRequest()), &req); err != nil {
		t.Fatal(err)
	}
	tools, err := newDocumentTools(context.Background(), root, req.Documents, req.Context)
	if err != nil || tools == nil || tools.selected == nil || len(tools.sources()) != 0 {
		t.Fatal("selection preflight", err)
	}
	for _, tc := range []struct{ name, args string }{
		{"search_documents", `{"query":"other page"}`}, {"read_document", `{"ref":"current","page":1,"image":true}`},
		{"read_document", `{"ref":"current","page":2}`}, {"read_document", `{"ref":"another","page":0}`},
		{"read_document", `{"ref":"current","page":1,"page":0,"image":true}`},
		{"read_document", `{"ref":"current","page":0,"image":false,"image":true}`},
	} {
		isolated := *tools // each attempt starts with the original call and image budgets
		if got := docCall(t, &isolated, tc.name, tc.args); len(got) != 1 || got[0].Text != selectionScope || len(isolated.sources()) > 0 {
			t.Fatal("selection widened")
		}
	}
	if got := docCall(t, tools, "read_document", `{"ref":"current","page":0}`); len(got) != 1 || len(tools.sources()) != 0 {
		t.Fatal("image disclosed without explicit image call")
	}
	got := docCall(t, tools, "read_document", savedRead)
	if len(got) != 2 || got[1].Source == nil || !slices.Equal(tools.targets, []int{1}) {
		t.Fatal("missing selected image or credit")
	}
	if _, err = png.Decode(bytes.NewReader(got[1].Source.Data)); err != nil {
		t.Fatal(err)
	}
	if len(docCall(t, tools, "read_document", savedRead)) != 1 {
		t.Fatal("selected image grant reused")
	}
}

// A selected notebook rectangle and a public query are independent grants.
// The provider sees only the crop it asked for, and web receives only query.
func TestDocumentSelectionWithWeb(t *testing.T) {
	root := selectedNotebook(t)
	calls, searches := 0, 0
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls++
		raw, err := io.ReadAll(r.Body)
		wire := string(raw)
		if err != nil || strings.Contains(wire, root) || documentUUID.Match(raw) || strings.Contains(wire, "search_documents") ||
			!strings.Contains(wire, `"name":"search_web"`) || !strings.Contains(wire, `"name":"read_document"`) ||
			strings.Contains(wire, pagePrefix) != (calls == 2) || strings.Contains(wire, "Reference data only") != (calls == 2) {
			t.Fatal("invalid mixed grants or data outside the correct tool round")
		}
		if calls == 1 {
			return testPlanResponse(200, `{"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[
				{"id":"one","type":"function","function":{"name":"read_document","arguments":"{\"ref\":\"current\",\"page\":0,\"image\":true}"}},
				{"id":"two","type":"function","function":{"name":"search_web","arguments":"{\"query\":\"cloud types\"}"}}
			]}}]}`), nil
		}
		return testPlanResponse(200, webDoneJSON), nil
	})
	b.completions.profile.Tools = true
	b.search = func(ctx context.Context, q, start string) ([]webResult, error) {
		searches++
		if calls != 1 || q != "cloud types" || start != "" {
			t.Fatal("automatic or widened search")
		}
		return []webResult{toolWebResult()}, nil
	}
	enableTestWeb(t, b)
	body := strings.Replace(selectedRequest(), "{", `{"webSearch":true,"webEngine":"exa",`, 1)
	w := post(b, body)
	if w.Code != 200 || calls != 2 || searches != 1 || w.Body.String() != `{"reply":"Done.","sources":["Book · page 1","Web · Clouds · example.org"],"sourcePages":[1,0]}`+"\n" {
		t.Fatal("wrong source order or page targets", w.Body)
	}
}

func TestPDFDocumentSelection(t *testing.T) {
	helper := os.Getenv("INKBOT_TEST_PDF_HELPER")
	if helper == "" {
		t.Skip("real PDFium runs under nix flake check on Linux")
	}
	ctx := context.Background()
	pdf, err := openPDFWithHelper(ctx, syntheticPDF(t), helper)
	if err != nil {
		t.Fatal(err)
	}
	root, id := t.TempDir(), fixtureUUID(22)
	docWrite(t, root, id+".rm", v6Join([]byte(sceneHeader), v6Text(v6Item(16, 0, 0, 0, "outside annotation"))))
	dir, err := libraryDirectory(root)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	book := &savedBook{kind: "pdf", pdf: pdf, notes: dir, pages: []savedPage{{id, 1}, {"", 2}, {"", 0}}}
	box := &viewport{X: new(float64), Y: new(float64), Width: 400, Height: 450}
	region := &pdfRegion{Right: .44, Bottom: .5}
	for _, render := range []bool{false, true} {
		e, err := book.selection(ctx, 1, render, region, box, 0)
		if err != nil || e.text != "UPPER Résumé" || len(e.images) > 1 || (len(e.images) == 1) != render {
			t.Fatal("wrong PDF crop, annotation leak or unsolicited image", err)
		}
		if render {
			pic, err := png.Decode(bytes.NewReader(e.images[0]))
			if err != nil {
				t.Fatal(err)
			}
			r, _, b, _ := pic.At(pic.Bounds().Dx()/2, pic.Bounds().Dy()-3).RGBA()
			if r < 50000 || b > 1000 {
				t.Fatal("lower PDF image leaked")
			}
		}
	}
	if _, err := book.selection(ctx, 2, false, region, box, 0); err != errSelectionImage {
		t.Fatal("image-only scan accepted without grant")
	}
	if _, err := book.selection(ctx, 3, true, region, box, 0); err == nil {
		t.Fatal("inserted page without PDF accepted")
	}
	if _, err := book.selection(ctx, 1, true, nil, box, 0); err == nil {
		t.Fatal("missing crop fell back to full page")
	}
}
