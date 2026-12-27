//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image/png"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"testing"
	"unicode/utf8"
)

func fixtureUUID(i int) string { return fmt.Sprintf("%08x-bbaa-4000-9056-000000000001", i) }

func docWrite(t *testing.T, root, name string, data []byte) {
	t.Helper()
	p := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(p), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, data, 0600); err != nil {
		t.Fatal(err)
	}
}

func docMetadata(t *testing.T, root, id, parent, name, kind string) {
	t.Helper()
	raw, err := json.Marshal(map[string]string{"parent": parent, "visibleName": name, "type": kind})
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, id+".metadata", raw)
}

func docNotebook(t *testing.T, root, id, parent, title string, texts ...string) {
	t.Helper()
	docMetadata(t, root, id, parent, title, "DocumentType")
	var pages []string
	for n, text := range texts {
		page := fixtureUUID(10000 + n)
		pages = append(pages, page)
		if text == "" {
			continue
		}
		data := v6Join([]byte(sceneHeader), v6Text(v6Item(16, 0, 0, 0, text)))
		docWrite(t, root, id+"/"+page+".rm", data)
	}
	raw, _ := json.Marshal(map[string]any{"fileType": "notebook", "pages": pages})
	docWrite(t, root, id+".content", raw)
}

func documentTurn(t *testing.T, root string, request documentRequest, page int) *documentTools {
	t.Helper()
	tools, err := newDocumentTools(context.Background(), root, &request, &pageContext{Page: &page})
	if err != nil || tools == nil {
		t.Fatalf("cannot open fixture: %v", err)
	}
	return tools
}

func docCall(t *testing.T, tools *documentTools, name string, args string) []block {
	t.Helper()
	result := tools.call(context.Background(), name, json.RawMessage(args))
	if len(result) == 0 || result[0].Type != "text" || result[0].Text == "" {
		t.Fatalf("no tool result")
	}
	if strings.Contains(result[0].Text, tools.root) || documentUUID.MatchString(result[0].Text) {
		t.Fatal("storage path or UUID exposed")
	}
	return result
}

func TestDocumentActiveScope(t *testing.T) {
	root := t.TempDir()
	id, other, folder := fixtureUUID(1), fixtureUUID(2), fixtureUUID(3)
	docMetadata(t, root, folder, "", "Plans", "CollectionType")
	docMetadata(t, root, id, folder, "Café", "DocumentType")
	docNotebook(t, root, other, "", "Café", "private other book")
	tools := documentTurn(t, root, documentRequest{ID: "{" + strings.ToUpper(id) + "}", PageID: fixtureUUID(10001)}, 2)
	if tools.location() != "Plans/Café" || len(tools.sources()) != 0 {
		t.Fatal("expected only virtual path on construction")
	}
	// No .content or page existed at turn creation. Reads must use the saved
	// page on demand and only the exact active ID, never a same-named item.
	docNotebook(t, root, id, folder, "Café", "First", "Résumé 東京")
	got := docCall(t, tools, "read_document", `{"ref":"current","page":0}`)
	if len(got) != 1 || !strings.Contains(got[0].Text, "Résumé 東京") || strings.Contains(got[0].Text, "First") {
		t.Fatal(got[0].Text)
	}
	if !slices.Equal(tools.sources(), []string{"Plans/Café · page 2"}) {
		t.Fatal(tools.sources())
	}
	for _, a := range []string{`{"ref":"` + other + `","page":1}`, `{"ref":"../book","page":1}`, `{"ref":"current","page":1,"path":"/wrong"}`, `{"ref":"current","page":1,"image":true}`} {
		got := docCall(t, tools, "read_document", a)
		if len(got) != 1 || strings.Contains(got[0].Text, "First") || strings.Contains(got[0].Text, "private") {
			t.Fatal("invalid request read content")
		}
	}
	if got := docCall(t, tools, "search_documents", `{"query":"private"}`); strings.Contains(got[0].Text, "private") {
		t.Fatal("searched other documents")
	}
	if len(tools.sources()) != 1 {
		t.Fatal("rejections added sources")
	}
}

