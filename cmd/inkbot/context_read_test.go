//go:build linux

package main

import (
	"bytes"
	"context"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func reviewChoice(scope string) contextSource {
	s := contextSource{Scope: scope, ID: fixtureUUID(1), Page: 1, Pages: 2, PageID: fixtureUUID(10000), Stamp: "chat:draft:view:grant"}
	if scope != "whole" {
		l, r, b := 0.5, 0.75, 0.25
		s.Region = &documentRegion{Left: &l, Top: new(float64), Right: &r, Bottom: &b}
		s.Viewport = &viewport{X: new(float64), Y: new(float64), Width: 351, Height: 468}
	}
	return s
}

func checkedContext(t *testing.T, root string, s contextSource, want *problem) reviewedContent {
	t.Helper()
	data, _, issue := readSavedContext(context.Background(), root, s)
	if issue != want || (issue != nil && (data.text != "" || data.png != nil || data.units != 0)) {
		t.Fatalf("unexpected review issue=%v want=%v, text bytes=%d, image bytes=%d", issue, want, len(data.text), len(data.png))
	}
	return data
}

func TestContextWholeNotebook(t *testing.T) {
	root := actionLibrary(t)
	s := reviewChoice("whole")
	// The source may literally contain the old excerpt marker. A preview
	// must preserve it and never rely on substring-based truncation checks.
	const literal = "東京\n[truncated]"
	prefix := "Page 1\n" + literal + "\n\nPage 2\n"
	long := strings.Repeat("a", maxContextText-len(prefix)-4) + "🖋"
	docNotebook(t, root, s.ID, "", "PRIVATE TITLE", literal, long)
	got := checkedContext(t, root, s, nil)
	if got.unit != "page" || got.units != 2 || got.text != prefix+long || len(got.text) != maxContextText || got.png != nil {
		t.Fatal("wrong complete notebook or label boundary")
	}
	for _, tooLong := range []string{long + "!", strings.Repeat("書", 30000)} {
		docNotebook(t, root, s.ID, "", "Notes", literal, tooLong)
		checkedContext(t, root, s, contextLimit)
	}
	// A missing, hidden, textless, or bad later page cannot leak a prefix.
	name := s.ID + "/" + fixtureUUID(10001) + ".rm"
	docWrite(t, root, name, v6Join([]byte(sceneHeader), v6Node(-1, 0), v6Text(v6Item(1, 0, 0, 0, "PRIVATE"))))
	checkedContext(t, root, s, contextMissingText)
	docWrite(t, root, name, []byte("PRIVATE invalid scene"))
	checkedContext(t, root, s, contextUnavailable)
	if err := os.Remove(filepath.Join(root, name)); err != nil {
		t.Fatal(err)
	}
	checkedContext(t, root, s, contextUnavailable)
	pages := make([]string, maxContextUnits+1)
	for i := range pages {
		pages[i] = "visible"
	}
	s.Pages = maxContextUnits
	docNotebook(t, root, s.ID, "", "Notes", pages[:s.Pages]...)
	if got := checkedContext(t, root, s, nil); got.units != 16 || !strings.HasSuffix(got.text, "Page 16\nvisible") {
		t.Fatal("unit limit lost its last page")
	}
	s.Pages++
	docNotebook(t, root, s.ID, "", "Notes", pages...)
	checkedContext(t, root, s, contextLimit)
}

func TestContextAreaAndBoxAreOnlySavedInk(t *testing.T) {
	root := selectedNotebook(t)
	name := fixtureUUID(1) + "/" + fixtureUUID(10000) + ".rm"
	page, err := os.ReadFile(filepath.Join(root, name))
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, name, v6Join(page, v6Text(v6Item(1, 0, 0, 0, "PRIVATE whole root text")),
		v6Line(2, -11, 15, 15, 0, -800, 200, -200, 200)))
	for _, scope := range []string{"area", "box"} {
		s := reviewChoice(scope)
		if got, _, issue := readSavedContext(context.Background(), root, s); issue == nil || got.text != "" || got.png != nil {
			t.Fatal("text-only crop substituted notebook text or an image")
		}
		s.Image = true
		got := checkedContext(t, root, s, nil)
		img, err := png.Decode(bytes.NewReader(got.png))
		if err != nil || got.text != "" || got.units != 1 || img.Bounds().Dx() != 703 || img.Bounds().Dy() != 937 {
			t.Fatal("unexpected saved crop", err)
		}
		if r, _, _, _ := img.At(100, 100).RGBA(); r != 0 {
			t.Fatal("missing selected ink")
		}
		if r, _, _, _ := img.At(0, 400).RGBA(); r != 65535 {
			t.Fatal("projected unselected ink onto crop edge")
		}
		s.PageID = fixtureUUID(10001)
		checkedContext(t, root, s, contextUnmapped)
		s.PageID, s.Pages = fixtureUUID(10000), 3
		checkedContext(t, root, s, contextUnmapped)
		s.Pages, s.Viewport.Width = 2, 350
		checkedContext(t, root, s, contextUnmapped)
	}
	// Vertically scrolled continuous notebook page: stroke below nominal height 1872.
	docWrite(t, root, name, v6Join(page, v6Line(2, -11, 20, 15, 0, 15, 2200, 120, 2200)))
	for _, scope := range []string{"area", "box"} {
		const hEff = 1872.0 + 1400.0
		l, top, r, bot := 0.5, 2100.0/hEff, 0.75, 2500.0/hEff
		aspect := hEff / 1404.0
		y := 2100.0
		s := reviewChoice(scope)
		s.Image = true
		s.Region = &documentRegion{Left: &l, Top: &top, Right: &r, Bottom: &bot}
		s.Viewport = &viewport{X: new(float64), Y: &y, Width: 351, Height: 400}
		checkedContext(t, root, s, contextUnmapped) // omitted pageAspect still fails closed
		s.PageAspect = &aspect
		got := checkedContext(t, root, s, nil)
		if got.text != "" || got.units != 1 || len(got.png) == 0 {
			t.Fatal("scrolled notebook review failed")
		}
		shrunk := 1620.0 / 2160.0
		s.PageAspect = &shrunk
		checkedContext(t, root, s, contextUnmapped)
	}
}

