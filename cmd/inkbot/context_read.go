package main

import (
	"context"
	"fmt"
	"os"
	"strings"
	"time"
)

const (
	maxContextUnits = 16
	maxContextText  = 32 << 10 // UTF-8 including separators and page/chapter labels
	maxContextWork  = 16 << 20 // aggregate v6 or inflated XHTML input, not just output
)

var (
	contextUnavailable = &problem{422, "Cannot verify the saved content. Save the document and try again."}
	contextLimit       = &problem{413, "Review is limited to 16 pages or chapters, 32 KiB of text and bounded local processing. Choose a smaller area."}
	contextMissingText = &problem{422, "Every page or chapter must have readable saved text. Ink and scans aren't transcribed. Try one area with Crop image."}
	contextUnmapped    = &problem{422, "Cannot map this area to a saved page. Save the page and check the view. EPUB areas need a rendered PDF."}
	contextStale       = &problem{410, "This review expired or changed. Review the saved content again. Nothing sent."}
)

// Only these bytes are shown to the user and subsequently attached. Never use
// savedBook.excerpt here: an ordinary excerpt may include separate annotations,
// error notes, or part of a page. Never pass a provider a path or storage ID.
type reviewedContent struct {
	text, unit string
	units      int
	png        []byte
}

// A ticket holds no open descriptors. Check the same local origin on both
// sides of extraction and at Send, never substituting newly extracted bytes.
type contextOrigin struct {
	root  os.FileInfo
	entry libraryEntry
	files []os.FileInfo
}

func sameContextFile(before, after os.FileInfo) bool {
	if before == nil || after == nil {
		return before == nil && after == nil
	}
	return before.Name() == after.Name() && os.SameFile(before, after) &&
		before.Size() == after.Size() && before.ModTime().Equal(after.ModTime())
}

func (o contextOrigin) matches(other contextOrigin) bool {
	if !os.SameFile(o.root, other.root) || o.entry != other.entry || len(o.files) != len(other.files) {
		return false
	}
	for i, before := range o.files {
		if !sameContextFile(before, other.files[i]) {
			return false
		}
	}
	return true
}

func (o *contextOrigin) recordChild(dir *os.File, name string) bool {
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return false
	}
	defer f.Close()
	return o.record(f)
}

func (o *contextOrigin) record(f *os.File) bool {
	info, err := f.Stat()
	if err != nil {
		return false
	}
	o.files = append(o.files, info)
	return true
}

// Always resolve against the bridge's fixed library directory, including the
// parent metadata chain. Only inspect v6 files for a notebook, and only those
// covered by this choice. Library paths and source names never come from QML.
func openContextBook(ctx context.Context, root string, src contextSource) (*savedBook, contextOrigin, *problem) {
	var origin contextOrigin
	dir, err := libraryDirectory(root)
	if err != nil {
		return nil, origin, contextUnavailable
	}
	defer dir.Close()
	if origin.root, err = dir.Stat(); err != nil || !origin.recordChild(dir, src.ID+".metadata") {
		return nil, origin, contextUnavailable
	}
	entry, ok := lookupDocument(ctx, dir, src.ID)
	if !ok || !origin.recordChild(dir, src.ID+".content") {
		return nil, origin, contextUnavailable
	}
	origin.entry = entry
	book, err := openSavedBook(dir, src.ID)
	if err != nil {
		return nil, origin, contextUnavailable
	}
	if book.kind == "epub" && src.Scope != "whole" {
		book.close()
		return nil, origin, contextUnmapped
	}
	if book.kind != "notebook" {
		if !origin.record(book.file) {
			book.close()
			return nil, origin, contextUnavailable
		}
		return book, origin, nil
	}
	first, last := src.Page, src.Page
	if src.Scope == "whole" {
		first, last = 1, len(book.pages)
		if last > maxContextUnits {
			book.close()
			return nil, origin, contextLimit
		}
	}
	var work int64
	for n := first; n <= last; n++ {
		f := book.scene(n)
		if f == nil {
			book.close()
			return nil, origin, contextUnavailable
		}
		ok := origin.record(f)
		f.Close()
		if !ok || ctx.Err() != nil {
			book.close()
			return nil, origin, contextUnavailable
		}
		size := origin.files[len(origin.files)-1].Size()
		if size > maxSceneBytes || size > maxContextWork-work {
			book.close()
			return nil, origin, contextLimit
		}
		work += size
	}
	return book, origin, nil
}

func (o contextOrigin) unchanged(ctx context.Context, root string, src contextSource) bool {
	book, now, issue := openContextBook(ctx, root, src)
	if issue != nil {
		return false
	}
	book.close()
	return ctx.Err() == nil && o.matches(now)
}