func TestDocumentMapping(t *testing.T) {
	a, b, c := fixtureUUID(1), fixtureUUID(2), fixtureUUID(3)
	for _, tc := range []struct {
		name, raw string
		want      []savedPage
	}{
		{"clock-order", `{"originalPageCount":3,"cPages":{"pages":[` +
			`{"id":"` + a + `","idx":{"value":"bc"},"redir":{"value":0}},` +
			`{"id":"` + b + `","idx":{"value":"ba"},"redir":{"value":2},"deleted":{"value":0}},` +
			`{"id":"` + c + `","idx":{"value":"bb"}},` +
			`{"deleted":{"value":1},"redir":{"value":1}}]}}`, []savedPage{{b, 3}, {c, 0}, {a, 1}}},
		{"legacy", `{"pages":["` + a + `","` + b + `","` + c + `"],"redirectionPageMap":[1,-1,0]}`, []savedPage{{a, 2}, {b, 0}, {c, 1}}},
		{"identity", `{"pageCount":2}`, []savedPage{{"", 1}, {"", 2}}},
		{"only-insertions", `{"redirectionPageMap":[0],"cPages":{"pages":[{"id":"` + a + `"}]}}`, []savedPage{{a, 0}}},
		{"null-index", `{"pageCount":1,"redirectionPageMap":[null]}`, nil},
		{"mismatched-index", `{"pageCount":2,"redirectionPageMap":[0]}`, nil},
		{"invalid-id", `{"pages":["../outside"]}`, nil},
		{"duplicate", `{"pages":["` + a + `","` + a + `"]}`, nil},
		{"deleted-only", `{"pageCount":1,"cPages":{"pages":[{"id":"` + a + `","deleted":true}]}}`, nil},
		{"bad-index", `{"pageCount":1,"redirectionPageMap":[-4]}`, nil},
		{"bad-size", `{"pageCount":123456}`, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var c savedContent
			if err := json.Unmarshal([]byte(tc.raw), &c); err != nil {
				t.Fatal(err)
			}
			got, err := c.pageMap()
			if (err != nil) != (tc.want == nil) || !slices.Equal(got, tc.want) {
				t.Fatalf("pages=%v err=%v", got, err)
			}
		})
	}
}

func TestDocumentChapterFallback(t *testing.T) {
	root, id := t.TempDir(), fixtureUUID(1)
	docMetadata(t, root, id, "", "Prose", "DocumentType")
	docWrite(t, root, id+".content", []byte(`{"fileType":"epub","pageCount":20}`))
	file := epubTestFile(t, `<html><body><p>Text in the spine.</p></body></html>`)
	if err := os.Rename(file.Name(), filepath.Join(root, id+".epub")); err != nil {
		t.Fatal(err)
	}
	tools := documentTurn(t, root, documentRequest{ID: id}, 8)
	if text := docCall(t, tools, "read_document", `{"ref":"current","page":0}`)[0].Text; strings.Contains(text, "spine") || !strings.Contains(text, "chapter") {
		t.Fatal(text)
	}
	if text := docCall(t, tools, "read_document", `{"ref":"current","page":1}`)[0].Text; !strings.Contains(text, "Text in the spine") || !strings.Contains(text, "not a tablet page") {
		t.Fatal(text)
	}
	if !slices.Equal(tools.sources(), []string{"Prose · chapter 1"}) {
		t.Fatal(tools.sources())
	}
	// When a rendered companion exists, never match chapter numbers to pages.
	docWrite(t, root, id+".pdf", []byte("synthetic companion"))
	if text := docCall(t, tools, "read_document", `{"ref":"current","page":1}`)[0].Text; strings.Contains(text, "spine") || !strings.Contains(text, "PDF") {
		t.Fatal(text)
	}
}

