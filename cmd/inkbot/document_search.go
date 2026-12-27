package main

import (
	"context"
	"os"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	maxSearchHits  = 6
	maxSearchPages = 128
)

// Stream the flat index in batches. In particular, a search of the active
// document must not even list the other documents in this directory.
func (t *documentTools) walkDocuments(ctx context.Context, dir *os.File, visit func(libraryEntry) bool) {
	current := t.refs["current"]
	if current.id != "" {
		if live, ok := lookupDocument(ctx, dir, current.id); ok && live == current && !visit(live) {
			return
		}
	}
	if !t.library {
		return
	}
	if _, err := dir.Seek(0, 0); err != nil {
		return
	}
	// A time budget plus an absolute ceiling even for an enormous directory
	// of non-document entries. Do not retain the full listing or an index.
	for batch := 0; batch < 512 && ctx.Err() == nil; batch++ {
		names, _ := dir.Readdirnames(128)
		for _, name := range names {
			if ctx.Err() != nil {
				return
			}
			id, ok := strings.CutSuffix(name, ".metadata")
			if !ok || id == "" || id == current.id || localUUID(id) != id {
				continue
			}
			if e, ok := lookupDocument(ctx, dir, id); ok && !visit(e) {
				return
			}
		}
		if len(names) < 128 {
			return
		}
	}
}

func (b *savedBook) local(ctx context.Context) bool {
	if b.file != nil {
		return true
	}
	// A directory alone can be a placeholder. Check for a saved page still
	// in the live map, including notebooks with blank first pages.
	for n := 1; n <= len(b.pages) && ctx.Err() == nil; n++ {
		if f := b.scene(n); f != nil {
			info, err := f.Stat()
			f.Close()
			if err == nil && info.Size() > 0 {
				return true
			}
		}
	}
	return false
}

func matchDocumentText(text, query string) string {
	lower := strings.ToLower(text)
	pos := strings.Index(lower, query)
	if pos < 0 {
		return ""
	}
	// Unicode lowercasing may change byte sizes; slice by code points.
	at := utf8.RuneCountInString(lower[:pos])
	r := []rune(text)
	return string(r[max(0, at-96):min(len(r), at+utf8.RuneCountInString(query)+160)])
}

func (t *documentTools) search(ctx context.Context, dir *os.File, query string) []block {
	if t.lastQuery != query {
		t.lastQuery, t.nextPage = query, make(map[string]int)
	}
	// Keep only the best title matches. A late exact title beats earlier
	// substring hits and works for scans and handwriting without OCR.
	type titleMatch struct {
		entry libraryEntry
		unit  string
	}
	var exact, partial []titleMatch
	docs := 0
	titles, cancel := context.WithTimeout(ctx, 3*time.Second)
	t.walkDocuments(titles, dir, func(e libraryEntry) bool {
		docs++
		if !strings.Contains(strings.ToLower(e.path), query) {
			return true
		}
		target := &partial
		if strings.ToLower(e.name) == query {
			target = &exact
		}
		if len(*target) < maxSearchHits {
			if b, err := openSavedBook(dir, e.id); err == nil {
				if b.local(titles) {
					*target = append(*target, titleMatch{e, b.unit()})
				}
				b.close()
			}
		}
		return len(exact) < maxSearchHits
	})
	cancel()
	hits := make([]documentHit, 0, maxSearchHits)
	for _, match := range append(exact, partial...) {
		if len(hits) == maxSearchHits {
			break
		}
		e := match.entry
		hits = append(hits, documentHit{Ref: t.alias(e), Path: pathTail(e.path, maxSourceRunes), Unit: match.unit, Note: "Title or folder match only."})
	}

	// Share the remaining work across books rather than consuming it all on
	// the first PDF. A repeated query continues within each book. The current
	// document starts at the open page and gets priority in a broad search.
	remaining, left := maxSearchPages, docs
	if len(hits) < maxSearchHits {
		t.walkDocuments(ctx, dir, func(e libraryEntry) bool {
			quota := max(1, remaining/max(1, left))
			left--
			b, err := openSavedBook(dir, e.id)
			if err != nil {
				return true
			}
			defer b.close()
			count, first := b.load(ctx), 1
			if e == t.refs["current"] {
				quota = max(16, quota)
				if b.kind != "epub" && t.page >= 1 && t.page <= count {
					first = t.page
				}
			}
			start := t.nextPage[e.id]
			limit := min(count, start+quota)
			for i := start; i < limit && ctx.Err() == nil; i++ {
				n := (first-1+i)%count + 1
				t.nextPage[e.id] = i + 1
				remaining--
				snippet := matchDocumentText(b.excerpt(ctx, n, false, nil).text, query)
				if snippet != "" && t.credit(e, b.unit(), n) {
					hits = append(hits, documentHit{Ref: t.alias(e), Path: pathTail(e.path, maxSourceRunes), Unit: b.unit(), Page: n, Text: snippet})
				}
				if len(hits) == maxSearchHits || remaining == 0 {
					return false
				}
			}
			return true
		})
	}
	scope := "current document"
	if t.library {
		scope = "local library"
	}
	return documentData(map[string]any{"hits": hits, "titlesChecked": docs, "pagesAttempted": maxSearchPages - remaining,
		"note": "Limited " + scope + " search; not exhaustive. No OCR. EPUB chapters are not tablet pages."})
}
