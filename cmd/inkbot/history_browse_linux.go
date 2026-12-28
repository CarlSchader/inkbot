//go:build linux

package main

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const browseBatch = 16

var browseChanged = &problem{410, "This chat is no longer available. Reload History."}

type browseRequest struct {
	view, document, thread, revision, pageID string
	page, offset                             int
}

// These fields are valid only for read-only actions. A document reference is
// never a path, a source UUID, or a substitute for the open document's ID.
func decodeBrowse(q historyRequest) (browseRequest, bool) {
	var b browseRequest
	take := q.take
	ref := func(key string, dst *string) bool { return take(key, dst) && validRequestID(*dst) }
	const maxRows = historyMaxChats * max(historyMaxFiles, historyPageLimit)
	if q.action != "preview" && q.extra["offset"] != nil && (!take("offset", &b.offset) || b.offset < 0 || b.offset > maxRows) {
		return b, false
	}
	switch q.action {
	case "documents", "pages":
	case "preview":
		if !ref("document", &b.document) || !ref("thread", &b.thread) || !ref("revision", &b.revision) {
			return b, false
		}
	case "list":
		if !take("view", &b.view) {
			return b, false
		}
		switch b.view {
		case "current", "all":
		case "document":
			if !ref("document", &b.document) {
				return b, false
			}
		case "page":
			if !take("page", &b.page) || b.page < 0 || b.page > historyLastPage {
				return b, false
			}
			if q.extra["pageId"] != nil {
				if b.page == 0 || !take("pageId", &b.pageID) {
					return b, false
				}
				b.pageID = historyUUID(b.pageID)
				if b.pageID == "" {
					return b, false
				}
			}
		default:
			return b, false
		}
	default:
		return b, false
	}
	return b, len(q.extra) == 0
}

type browseSource struct {
	id, name, ref string
	current       bool
	file          os.FileInfo
}

// Only an explicit library-wide browse needs to enumerate names. Intersect
// with the opaque filenames *before* opening any other history or metadata.
// Never infer ownership from file contents, titles or an arbitrary selector.
func (s *historyStore) browseSources(ctx context.Context, dir, library *os.File, q historyRequest, b browseRequest) ([]browseSource, bool) {
	source := func(id, name string) browseSource {
		ref := historyDigest("browse", s.scope, q.session, q.id, id)[:32]
		return browseSource{id: id, name: name, ref: ref, current: id == q.id}
	}
	current := source(q.id, historyDigest(s.scope, q.id)+".json")
	var sources []browseSource
	if b.document == "" || current.ref == b.document {
		sources = append(sources, current)
		if b.view != "all" && q.action != "documents" {
			return sources, false
		}
	}
	names, err := dir.Readdirnames(historyMaxFiles + 2)
	if (err != nil && err != io.EOF) || len(names) > historyMaxFiles+1 {
		return sources, true
	}
	files := make(map[string]bool)
	for _, name := range names {
		if historyFilename.MatchString(name) {
			files[name] = true
		}
	}
	if len(files) > historyMaxFiles {
		return sources, true
	}
	delete(files, current.name)
	if len(files) == 0 || library == nil {
		return sources, library == nil
	}
	// Bound the work even for an enormous library of unrelated entries. Match
	// only canonical .metadata filenames, never page, PDF or notebook files.
	for batch := 0; batch < 512 && ctx.Err() == nil; batch++ {
		entries, err := library.Readdirnames(128)
		if err != nil && err != io.EOF {
			return sources, true
		}
		for _, entry := range entries {
			id, ok := strings.CutSuffix(entry, ".metadata")
			if !ok || id == "" || historyUUID(id) != id {
				continue
			}
			name := historyDigest(s.scope, id) + ".json"
			if !files[name] {
				continue
			}
			delete(files, name)
			doc := source(id, name)
			if b.document == "" || b.document == doc.ref {
				sources = append(sources, doc)
				if b.document != "" {
					return sources, false
				}
			}
		}
		if len(entries) < 128 || len(files) == 0 {
			return sources, false
		}
	}
	return sources, true
}