func TestDocumentMappedPDFAndAnnotations(t *testing.T) {
	helper := os.Getenv("INKBOT_TEST_PDF_HELPER")
	if helper == "" {
		t.Skip("real PDFium runs under nix flake check on Linux")
	}
	ctx := context.Background()
	pdf, err := openPDFWithHelper(ctx, syntheticPDF(t), helper)
	if err != nil {
		t.Fatal(err)
	}
	root, id := t.TempDir(), fixtureUUID(4)
	docWrite(t, root, id+".rm", v6Join([]byte(sceneHeader), v6Text(v6Item(16, 0, 0, 0, "Written note")), v6Group(-1, -11, -13, 1), v6Line(2, -11, 10, 15, 0, 0, 0, 35, 12)))
	dir, err := libraryDirectory(root)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	b := savedBook{kind: "pdf", pdf: pdf, notes: dir, pages: []savedPage{{id, 0}, {id, 1}, {"", 2}}}
	insert := b.excerpt(ctx, 1, false, nil)
	if insert.text != "Written note" || len(insert.images) != 0 {
		t.Fatal("inserted note exposed PDF")
	}
	crop := b.excerpt(ctx, 2, true, &pdfRegion{Left: 0, Top: 0, Right: 0.44, Bottom: 0.5})
	if !strings.Contains(crop.text, "UPPER Résumé") || strings.Contains(crop.text, "OFFSCREEN") || strings.Contains(crop.text, "LOWER") || !strings.Contains(crop.text, "Written note") || len(crop.images) != 2 {
		t.Fatal("incorrect focused PDF plus notes", crop.text)
	}
	wide := b.excerpt(ctx, 2, false, nil)
	if !strings.Contains(wide.text, "OFFSCREEN") || !strings.Contains(wide.text, "LOWER") || len(wide.images) != 0 {
		t.Fatal("full text page expected")
	}
	scan := b.excerpt(ctx, 3, true, nil)
	if scan.text != "" || len(scan.images) != 1 {
		t.Fatal("scan did not render")
	}
}

func TestDocumentImagesAndAliases(t *testing.T) {
	root := t.TempDir()
	id := fixtureUUID(1)
	docNotebook(t, root, id, "", "Sketches", "placeholder")
	docWrite(t, root, id+"/"+fixtureUUID(10000)+".rm", v6Join([]byte(sceneHeader), v6Group(-1, -11, -13, 1), v6Line(2, -11, 10, 15, 0, 0, 0, 35, 12)))
	req := documentRequest{Library: true, Images: true}
	tools := documentTurn(t, root, req, 0)
	got := docCall(t, tools, "search_documents", `{"query":"sketches"}`)
	m := regexp.MustCompile(`"ref":"(doc_[a-f0-9]{16})"`).FindStringSubmatch(got[0].Text)
	if len(got) != 1 || len(m) != 2 || len(tools.sources()) != 0 {
		t.Fatal("handwriting title was not found, or search read pixels")
	}
	args := `{"ref":"` + m[1] + `","page":1,"image":true}`
	got = docCall(t, tools, "read_document", args)
	if len(got) != 2 || got[1].Type != "image" || got[1].Source == nil {
		t.Fatal(got[0].Text)
	}
	if _, err := png.Decode(bytes.NewReader(got[1].Source.Data)); err != nil {
		t.Fatal(err)
	}
	if len(tools.sources()) != 1 || len(docCall(t, tools, "read_document", args)) != 1 {
		t.Fatal("image permission reused")
	}
	next := documentTurn(t, root, req, 0)
	if len(docCall(t, next, "read_document", args)) != 1 || len(next.sources()) != 0 {
		t.Fatal("old search reference reused")
	}
	for _, images := range []bool{false, true} {
		active := documentTurn(t, root, documentRequest{ID: id, Images: images}, 1)
		if len(docCall(t, active, "read_document", `{"ref":"current","page":0}`)) != 1 {
			t.Fatal("implicit rendering")
		}
		got := docCall(t, active, "read_document", `{"ref":"current","page":0,"image":true}`)
		if (len(got) == 2) != images {
			t.Fatal("wrong image permission")
		}
	}
}