func readSavedContext(ctx context.Context, root string, src contextSource) (reviewedContent, contextOrigin, *problem) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	var empty reviewedContent
	if !src.valid() || ctx.Err() != nil {
		return empty, contextOrigin{}, contextUnavailable
	}
	book, origin, issue := openContextBook(ctx, root, src)
	if issue != nil {
		return empty, contextOrigin{}, issue
	}
	defer book.close()
	count := book.load(ctx)
	data, issue := book.review(ctx, src, count)
	if ctx.Err() != nil {
		return empty, contextOrigin{}, &problem{504, "Saved content took too long to read. Try a smaller area."}
	}
	if issue != nil {
		return empty, contextOrigin{}, issue
	}
	if !origin.unchanged(ctx, root, src) {
		return empty, contextOrigin{}, contextStale
	}
	return data, origin, nil
}

func (b *savedBook) review(ctx context.Context, src contextSource, count int) (reviewedContent, *problem) {
	var empty reviewedContent
	if !src.valid() || count <= 0 || ctx.Err() != nil || (b.kind == "pdf" && b.pdf == nil) {
		return empty, contextUnavailable
	}
	if b.kind == "epub" {
		// Without a rendered companion, only the entire linear spine has
		// a defined mapping. Tablet page numbers are not chapter indices.
		if src.Scope != "whole" || b.epub == nil || count != b.epub.chapterCount() {
			return empty, contextUnmapped
		}
	} else if count != len(b.pages) || count != src.Pages || (src.PageID != "" && b.pages[src.Page-1].id != src.PageID) {
		return empty, contextUnmapped
	}
	if src.Scope == "whole" {
		return b.reviewText(ctx, count)
	}
	// The selection reader never falls back to the whole page or to the
	// notebook's unlocatable typed text, even when the crop is empty.
	e, err := b.selection(ctx, src.Page, src.Image, src.focus(), src.Viewport, src.aspect())
	if err == errSelectionImage {
		return empty, &problem{422, "No readable saved text in this area. Try Crop image for handwriting or a scan."}
	}
	if err != nil {
		return empty, contextUnmapped
	}
	if len(e.text) > maxContextText {
		return empty, contextLimit
	}
	out := reviewedContent{unit: "page", units: 1, text: savedPageText(e.text)}
	if src.Image {
		out.png = e.images[0] // selection requires exactly one validated crop
	} else if out.text == "" {
		return empty, contextMissingText
	}
	return out, nil
}

func (b *savedBook) reviewText(ctx context.Context, count int) (reviewedContent, *problem) {
	var empty reviewedContent
	if count > maxContextUnits {
		return empty, contextLimit
	}
	if b.kind == "epub" {
		var work uint64
		for _, chapter := range b.epub.chapters {
			if chapter == nil {
				return empty, contextUnavailable
			}
			if chapter.UncompressedSize64 > maxContextWork-work {
				return empty, contextLimit
			}
			work += chapter.UncompressedSize64
		}
	}
	var all strings.Builder
	label := "Page"
	if b.kind == "epub" {
		label = "Chapter"
	}
	for n := 1; n <= count; n++ {
		if ctx.Err() != nil {
			return empty, contextUnavailable
		}
		var text string
		var err error
		switch b.kind {
		case "pdf":
			// Logical order only. A zero redirection is an inserted note,
			// not permission to read a different physical page or its ink.
			text, _, err = b.pdf.readPage(ctx, b.pages[n-1].physical, false)
		case "epub":
			text, err = b.epub.readChapter(ctx, n)
		case "notebook":
			f := b.scene(n)
			if f == nil {
				return empty, contextUnavailable
			}
			text, _, err = readScene(ctx, f, false)
			f.Close()
		default:
			return empty, contextUnavailable
		}
		switch err {
		case nil:
		case errEPUBLimit, errSceneLimit:
			return empty, contextLimit
		case errEPUBNoText:
			return empty, contextMissingText
		default:
			return empty, contextUnavailable
		}
		// Every ordinary reader clips only at 64 KiB. Reject well below
		// that boundary *before* further normalization; never infer an
		// overflow from a marker that might occur in the source itself.
		if len(text) > maxContextText {
			return empty, contextLimit
		}
		text = savedPageText(text)
		if text == "" {
			return empty, contextMissingText
		}
		if n > 1 {
			all.WriteString("\n\n")
		}
		fmt.Fprintf(&all, "%s %d\n", label, n)
		if len(text) > maxContextText-all.Len() {
			return empty, contextLimit
		}
		all.WriteString(text)
	}
	return reviewedContent{unit: b.unit(), units: count, text: all.String()}, nil
}
