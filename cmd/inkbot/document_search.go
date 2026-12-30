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

func (t *documentTools) search(ctx context.Context, dir *os.File, query string) []block {
	parsed := parseSearchQuery(query)
	if parsed.empty() {
		return documentError("Use a nonempty query of at most 128 characters.")
	}
	queryKey := parsed.normalized + "\x00" + strings.Join(parsed.phrases, "\x00") + "\x00" + parsed.literal
	if t.lastQuery != queryKey {
		t.lastQuery, t.nextPage = queryKey, make(map[string]int)
	}

	scorer := newBM25Scorer(parsed)
	titleEvals := make(map[string]titleEval)
	type titleMatch struct {
		entry libraryEntry
		unit  string
		tv    titleEval
	}
	var exactTitles, partialTitles []titleMatch
	docs := 0
	titles, cancel := context.WithTimeout(ctx, 3*time.Second)
	t.walkDocuments(titles, dir, func(e libraryEntry) bool {
		docs++
		tv := scorer.evalTitle(e)
		if len(titleEvals) < 1024 {
			titleEvals[e.id] = tv
		}
		if !tv.matched {
			return true
		}
		target := &partialTitles
		if tv.exactTitle {
			target = &exactTitles
		}
		if len(*target) < maxSearchHits*4 {
			if b, err := openSavedBook(dir, e.id); err == nil {
				if b.local(titles) {
					*target = append(*target, titleMatch{entry: e, unit: b.unit(), tv: tv})
				}
				b.close()
			}
		}
		return true
	})
	cancel()

	// Share the remaining page work across books rather than consuming it all
	// on the first PDF. A repeated query continues within each book. The
	// current document starts at the open page and gets priority in a broad
	// search.
	remaining, left := maxSearchPages, docs
	textBudget := librarySearchMaxTextBytes
	matchedDocPages := make(map[string]bool)
	t.walkDocuments(ctx, dir, func(e libraryEntry) bool {
		if remaining <= 0 || textBudget <= 0 || ctx.Err() != nil {
			return false
		}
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
		tv, ok := titleEvals[e.id]
		if !ok {
			tv = scorer.evalTitle(e)
		}
		start := t.nextPage[e.id]
		limit := min(count, start+quota)
		for i := start; i < limit && ctx.Err() == nil; i++ {
			if remaining <= 0 || textBudget <= 0 {
				return false
			}
			n := (first-1+i)%count + 1
			t.nextPage[e.id] = i + 1
			remaining--
			before := scorer.totalMatches
			text := b.excerpt(ctx, n, false, nil).text
			if len(text) > textBudget {
				end := textBudget
				for end > 0 && !utf8.RuneStart(text[end]) {
					end--
				}
				text = text[:end]
			}
			textBudget -= len(text)
			scorer.observePage(e, b.unit(), n, text, tv)
			if scorer.totalMatches > before {
				matchedDocPages[e.id] = true
			}
		}
		return remaining > 0 && textBudget > 0
	})

	// Add local title matches for books whose pages did not match (e.g. scans,
	// handwriting, or exact-title lookup).
	for _, match := range append(exactTitles, partialTitles...) {
		if !matchedDocPages[match.entry.id] {
			scorer.addTitleCandidate(match.entry, match.unit, match.tv)
		}
	}

	ranked := scorer.rank()
	mode := "keyword"
	hits := make([]documentHit, 0, maxSearchHits)
	if t.library && t.semantic != nil {
		semMatches, semMode, _ := t.semantic.queryMatches(ctx, dir, parsed.raw, nil)
		if semMode == "hybrid" {
			mode = "hybrid"
			fused := fuseBM25AndSemantic(ranked, semMatches)
			for _, c := range fused {
				if len(hits) == maxSearchHits {
					break
				}
				if c.page == 0 {
					hits = append(hits, documentHit{
						Ref:  t.alias(c.entry),
						Path: pathTail(c.entry.path, maxSourceRunes),
						Unit: c.unit,
						Note: "Title or folder match only.",
					})
					continue
				}
				if t.credit(c.entry, c.unit, c.page) {
					hits = append(hits, documentHit{
						Ref:  t.alias(c.entry),
						Path: pathTail(c.entry.path, maxSourceRunes),
						Unit: c.unit,
						Page: c.page,
						Text: c.snippet,
					})
				}
			}
		}
	}
	if mode == "keyword" {
		for _, c := range ranked {
			if len(hits) == maxSearchHits {
				break
			}
			if c.page == 0 {
				hits = append(hits, documentHit{
					Ref:  t.alias(c.entry),
					Path: pathTail(c.entry.path, maxSourceRunes),
					Unit: c.unit,
					Note: "Title or folder match only.",
				})
				continue
			}
			if t.credit(c.entry, c.unit, c.page) {
				hits = append(hits, documentHit{
					Ref:  t.alias(c.entry),
					Path: pathTail(c.entry.path, maxSourceRunes),
					Unit: c.unit,
					Page: c.page,
					Text: c.snippet,
				})
			}
		}
	}

	scope := "current document"
	if t.library {
		scope = "local library"
	}
	note := "Ranked BM25 " + scope + " search; not exhaustive. Supports quoted \"exact phrases\". No OCR. EPUB chapters are not tablet pages."
	if mode == "hybrid" {
		note = "Ranked hybrid (BM25 + local semantic) " + scope + " search; not exhaustive. Supports quoted \"exact phrases\". No OCR. EPUB chapters are not tablet pages."
	}
	return documentData(map[string]any{
		"hits":           hits,
		"mode":           mode,
		"titlesChecked":  docs,
		"pagesAttempted": maxSearchPages - remaining,
		"note":           note,
	})
}
