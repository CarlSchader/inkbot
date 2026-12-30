package main

import (
	"context"
	"errors"
	"math"
	"os"
	"strings"
	"time"
)

const selectionScope = "For saved content, use only read_document with ref=current and page=0 for the selected rectangle. Other areas, pages and saved-library searches are out of scope."

var (
	errSelection      = errors.New("Cannot use this selection. Check saved document access, save the page and select the area again.")
	errSelectionImage = errors.New("No readable text in the selection. Circle PDF text or turn on Crop image for this question.")
	errSelectionInk   = errors.New("Cannot match this selection to saved handwriting. Save the page, check its orientation and circle visible pen strokes again.")
)

func (t *documentTools) validSelection(id string, page *pageContext) bool {
	const emptyID = "00000000-0000-0000-0000-000000000000"
	if id == "" || id == emptyID || t.pageID == emptyID || t.library || t.page < 1 || t.page > maxDocumentPages ||
		page == nil || page.Viewport == nil || !page.valid() || t.focus == nil {
		return false
	}
	// The PDF helper rounds inwards to integer millionths. Do not permit a
	// degenerate rectangle in either coordinate system, including after rounding.
	v, r := page.Viewport, t.focus
	return *v.X+v.Width > *v.X && *v.Y+v.Height > *v.Y &&
		math.Ceil(r.Left*pdfScale) < math.Floor(r.Right*pdfScale) &&
		math.Ceil(r.Top*pdfScale) < math.Floor(r.Bottom*pdfScale)
}

// Resolve the selected area before making a billable request. Pin just that
// crop for this turn: a later tool call must not read a different saved page
// or fall back to the normal whole-page/annotation/EPUB paths.
func (t *documentTools) prepareSelection(ctx context.Context, dir *os.File, page *pageContext) error {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	b, err := openSavedBook(dir, t.refs["current"].id)
	if err != nil {
		return errSelection
	}
	defer b.close()
	if b.kind == "epub" {
		return errSelection // no rendered companion with physical page coordinates
	}
	count := b.load(ctx)
	if t.page > count || page.Pages != nil && *page.Pages != count ||
		t.pageID != "" && b.pages[t.page-1].id != t.pageID || ctx.Err() != nil {
		return errSelection
	}
	e, err := b.selection(ctx, t.page, t.images, t.focus, page.Viewport, t.pageAspect)
	if err != nil {
		return err
	}
	if ctx.Err() != nil {
		return errSelection
	}
	t.selected = &e
	return nil
}

func (b *savedBook) selection(ctx context.Context, n int, render bool, region *pdfRegion, box *viewport, pageAspect float64) (savedExcerpt, error) {
	var e savedExcerpt
	if n < 1 || n > len(b.pages) || region == nil || box == nil {
		return e, errSelection
	}
	switch b.kind {
	case "pdf":
		p := b.pages[n-1].physical
		if b.pdf == nil || p < 1 {
			return e, errSelection
		}
		text, data, err := b.pdf.readRegion(ctx, p, render, region)
		if err != nil {
			return e, errSelection
		}
		e.text = strings.TrimSpace(text)
		e.note = "Selected saved PDF rectangle only; no separate annotations."
		if render {
			e.addImage(data, "Selected PDF rectangle")
		}
	case "notebook":
		if !render {
			return e, errSelectionImage
		}
		f := b.scene(n)
		if f == nil {
			return e, errSelectionInk
		}
		defer f.Close()
		data, err := readSceneSelection(ctx, f, box, region, pageAspect)
		if err != nil {
			return e, errSelectionInk
		}
		e.note = "Selected saved notebook strokes only; no typed text."
		e.addImage(data, "Selected handwriting")
	default:
		return e, errSelection
	}
	if render && len(e.images) != 1 {
		return savedExcerpt{}, errSelection
	}
	if !render && e.text == "" {
		return savedExcerpt{}, errSelectionImage
	}
	return e, nil
}

func (t *documentTools) readSelection(entry libraryEntry, image bool) []block {
	// Permission to prepare an image does not send it. The model must ask
	// for it explicitly, once, and text-only reads never include an image.
	e := *t.selected
	if !image {
		e.images, e.labels = nil, nil
		if e.text == "" {
			return documentError("The selection has no text. Request image=true to read the selected image.")
		}
	}
	return t.deliver(entry, "current", "page", t.page, image, e)
}