func TestContextLinearEPUB(t *testing.T) {
	root, s := actionLibrary(t), reviewChoice("whole")
	docWrite(t, root, s.ID+".content", []byte(`{"fileType":"epub"}`))
	copyFile := func(f *os.File) {
		t.Helper()
		data, err := io.ReadAll(io.NewSectionReader(f, 0, maxEPUBBytes))
		if err != nil {
			t.Fatal(err)
		}
		docWrite(t, root, s.ID+".epub", data)
	}
	const pkg = `<package><manifest><item id="a" media-type="text/html" href="a.xhtml"/><item id="b" media-type="text/html" href="b.xhtml"/></manifest><spine><itemref idref="b"/><itemref idref="a"/></spine></package>`
	book := func(opf string) *os.File {
		return epubFixture(t, epubMember{"META-INF/container.xml", epubTestContainer}, epubMember{"OPS/meta/book.opf", opf},
			epubMember{"OPS/meta/a.xhtml", `<html><body>Fin</body></html>`},
			epubMember{"OPS/meta/b.xhtml", `<html><body>初め<del>PRIVATE</del></body></html>`})
	}
	copyFile(book(pkg))
	got := checkedContext(t, root, s, nil)
	if got.unit != "chapter" || got.units != 2 || got.text != "Chapter 1\n初め\n\nChapter 2\nFin" || got.png != nil {
		t.Fatal("wrong linear spine or hidden text")
	}
	checkedContext(t, root, reviewChoice("area"), contextUnmapped)
	copyFile(book(strings.Replace(pkg, `idref="a"`, `idref="missing"`, 1)))
	checkedContext(t, root, s, contextUnavailable)
	copyFile(epubTestFile(t, `<html><body>`+strings.Repeat("🚩", 25000)+`</body></html>`))
	checkedContext(t, root, s, contextLimit)
	// No fallback from an existing but unreadable rendered companion.
	copyFile(book(pkg))
	docWrite(t, root, s.ID+".pdf", []byte("unavailable"))
	checkedContext(t, root, s, contextUnavailable)
}

func TestPDFContextReview(t *testing.T) {
	helper := os.Getenv("INKBOT_TEST_PDF_HELPER")
	if helper == "" {
		t.Skip("PDFium fixture under nix flake check")
	}
	ctx := context.Background()
	pdf, err := openPDFWithHelper(ctx, syntheticPDF(t), helper)
	if err != nil {
		t.Fatal(err)
	}
	s := reviewChoice("area")
	dir := t.TempDir()
	docWrite(t, dir, s.PageID+".rm", v6Join([]byte(sceneHeader), v6Text(v6Item(2, 0, 0, 0, "PRIVATE annotation"))))
	notes, err := libraryDirectory(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer notes.Close()
	book := &savedBook{kind: "pdf", pdf: pdf, pages: []savedPage{{s.PageID, 1}, {fixtureUUID(10001), 3}}, notes: notes}
	*s.Region.Left, *s.Region.Right, *s.Region.Bottom = 0, 0.44, 0.5
	for _, s.Image = range []bool{false, true} {
		got, issue := book.review(ctx, s, 2)
		if issue != nil || got.text != "UPPER Résumé" || (got.png != nil) != s.Image {
			t.Fatal("wrong area, unsolicited crop or unselected annotation", issue)
		}
	}
	s = reviewChoice("whole")
	got, issue := book.review(ctx, s, 2)
	if issue != nil || got.units != 2 || !strings.Contains(got.text, "LOWER") || strings.Contains(got.text, "PRIVATE") || got.png != nil {
		t.Fatal("whole text did not follow page map or included annotations", issue)
	}
	for _, physical := range []int{0, 2, 99} {
		book.pages[1].physical = physical
		if partial, issue := book.review(ctx, s, 2); issue == nil || partial.text != "" || partial.png != nil {
			t.Fatal("accepted inserted, scan-only, or missing physical page")
		}
	}
}
