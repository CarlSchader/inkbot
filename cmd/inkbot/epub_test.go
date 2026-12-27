package main

import (
	"archive/zip"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"strings"
	"testing"
	"unicode/utf8"
)

type epubMember struct{ name, data string }

const epubTestContainer = `<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
<rootfiles><rootfile full-path="OPS/meta/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`

const epubTestPackage = `<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
<manifest><item id="one" media-type="application/xhtml+xml" href="../text/one%20chapter.xhtml#title"/></manifest>
<spine><itemref idref="one"/></spine></package>`

func epubFixture(t *testing.T, members ...epubMember) *os.File {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "book-*.epub")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	w := zip.NewWriter(f)
	for _, m := range append([]epubMember{{"mimetype", "application/epub+zip"}}, members...) {
		method := uint16(zip.Deflate)
		if m.name == "mimetype" || m.name == "cover.img" {
			method = zip.Store
		}
		entry, err := w.CreateHeader(&zip.FileHeader{Name: m.name, Method: method})
		if err != nil {
			t.Fatal(err)
		}
		if _, err = io.WriteString(entry, m.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return f
}

func epubTestFile(t *testing.T, chapter string) *os.File {
	t.Helper()
	return epubFixture(t, epubMember{"META-INF/container.xml", epubTestContainer},
		epubMember{"OPS/meta/book.opf", epubTestPackage}, epubMember{"OPS/text/one chapter.xhtml", chapter})
}

func TestEPUBSpineAndXHTML(t *testing.T) {
	ctx := context.Background()
	const packageXML = `<package xmlns="http://www.idpf.org/2007/opf"><metadata><title>PRIVATE</title></metadata><manifest>
	<item id="last" href="../text/z.xhtml" media-type="application/xhtml+xml"/>
	<item id="first" href="../text/one%20chapter.xhtml#title" media-type="application/xhtml+xml"/>
	<item id="nonlinear" href="../text/notes.xhtml" media-type="application/xhtml+xml"/>
	<item id="unsupported" href="../text/notes.xhtml" media-type="image/svg+xml"/>
	<item id="remote" href="https://example.invalid/PRIVATE" media-type="application/xhtml+xml"/>
	</manifest><spine><itemref idref="first"/><itemref idref="nonlinear" linear="no"/>
	<itemref idref="unsupported"/><itemref idref="absent"/><itemref idref="remote"/><itemref idref="last"/></spine></package>`
	const first = `<?xml version="1.0"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml">
	<head><title>PRIVATE</title></head><body><h1 id="title">Café&nbsp;東京</h1>
	<p>co<em>öper</em>ate &amp; <span>🤝</span>!</p><p>A<br/>B</p>
	<table><tr><td>one</td><td>two</td></tr></table>
	<style>PRIVATE</style><script>PRIVATE</script><del>PRIVATE</del><s>PRIVATE</s>
	<p hidden="hidden">PRIVATE <i>PRIVATE</i></p><div aria-hidden="TRUE">PRIVATE</div>
	<p style="display: none !important;">PRIVATE</p><span style="visibility: hidden">PRIVATE</span>
	<div class="chapter visually-hidden">PRIVATE</div>
	<svg xmlns="http://www.w3.org/2000/svg"><text>PRIVATE</text></svg><template>PRIVATE</template>
	<p>Last&#x202e; line.</p></body></html>`
	f := epubFixture(t, epubMember{"META-INF/container.xml", epubTestContainer}, epubMember{"OPS/meta/book.opf", packageXML},
		epubMember{"OPS/text/z.xhtml", `<html><body>終わり</body></html>`}, epubMember{"OPS/text/notes.xhtml", `<html><body>PRIVATE</body></html>`},
		epubMember{"OPS/text/one chapter.xhtml", first}, epubMember{"cover.img", strings.Repeat("x", maxEPUBIndex+100000)})
	b, err := openEPUB(ctx, f)
	if err != nil || b.chapterCount() != 5 {
		t.Fatalf("book=%v err=%v", b, err)
	}
	for n, expected := range map[int]string{5: "終わり", 1: "Café 東京\ncoöperate & 🤝!\nA\nB\none two\nLast line."} {
		if got, err := b.readChapter(ctx, n); err != nil || got != expected {
			t.Errorf("chapter %d text=%q err=%v", n, got, err)
		}
	}
	for _, n := range []int{-1, 0, 2, 3, 4, 6} {
		if got, err := b.readChapter(ctx, n); err == nil || got != "" || strings.Contains(err.Error(), "PRIVATE") {
			t.Errorf("unexpected chapter %d: %q %v", n, got, err)
		}
	}
}

func TestEPUBLargeDirectory(t *testing.T) {
	// A real archive can have a central directory larger than the maximum
	// ZIP comment. Exercise the bounded second metadata read.
	members := []epubMember{{"META-INF/container.xml", epubTestContainer}, {"OPS/meta/book.opf", epubTestPackage},
		{"OPS/text/one chapter.xhtml", `<html><body>Only chapter</body></html>`}}
	for i := range 90 {
		members = append(members, epubMember{strings.Repeat("x", 770+i), ""})
	}
	ctx := context.Background()
	b, err := openEPUB(ctx, epubFixture(t, members...))
	if err != nil {
		t.Fatal(err)
	}
	if got, err := b.readChapter(ctx, 1); got != "Only chapter" || err != nil {
		t.Fatalf("text=%q err=%v", got, err)
	}
}

func TestEPUBRejectMalformedMetadata(t *testing.T) {
	container := epubMember{"META-INF/container.xml", epubTestContainer}
	opf := epubMember{"OPS/meta/book.opf", epubTestPackage}
	for name, members := range map[string][]epubMember{
		"no container": {opf}, "missing package": {container}, "duplicate entry": {container, opf, opf},
		"bad container":       {{container.name, `<container><rootfiles><rootfile full-path="OPS/meta/book.opf"/></rootfiles>`}, opf},
		"outside archive":     {{container.name, strings.Replace(container.data, "OPS/meta", "../../OPS/meta", 1)}, opf},
		"external URI":        {{container.name, strings.Replace(container.data, "OPS/meta", "file:///PRIVATE", 1)}, opf},
		"invalid zip path":    {container, opf, {"../PRIVATE", "not a book"}},
		"foreign manifest":    {container, {opf.name, strings.Replace(opf.data, "<manifest>", `<manifest xmlns="urn:foreign">`, 1)}},
		"ambiguous base":      {container, {opf.name, strings.Replace(opf.data, "<manifest>", `<manifest xml:base="file:///PRIVATE/">`, 1)}},
		"duplicate href":      {container, {opf.name, strings.Replace(opf.data, "href=", `href="PRIVATE" href=`, 1)}},
		"second spine":        {container, {opf.name, strings.Replace(opf.data, "<spine>", `<spine/><spine>`, 1)}},
		"no linear items":     {container, {opf.name, strings.Replace(opf.data, "idref", `linear="no" idref`, 1)}},
		"missing manifest":    {container, {opf.name, `<package><spine><itemref idref="one"/></spine></package>`}},
		"wrong structure":     {container, {opf.name, `<package><metadata><manifest><item id="one"/></manifest></metadata></package>`}},
		"oversized container": {{container.name, strings.Repeat(" ", 65536) + container.data}, opf},
	} {
		t.Run(name, func(t *testing.T) {
			if b, err := openEPUB(context.Background(), epubFixture(t, members...)); err == nil || b != nil || strings.Contains(err.Error(), "PRIVATE") {
				t.Fatalf("book=%v err=%v", b, err)
			}
		})
	}
}

func TestEPUBChapterAndWorkLimits(t *testing.T) {
	ctx := context.Background()
	for name, content := range map[string]string{
		"malformed": `<html><body>PRIVATE</html>`, "two roots": `<html><body>PRIVATE</body></html><html/>`,
		"only deleted": `<html><body><del>PRIVATE</del></body></html>`, "no body": `<html>PRIVATE</html>`,
		"unknown entity":  `<!DOCTYPE html [<!ENTITY private SYSTEM "file:///PRIVATE">]><html><body>&private;</body></html>`,
		"too deep":        `<html><body>` + strings.Repeat("<div>", 100) + "PRIVATE" + strings.Repeat("</div>", 100) + `</body></html>`,
		"giant tag":       `<html><body><p id="` + strings.Repeat("a", 129<<10) + `">PRIVATE</p></body></html>`,
		"too many tokens": `<html><body>PRIVATE` + strings.Repeat(`<br/>`, 75000) + `</body></html>`,
		"inflation limit": `<html><body>` + strings.Repeat("x", maxEPUBChapter) + `</body></html>`,
	} {
		t.Run(name, func(t *testing.T) {
			b, err := openEPUB(ctx, epubTestFile(t, content))
			if err != nil {
				t.Fatalf("opening should not parse chapters: %v", err)
			}
			if text, err := b.readChapter(ctx, 1); err == nil || text != "" || strings.Contains(err.Error(), "PRIVATE") {
				t.Fatalf("text bytes=%d err=%v", len(text), err)
			}
		})
	}
	f := epubTestFile(t, `<html><body>`+strings.Repeat("📖", 20000)+`</body></html>`)
	b, err := openEPUB(ctx, f)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := b.readChapter(ctx, 1); err != nil || !utf8.ValidString(got) || len(got) > 65536 || !strings.HasSuffix(got, "\n[truncated]") {
		t.Fatalf("truncation: bytes=%d err=%v", len(got), err)
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := openEPUB(canceled, f); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if _, err := b.readChapter(canceled, 1); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteAt(binary.LittleEndian.AppendUint16(nil, maxEPUBEntries+1), size-22+10); err != nil {
		t.Fatal(err)
	}
	if _, err := openEPUB(ctx, f); !errors.Is(err, errEPUBLimit) {
		t.Fatalf("directory limit: %v", err)
	}
	if err := f.Truncate(maxEPUBBytes + 1); err != nil {
		t.Fatal(err)
	}
	if _, err := openEPUB(ctx, f); !errors.Is(err, errEPUBLimit) {
		t.Fatalf("file limit: %v", err)
	}
}