// Check sizes before decoding. If time runs short, prefer the open document
// and recently changed files. Final results sort by the chats' saved dates.
func browseFiles(ctx context.Context, dir *os.File, sources []browseSource) ([]browseSource, bool) {
	available := sources[:0]
	partial := false
	for _, src := range sources {
		if ctx.Err() != nil {
			return available, true
		}
		// An interrupted write may contain an opt-out. Never replay it or
		// expose its predecessor; normal history operations handle recovery.
		if pending, err := libraryChild(dir, historyPending+src.name, false); !errors.Is(err, os.ErrNotExist) {
			if pending != nil {
				pending.Close()
			}
			partial = true
			continue
		}
		f, info, err := openHistory(dir, src.name)
		if err != nil {
			partial = partial || !errors.Is(err, os.ErrNotExist)
			continue
		}
		f.Close()
		src.file = info
		available = append(available, src)
	}
	sort.Slice(available, func(i, j int) bool {
		if available[i].current != available[j].current {
			return available[i].current
		}
		return available[i].file.ModTime().After(available[j].file.ModTime())
	})
	return available, partial
}

type browseDocument struct {
	Document string `json:"document"`
	Title    string `json:"title"`
	Current  bool   `json:"current"`
	Count    int    `json:"count"`
	Updated  int64  `json:"updated"`
	folder   string // display aid only, never a selector or part of a record
}

type browseChat struct {
	Document string `json:"document"`
	Title    string `json:"title"`
	Current  bool   `json:"current"`
	Thread   string `json:"thread"`
	Revision string `json:"revision"`
	Preview  string `json:"preview"`
	Updated  int64  `json:"updated"`
	Page     int    `json:"page"`
	Active   bool   `json:"active"`
}

type browsePage struct {
	Page    int   `json:"page"`
	Count   int   `json:"count"`
	Updated int64 `json:"updated"`
}

func browseLabel(text string) string {
	clean := strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			return ' '
		}
		return r
	}, documentUUID.ReplaceAllString(text, "[id]"))
	return browseShorten(strings.Join(strings.Fields(clean), " "), 96)
}

func browseShorten(text string, limit int) string {
	if r := []rune(text); len(r) > limit {
		return string(r[:limit-1]) + "…"
	}
	return text
}

// Disambiguate once per source before slicing into result pages. Use the
// logical parent only for collisions, then stable ordinals for twins in the
// same folder. Neither the bridge nor the panel selects history by a label.
func distinguishDocuments(docs []browseDocument, chats []browseChat) {
	sort.Slice(docs, func(i, j int) bool { return docs[i].Document < docs[j].Document })
	counts := make(map[string]int)
	for _, doc := range docs {
		counts[doc.Title]++
	}
	used := make(map[string]int)
	labels := make(map[string]string)
	for i := range docs {
		doc := &docs[i]
		if counts[doc.Title] > 1 && doc.folder != "" {
			doc.Title = browseShorten(doc.Title, 44) + " · " + doc.folder
		}
		base := doc.Title
		for used[doc.Title] > 0 {
			used[base]++
			doc.Title = browseShorten(base, 89) + " (" + strconv.Itoa(used[base]) + ")"
		}
		used[doc.Title] = 1
		labels[doc.Document] = doc.Title
	}
	for i := range chats {
		chats[i].Title = labels[chats[i].Document]
	}
}

// A native page key follows the page across moves. When either side lacks
// one, match the number recorded at submission. Zero denotes no known page.
func browseMatches(pages []historyPage, number int, key string) bool {
	if number == 0 {
		return len(pages) == 0
	}
	for _, p := range pages {
		if key != "" && p.Key != "" {
			if key == p.Key {
				return true
			}
		} else if p.Number == number {
			return true
		}
	}
	return false
}

func browseWindow[T any](rows []T, offset int, partial bool) any {
	start := min(offset, len(rows))
	end := min(start+browseBatch, len(rows))
	return map[string]any{"items": rows[start:end], "more": end < len(rows), "partial": partial}
}

func browsePageGroups(chats historyChats) []browsePage {
	groups := make(map[int]browsePage)
	for _, chat := range chats {
		numbers := make(map[int]bool)
		for _, p := range chat.Pages {
			numbers[p.Number] = true
		}
		if len(numbers) == 0 {
			numbers[0] = true
		}
		for n := range numbers {
			g := groups[n]
			groups[n] = browsePage{n, g.Count + 1, max(g.Updated, chat.Updated)}
		}
	}
	pages := make([]browsePage, 0, len(groups))
	for _, g := range groups {
		pages = append(pages, g)
	}
	sort.Slice(pages, func(i, j int) bool { return pages[i].Page < pages[j].Page })
	return pages
}