func TestDocumentSearchCoverage(t *testing.T) {
	root := t.TempDir()
	lastID := func() string {
		f, err := os.Open(root)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		names, err := f.Readdirnames(-1)
		if err != nil {
			t.Fatal(err)
		}
		for i := len(names) - 1; i >= 0; i-- {
			if id, ok := strings.CutSuffix(names[i], ".metadata"); ok {
				return id
			}
		}
		t.Fatal("no documents")
		return ""
	}
	pages := make([]string, 9)
	pages[0] = "Unrelated"
	for i := 1; i <= 12; i++ {
		docNotebook(t, root, fixtureUUID(i), "", fmt.Sprintf("Notebook %d", i), pages...)
	}
	pages[8] = "new café passage on last page"
	docNotebook(t, root, lastID(), "", "Notebook with a match", pages...)
	tools := documentTurn(t, root, documentRequest{Library: true}, 0)
	if text := docCall(t, tools, "search_documents", `{"query":"CAFÉ"}`)[0].Text; !strings.Contains(text, "last page") || !strings.Contains(text, `"page":9`) {
		t.Fatal(text)
	}
	// A late exact title must outrank early partial matches, including
	// folders where only the name (not the page text) contains the query.
	for i := 13; i <= 320; i++ {
		docMetadata(t, root, fixtureUUID(i), "", "Notebook cloud placeholder", "DocumentType")
	}
	docNotebook(t, root, lastID(), "", "Notebook", "other")
	text := docCall(t, tools, "search_documents", `{"query":"Notebook"}`)[0].Text
	if !strings.Contains(text, `"path":"Notebook"`) || strings.Contains(text, "placeholder") {
		t.Fatal(text)
	}
	if got := docCall(t, tools, "search_documents", `{"query":"Notebook"}`)[0].Text; !strings.Contains(got, "limit") {
		t.Fatal("search budget")
	}
}

func TestDocumentResumeAndSourceLabels(t *testing.T) {
	root := t.TempDir()
	pages := make([]string, maxSearchPages+1)
	pages[maxSearchPages] = "rare last phrase"
	id := fixtureUUID(1)
	docNotebook(t, root, id, "", "Index", pages...)
	tools := documentTurn(t, root, documentRequest{ID: id}, 1)
	for _, want := range []bool{false, true} {
		got := docCall(t, tools, "search_documents", `{"query":"rare last"}`)
		if strings.Contains(got[0].Text, "rare last phrase") != want {
			t.Fatal(got[0].Text)
		}
	}
	for i := 2; i <= 3; i++ {
		docNotebook(t, root, fixtureUUID(i), "", strings.Repeat("名", 210), "same paragraph")
	}
	all := documentTurn(t, root, documentRequest{Library: true}, 0)
	docCall(t, all, "search_documents", `{"query":"same paragraph"}`)
	labels := all.sources()
	if len(labels) != 2 || labels[0] == labels[1] || utf8.RuneCountInString(labels[1]) > 180 {
		t.Fatalf("ambiguous sources: %v", labels)
	}
}

