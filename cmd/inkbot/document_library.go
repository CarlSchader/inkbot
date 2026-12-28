package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	defaultLibraryRoot = ".local/share/remarkable/xochitl"
	maxDocumentPages   = 32768
	maxFolderDepth     = 16
)

var (
	documentUUID     = regexp.MustCompile(`(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}`)
	errSavedDocument = errors.New("Saved document unavailable.")
)

// QML may stringify a QUuid with braces. Neither user-facing names nor
// provider arguments ever participate in filesystem path construction.
func localUUID(s string) string {
	if len(s) == 38 && s[0] == '{' && s[37] == '}' {
		s = s[1:37]
	}
	if len(s) != 36 || !documentUUID.MatchString(s) {
		return ""
	}
	return strings.ToLower(s)
}

func libraryDirectory(root string) (*os.File, error) {
	if !filepath.IsAbs(root) || root == "/" || filepath.Clean(root) != root {
		return nil, errSavedDocument
	}
	dir, err := os.Open("/")
	if err != nil {
		return nil, errSavedDocument
	}
	for _, part := range strings.Split(root[1:], "/") {
		child, err := libraryChild(dir, part, true)
		dir.Close()
		if err != nil {
			return nil, errSavedDocument
		}
		dir = child
	}
	return dir, nil
}

func documentLibraryAvailable(root string) bool {
	dir, err := libraryDirectory(root)
	if err != nil {
		return false
	}
	dir.Close()
	return true
}

func libraryJSON(dir *os.File, name string, maxBytes int64, dst any) error {
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return errSavedDocument
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxBytes+1))
	if err != nil || int64(len(data)) > maxBytes || !utf8.Valid(data) || json.Unmarshal(data, dst) != nil {
		return errSavedDocument
	}
	return nil
}

type libraryEntry struct {
	id, name, path string
}

// The library is flat on disk. Walk only the current document's parent
// chain, rejecting missing/trashed ancestors instead of inventing a path.
func lookupDocument(ctx context.Context, dir *os.File, id string) (libraryEntry, bool) {
	entry := libraryEntry{id: id}
	seen := make(map[string]bool)
	for id != "" {
		if ctx.Err() != nil || seen[id] || len(seen) > maxFolderDepth || localUUID(id) != id {
			return libraryEntry{}, false
		}
		seen[id] = true
		var m struct {
			Type, Parent, VisibleName, ID          string
			Deleted, Trashed, Archived, IsArchived bool
			CloudOnly, IsCloudOnly                 bool
			Hidden, IsHidden                       bool
		}
		if libraryJSON(dir, id+".metadata", 64<<10, &m) != nil || m.Deleted || m.Trashed || m.Archived || m.IsArchived ||
			m.CloudOnly || m.IsCloudOnly || m.Hidden || m.IsHidden || (m.ID != "" && localUUID(m.ID) != id) {
			return libraryEntry{}, false
		}
		name := strings.TrimSpace(strings.Map(func(r rune) rune {
			switch {
			case r == '/' || r == '\\':
				return '∕'
			case unicode.IsControl(r) || unicode.Is(unicode.Cf, r):
				return ' '
			}
			return r
		}, documentUUID.ReplaceAllString(m.VisibleName, "[id]")))
		if name == "" || name == "." || name == ".." || len(name) > 1024 {
			return libraryEntry{}, false
		}
		if id == entry.id && m.Type == "DocumentType" {
			entry.name, entry.path = name, name
		} else if id != entry.id && m.Type == "CollectionType" {
			entry.path = name + "/" + entry.path
		} else {
			return libraryEntry{}, false
		}
		id = localUUID(m.Parent)
		if id == "" && m.Parent != "" { // includes the special parent "trash"
			return libraryEntry{}, false
		}
	}
	return entry, entry.name != ""
}

// Limit allocations as well as JSON size. Keep unknown firmware fields
// skippable; only decode the specific mapping fields we understand.
type pageList[T any] []T

