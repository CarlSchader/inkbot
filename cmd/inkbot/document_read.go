package main

import (
	"bytes"
	"context"
	"image/png"
	"os"
	"strings"
	"unicode/utf8"
)

// Source parsers receive already-open descriptors, never paths. A book is
// only alive for a single read or for its bounded portion of one search.
type savedBook struct {
	kind        string
	pages       []savedPage
	file, notes *os.File
	pdf         *pdfBook
	epub        *epubBook
}

func (b *savedBook) close() {
	if b.file != nil {
		b.file.Close()
	}
	if b.notes != nil {
		b.notes.Close()
	}
}

func openSavedBook(dir *os.File, id string) (*savedBook, error) {
	var c savedContent
	if libraryJSON(dir, id+".content", 2<<20, &c) != nil {
		return nil, errSavedDocument
	}
	pages, err := c.pageMap()
	if err != nil {
		return nil, err
	}
	b := &savedBook{kind: c.FileType, pages: pages}
	switch c.FileType {
	case "notebook":
		if len(pages) == 0 {
			return nil, errSavedDocument
		}
	case "pdf", "epub":
		// xochitl's rendered companion PDF, not an EPUB chapter index,
		// matches the pagination of the open book.
		b.file, err = libraryChild(dir, id+".pdf", false)
		if err == nil {
			b.kind = "pdf"
		} else if c.FileType == "epub" && os.IsNotExist(err) {
			b.file, err = libraryChild(dir, id+".epub", false)
		}
		if err != nil {
			return nil, errSavedDocument
		}
		if info, err := b.file.Stat(); err != nil || info.Size() <= 0 || info.Size() > 256<<20 {
			b.close()
			return nil, errSavedDocument
		}
	default:
		return nil, errSavedDocument
	}
	b.notes, _ = libraryChild(dir, id, true)
	if b.kind == "notebook" && b.notes == nil {
		return nil, errSavedDocument
	}
	return b, nil
}

func (b *savedBook) scene(n int) *os.File {
	if n < 1 || n > len(b.pages) || b.notes == nil || b.pages[n-1].id == "" {
		return nil
	}
	f, _ := libraryChild(b.notes, b.pages[n-1].id+".rm", false)
	return f
}

func (b *savedBook) load(ctx context.Context) int {
	switch b.kind {
	case "pdf":
		p, err := openPDF(ctx, b.file)
		if err == nil {
			b.pdf = p
			if len(b.pages) == 0 && p.pageCount() <= maxDocumentPages {
				for n := 1; n <= p.pageCount(); n++ {
					b.pages = append(b.pages, savedPage{physical: n})
				}
			}
		}
	case "epub":
		e, err := openEPUB(ctx, b.file)
		if err != nil {
			return 0
		}
		b.epub = e
		return e.chapterCount()
	}
	return len(b.pages)
}

func (b *savedBook) unit() string {
	if b.kind == "epub" {
		return "chapter"
	}
	return "page"
}

type savedExcerpt struct {
	text, note string
	images     [][]byte
	labels     []string
}

func (e *savedExcerpt) addImage(data []byte, label string) {
	remaining := maxPageBytes
	for _, previous := range e.images {
		remaining -= len(previous)
	}
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil || len(data) > remaining || cfg.Width > 1536 || cfg.Height > 1536 {
		e.note += " Image unavailable or too large."
		return
	}
	e.images = append(e.images, data)
	e.labels = append(e.labels, label)
}

func (b *savedBook) excerpt(ctx context.Context, n int, render bool, focus *pdfRegion) savedExcerpt {
	var out savedExcerpt
	if b.kind == "epub" {
		out.note = "Linear EPUB chapter, not a tablet page. No rendered companion PDF."
		if text, err := b.epub.readChapter(ctx, n); err == nil {
			out.text = text
		} else {
			out.note += " Chapter unavailable."
		}
		return out
	}
	out.note = "Full saved page (bounded excerpt), not the exact live viewport."
	page := b.pages[n-1]
	if b.kind == "pdf" && page.physical > 0 {
		if b.pdf == nil || page.physical > b.pdf.pageCount() {
			out.note += " PDF reader or source page unavailable."
		} else {
			var text string
			var image []byte
			var err error
			label := "Saved PDF page"
			if focus != nil {
				text, image, err = b.pdf.readRegion(ctx, page.physical, render, focus)
				out.note = "Saved PDF viewport; any annotations are separate, from the saved page."
				label = "Saved PDF viewport"
			} else {
				text, image, err = b.pdf.readPage(ctx, page.physical, render)
			}
			if err != nil {
				out.note += " PDF page could not be fully read."
			}
			out.text = text
			if render && len(image) > 0 {
				out.addImage(image, label)
			}
		}
	}
	if f := b.scene(n); f != nil {
		defer f.Close()
		text, image, err := readScene(ctx, f, render)
		if err != nil {
			out.note += " Unsupported or incomplete saved notes."
		}
		if text != "" {
			if out.text != "" {
				out.text += "\n[Saved annotations]\n"
			}
			out.text += text
		}
		if render && len(image) > 0 {
			out.addImage(image, "Saved handwriting (separate layer)")
		}
	}
	return out
}

func (t *documentTools) read(ctx context.Context, dir *os.File, entry libraryEntry, ref string, n int, render bool) []block {
	b, err := openSavedBook(dir, entry.id)
	if err != nil {
		return documentError("Document is not available locally or uses an unsupported format.")
	}
	defer b.close()
	count := b.load(ctx)
	atPosition := n == 0
	if atPosition {
		if b.kind == "epub" {
			return documentError("No reliable EPUB page mapping. Search or use a positive linear chapter number as page.")
		}
		n = t.page
	}
	if count == 0 && b.kind == "pdf" {
		return documentError("PDF reader unavailable or this document is unsupported.")
	}
	if n < 1 || n > count || ctx.Err() != nil {
		return documentError("Saved page or chapter unavailable.")
	}
	var focus *pdfRegion
	if ref == "current" && n == t.page && b.kind != "epub" {
		if t.pageID != "" && b.pages[n-1].id != t.pageID {
			return documentError("The saved page does not match the open page. Save it and ask again.")
		}
		// A positive page is an explicit wider read, even of the same page.
		if atPosition {
			focus = t.focus
		}
	}
	e := b.excerpt(ctx, n, render, focus)
	if ctx.Err() != nil {
		return documentError("Saved page read timed out.")
	}
	return t.deliver(entry, ref, b.unit(), n, render, e)
}

func (t *documentTools) deliver(entry libraryEntry, ref, unit string, n int, render bool, e savedExcerpt) []block {
	text := strings.TrimSpace(e.text)
	if render && len(e.images) == 0 {
		e.note += " No saved image was available."
	}
	if text == "" && len(e.images) == 0 {
		if !render {
			e.note += " Handwriting and scans need image permission."
		}
		return documentError(e.note + " No readable saved text returned.")
	}
	if !t.credit(entry, unit, n) {
		return documentError("Source limit reached for this question.")
	}
	// Leave room for source labels and other tool results on this turn.
	if len(text) > 4096 {
		end := 4096
		for !utf8.RuneStart(text[end]) {
			end--
		}
		text = text[:end] + "\n[truncated]"
	}
	result := documentData(documentHit{Ref: ref, Path: pathTail(entry.path, maxSourceRunes), Unit: unit, Page: n, Text: text, Note: e.note, Images: e.labels})
	for _, img := range e.images {
		result = append(result, imageBlock(img))
	}
	return result
}