func TestDocumentBudgetsAndRevalidation(t *testing.T) {
	parent := t.TempDir()
	root, id := filepath.Join(parent, "library"), fixtureUUID(1)
	docNotebook(t, root, id, "", "Plan "+id+"/Draft", strings.Repeat("界", 3000)+"private tail")
	req := documentRequest{ID: id}
	tools := documentTurn(t, root, req, 1)
	if documentUUID.MatchString(tools.location()) || strings.Contains(tools.location(), "/") {
		t.Fatal("unsafe display path")
	}
	const args = `{"ref":"current","page":0}`
	for i := 0; i < maxDocumentCalls; i++ {
		text := docCall(t, tools, "read_document", args)[0].Text
		if !utf8.ValidString(text) || !strings.Contains(text, "[truncated]") || strings.Contains(text, "private tail") || len(text) > 4800 {
			t.Fatal("excerpt not bounded")
		}
	}
	if len(tools.sources()) != 1 || !strings.Contains(docCall(t, tools, "read_document", args)[0].Text, "limit") {
		t.Fatal("call/source budget")
	}
	tools = documentTurn(t, root, req, 1)
	c, cancel := context.WithCancel(context.Background())
	cancel()
	if b := tools.call(c, "read_document", json.RawMessage(args)); strings.Contains(b[0].Text, "界") {
		t.Fatal("canceled read")
	}
	if err := os.Rename(root, filepath.Join(parent, "before")); err != nil {
		t.Fatal(err)
	}
	docNotebook(t, root, id, "", "Plan "+id+"/Draft", "unrelated replacement")
	if text := docCall(t, tools, "read_document", args)[0].Text; !strings.Contains(text, "changed") {
		t.Fatal("read a replacement library")
	}
	tools = documentTurn(t, root, req, 1)
	docMetadata(t, root, id, "trash", "Plan "+id+"/Draft", "DocumentType")
	if text := docCall(t, tools, "read_document", args)[0].Text; !strings.Contains(text, "changed") {
		t.Fatal("read after deletion")
	}
}

func TestDocumentRejectUnsafe(t *testing.T) {
	root := t.TempDir()
	ctx := context.Background()
	id := fixtureUUID(1)
	if !documentLibraryAvailable(root) || documentLibraryAvailable(root+"/missing") {
		t.Fatal("directory probe")
	}
	for _, raw := range []string{`{"id":"../folder"}`, `{"id":"` + id + `","pageId":"bad"}`, `{"region":{"top":0,"bottom":1,"right":1}}`, `{"region":{"top":0,"bottom":2,"left":0,"right":1}}`} {
		var req documentRequest
		if err := json.Unmarshal([]byte(raw), &req); err != nil {
			t.Fatal(err)
		}
		if got, err := newDocumentTools(ctx, root, &req, nil); err == nil || got != nil {
			t.Fatal("malformed scope allowed")
		}
	}
	if got, err := newDocumentTools(ctx, root, nil, nil); got != nil || err != nil {
		t.Fatal("unexpected default access")
	}
	for _, parent := range []string{"trash", id, "../../", fixtureUUID(42)} {
		docMetadata(t, root, id, parent, "Private", "DocumentType")
		if got, err := newDocumentTools(ctx, root, &documentRequest{ID: id}, nil); got != nil || err != nil {
			t.Fatal("invalid ancestor accepted")
		}
	}
	outside := t.TempDir()
	docNotebook(t, outside, id, "", "Secret", "Must not leak")
	if err := os.Symlink(outside, filepath.Join(root, "link")); err != nil {
		t.Fatal(err)
	}
	if documentLibraryAvailable(filepath.Join(root, "link")) {
		t.Fatal("linked directory accepted")
	}
	docNotebook(t, root, id, "", "Local", "Public")
	active := documentTurn(t, root, documentRequest{ID: id, PageID: fixtureUUID(42)}, 1)
	if result := docCall(t, active, "read_document", `{"ref":"current","page":0}`); strings.Contains(result[0].Text, "Public") {
		t.Fatal("stale page returned")
	}
	active = documentTurn(t, root, documentRequest{ID: id}, 1)
	name := filepath.Join(id, fixtureUUID(10000)+".rm")
	for _, link := range []func(string, string) error{os.Symlink, os.Link, func(_, dest string) error { return syscall.Mkfifo(dest, 0600) }} {
		if err := os.Remove(filepath.Join(root, name)); err != nil {
			t.Fatal(err)
		}
		if err := link(filepath.Join(outside, name), filepath.Join(root, name)); err != nil {
			t.Fatal(err)
		}
		text := docCall(t, active, "read_document", `{"ref":"current","page":0}`)[0].Text
		if strings.Contains(text, "Must not leak") || len(active.sources()) != 0 {
			t.Fatal("read through unsafe file")
		}
	}
}