func (l *pageList[T]) UnmarshalJSON(raw []byte) error {
	if bytes.Equal(raw, []byte("null")) {
		*l = nil
		return nil
	}
	return decodeList(raw, (*[]T)(l), maxDocumentPages)
}

type savedContent struct {
	FileType                     string
	PageCount, OriginalPageCount int
	Pages                        pageList[string]
	RedirectionPageMap           pageList[*int]
	CPages                       *struct{ Pages pageList[json.RawMessage] }
}

type savedPage struct {
	id       string
	physical int // 1-based PDF index; zero means an inserted notebook-only page
}

func clockValue(raw json.RawMessage) json.RawMessage {
	if len(raw) > 0 && raw[0] == '{' {
		var v struct{ Value json.RawMessage }
		if json.Unmarshal(raw, &v) != nil {
			return nil
		}
		return v.Value
	}
	return raw
}

// cPages carries fractional-order keys and zero-based original PDF page
// numbers. Never default an inserted or deleted page to an unrelated PDF page.
func (c *savedContent) pageMap() ([]savedPage, error) {
	if c.PageCount < 0 || c.PageCount > maxDocumentPages || c.OriginalPageCount < 0 || c.OriginalPageCount > maxDocumentPages {
		return nil, errSavedDocument
	}
	type item struct {
		id, index string
		redir     *int
	}
	var items []item
	ordered := false
	if c.CPages != nil {
		for _, raw := range c.CPages.Pages {
			var p struct {
				ID                  string
				Idx, Redir, Deleted json.RawMessage
			}
			if json.Unmarshal(raw, &p) != nil {
				return nil, errSavedDocument
			}
			if p.Deleted != nil {
				switch string(clockValue(p.Deleted)) {
				case "1", "true":
					continue
				case "0", "false":
				default:
					return nil, errSavedDocument
				}
			}
			i := item{id: localUUID(p.ID)}
			if p.Idx != nil {
				if json.Unmarshal(clockValue(p.Idx), &i.index) != nil || i.index == "" || len(i.index) > 256 {
					return nil, errSavedDocument
				}
				ordered = true
			}
			if p.Redir != nil {
				if json.Unmarshal(clockValue(p.Redir), &i.redir) != nil || i.redir == nil {
					return nil, errSavedDocument
				}
			}
			items = append(items, i)
		}
		if ordered {
			sort.Slice(items, func(i, j int) bool { return items[i].index < items[j].index })
		}
		if len(items) == 0 {
			return nil, errSavedDocument
		}
	} else {
		for _, id := range c.Pages {
			items = append(items, item{id: localUUID(id)})
		}
	}
	count := len(items)
	if c.CPages == nil {
		if count == 0 {
			count = max(c.PageCount, len(c.RedirectionPageMap))
		}
		if c.PageCount > 0 && c.PageCount != count || len(c.RedirectionPageMap) != 0 && len(c.RedirectionPageMap) != count {
			return nil, errSavedDocument
		}
	}
	seen := make(map[string]bool)
	pages := make([]savedPage, count)
	for n := range pages {
		index := -1
		if len(items) > 0 {
			i := items[n]
			if i.id == "" || seen[i.id] || (ordered && (i.index == "" || n > 0 && i.index == items[n-1].index)) {
				return nil, errSavedDocument
			}
			seen[i.id] = true
			pages[n].id = i.id
			if i.redir != nil {
				index = *i.redir
			}
		}
		// In cPages, absence of a redirection means no original page,
		// even when *all* surviving pages are inserted notes. Ignore any
		// stale legacy map if this newer mapping is present.
		if c.CPages == nil {
			switch {
			case len(c.RedirectionPageMap) != 0:
				if c.RedirectionPageMap[n] == nil {
					return nil, errSavedDocument
				}
				index = *c.RedirectionPageMap[n]
			case c.OriginalPageCount == 0 || c.OriginalPageCount == count:
				index = n
			}
		}
		if index < -1 || index >= maxDocumentPages || (c.OriginalPageCount > 0 && index >= c.OriginalPageCount) {
			return nil, errSavedDocument
		}
		pages[n].physical = index + 1
	}
	return pages, nil
}