// Called with the history directory locked and the bridge session and profile
// verified. Never recover, migrate, touch revisions or write during browsing.
func (s *historyStore) browse(ctx context.Context, dir *os.File, q historyRequest) (any, *problem) {
	b, ok := decodeBrowse(q)
	if !ok {
		return nil, &problem{400, "Invalid history view."}
	}
	work, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	// This is a local title lookup for the user's history browser, even in
	// demo or with document tools disabled. It grants no model access.
	var library *os.File
	if home, err := os.UserHomeDir(); err == nil && filepath.IsAbs(home) {
		library, _ = libraryDirectory(filepath.Join(home, defaultLibraryRoot))
		if library != nil {
			defer library.Close()
		}
	}
	sources, partial := s.browseSources(work, dir, library, q, b)
	files, skipped := browseFiles(work, dir, sources)
	partial = partial || skipped
	docs := []browseDocument{}
	chats := []browseChat{}
	remaining := int64(historyTotalBytes)
	for _, src := range files {
		remaining -= src.file.Size() // charge malformed records too
		if work.Err() != nil || remaining < 0 {
			partial = true
			break
		}
		c, info, err := readHistoryCollection(dir, src.name)
		if err != nil || !os.SameFile(src.file, info) || src.file.Size() != info.Size() || !unchangedHistory(dir, src.name, info) {
			partial = true
			continue
		}
		if !c.Remember || len(c.Threads) == 0 {
			continue // in particular, do not open metadata for Off markers
		}
		if work.Err() != nil {
			partial = true
			break
		}
		if q.action == "pages" {
			return browseWindow(browsePageGroups(c.Threads), b.offset, false), nil
		}
		doc := browseDocument{Document: src.ref, Title: "Current document", Current: src.current, Count: len(c.Threads)}
		if library != nil && (q.action != "preview" || !src.current) {
			if entry, found := lookupDocument(work, library, src.id); found {
				doc.Title = browseLabel(entry.name)
				if folder, ok := strings.CutSuffix(entry.path, "/"+entry.name); ok {
					doc.folder = browseLabel(pathTail(folder, 42))
				}
			} else if !src.current {
				partial = true
				continue
			}
		}
		if q.action == "preview" {
			i := c.find(b.thread)
			if c.Revision != b.revision || i < 0 || work.Err() != nil {
				return nil, browseChanged
			}
			return map[string]any{"document": src.ref, "current": src.current, "thread": b.thread,
				"revision": c.Revision, "messages": c.Threads[i].Messages}, nil
		}
		key := historyPageKey(src.name, b.pageID)
		for _, chat := range c.Threads {
			doc.Updated = max(doc.Updated, chat.Updated)
			if q.action == "documents" || (b.view == "page" && !browseMatches(chat.Pages, b.page, key)) {
				continue
			}
			row := browseChat{Document: src.ref, Title: doc.Title, Current: src.current, Thread: chat.ID,
				Revision: c.Revision, Updated: chat.Updated, Active: src.current && c.Active == chat.ID,
				Preview: browseLabel(chat.Messages[0].Text)}
			if row.Preview == "" {
				row.Preview = "Question"
				if chat.Messages[0].Ink != nil {
					row.Preview = "Ink question"
				}
			}
			if n := len(chat.Pages); n > 0 {
				row.Page = chat.Pages[n-1].Number
			}
			chats = append(chats, row)
		}
		docs = append(docs, doc)
	}
	if ctx.Err() != nil {
		return nil, historyUnavailable
	}
	if len(docs) > 1 {
		distinguishDocuments(docs, chats)
	}
	switch q.action {
	case "preview":
		return nil, browseChanged
	case "documents":
		sort.SliceStable(docs, func(i, j int) bool { return docs[i].Updated > docs[j].Updated })
		return browseWindow(docs, b.offset, partial), nil
	case "pages":
		return browseWindow([]browsePage{}, b.offset, partial), nil
	default:
		if b.document != "" && len(chats) == 0 {
			return nil, browseChanged
		}
		// Keep on-disk recency order for same-millisecond updates in one document.
		sort.SliceStable(chats, func(i, j int) bool {
			if chats[i].Updated == chats[j].Updated {
				return chats[i].Document < chats[j].Document
			}
			return chats[i].Updated > chats[j].Updated
		})
		return browseWindow(chats, b.offset, partial), nil
	}
}
