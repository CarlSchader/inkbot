package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	studyDirName        = "inkbot-study"
	studyMaxSourceBytes = 16 << 10
	studyDeckBytes      = 64 << 10
	studyTotalBytes     = 8 << 20
	studyMaxFiles       = 256
	studyRequestBytes   = 16 << 10
)

type studyStore struct {
	mu          sync.Mutex
	closed      bool
	path, scope string
	owner       os.FileInfo
}

type studyDeck struct {
	Mode        string      `json:"mode"`
	Scope       string      `json:"scope"`
	Page        int         `json:"page"`
	SourceLabel string      `json:"sourceLabel"`
	Updated     int64       `json:"updated"`
	Cards       []studyCard `json:"cards"`
}

type studyRequest struct {
	session, id, action string
	mode, scope, pageID string
	page, pages, count  int
	region              *documentRegion
	viewport            *viewport
	pageAspect          *float64
	extra               map[string]json.RawMessage
}

func (q *studyRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func localStudy(b *bridge) *studyStore {
	if !historyTablet() {
		return nil
	}
	config, err := profileConfigDir(true)
	if err != nil {
		return nil
	}
	path := filepath.Join(config, studyDirName)
	if checkProfileDir(path, true, true) != nil {
		return nil
	}
	return newStudyStore(path, b)
}

func newStudyStore(path string, b *bridge) *studyStore {
	dir, err := libraryDirectory(path)
	if err != nil {
		return nil
	}
	defer dir.Close()
	owner, err := dir.Stat()
	if err != nil || checkProfileDir(path, false, true) != nil {
		return nil
	}
	scope, err := b.historyScope()
	if err != nil || scope == "" {
		return nil
	}
	return &studyStore{path: path, owner: owner, scope: scope}
}

func (s *studyStore) close() {
	if s != nil {
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
	}
}

func validStudyDeck(d studyDeck) bool {
	if (d.Mode != "quiz" && d.Mode != "flashcards") ||
		(d.Scope != "page" && d.Scope != "selection" && d.Scope != "chapter") ||
		d.Page < 1 || d.Page > maxDocumentPages ||
		len(d.SourceLabel) == 0 || len(d.SourceLabel) > 96 || !utf8.ValidString(d.SourceLabel) ||
		validMillis(d.Updated) != d.Updated ||
		len(d.Cards) == 0 || len(d.Cards) > studyMaxCards {
		return false
	}
	for _, c := range d.Cards {
		if !utf8.ValidString(c.Front) || !utf8.ValidString(c.Back) ||
			strings.TrimSpace(c.Front) == "" || strings.TrimSpace(c.Back) == "" ||
			len(c.Front) > studyMaxFrontBytes || len(c.Back) > studyMaxBackBytes {
			return false
		}
	}
	return true
}

func decodeStudyRequest(raw []byte) (studyRequest, bool) {
	q := studyRequest{extra: make(map[string]json.RawMessage)}
	d := json.NewDecoder(bytes.NewReader(raw))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(raw) {
		return q, false
	}
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		var value json.RawMessage
		if err != nil || !ok || len(key) > 32 || len(q.extra) >= 16 || q.extra[key] != nil || d.Decode(&value) != nil {
			return q, false
		}
		q.extra[key] = value
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 ||
		!q.take("session", &q.session) || q.session == "" || !q.take("action", &q.action) || !q.take("id", &q.id) {
		return q, false
	}
	q.id = historyUUID(q.id)
	if q.id == "" {
		return q, false
	}
	switch q.action {
	case "load", "clear":
		return q, len(q.extra) == 0
	case "generate":
		if !q.take("mode", &q.mode) || (q.mode != "quiz" && q.mode != "flashcards") ||
			!q.take("scope", &q.scope) || (q.scope != "page" && q.scope != "selection" && q.scope != "chapter") ||
			!q.take("page", &q.page) || q.page < 1 || q.page > maxDocumentPages {
			return q, false
		}
		if q.extra["pages"] != nil {
			if !q.take("pages", &q.pages) || q.pages < q.page || q.pages > maxDocumentPages {
				return q, false
			}
		} else if q.scope != "chapter" {
			return q, false
		}
		if q.extra["pageId"] != nil {
			if !q.take("pageId", &q.pageID) {
				return q, false
			}
			q.pageID = historyUUID(q.pageID)
			if q.pageID == "" {
				return q, false
			}
		}
		q.count = studyDefaultCards
		if q.extra["count"] != nil {
			if !q.take("count", &q.count) || q.count < studyMinCards || q.count > studyMaxCards {
				return q, false
			}
		}
		if q.scope == "selection" {
			if !q.take("region", &q.region) || q.region == nil || !q.take("viewport", &q.viewport) || q.viewport == nil {
				return q, false
			}
			if q.extra["pageAspect"] != nil {
				if !q.take("pageAspect", &q.pageAspect) || q.pageAspect == nil {
					return q, false
				}
			}
			src := q.selectionSource()
			if !src.valid() {
				return q, false
			}
		}
		return q, len(q.extra) == 0
	default:
		return q, false
	}
}

func (q studyRequest) selectionSource() contextSource {
	return contextSource{
		Scope:      "box",
		ID:         q.id,
		Page:       q.page,
		Pages:      q.pages,
		PageID:     q.pageID,
		Image:      false,
		Stamp:      "study",
		Region:     q.region,
		Viewport:   q.viewport,
		PageAspect: q.pageAspect,
	}
}

func extractStudySource(ctx context.Context, root string, q studyRequest) (string, string, *problem) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	dir, err := libraryDirectory(root)
	if err != nil {
		return "", "", contextUnavailable
	}
	defer dir.Close()
	if _, ok := lookupDocument(ctx, dir, q.id); !ok {
		return "", "", contextUnavailable
	}
	book, err := openSavedBook(dir, q.id)
	if err != nil {
		return "", "", contextUnavailable
	}
	defer book.close()
	count := book.load(ctx)
	if count <= 0 || ctx.Err() != nil {
		return "", "", contextUnavailable
	}
	var text, label string
	switch q.scope {
	case "selection":
		data, issue := book.review(ctx, q.selectionSource(), count)
		if ctx.Err() != nil {
			return "", "", &problem{504, "Saved content took too long to read. Try a smaller area."}
		}
		if issue != nil {
			return "", "", issue
		}
		text = data.text
		label = fmt.Sprintf("Selection · Page %d", q.page)
	case "page":
		if book.kind == "epub" {
			return "", "", &problem{422, "EPUB pages need a rendered PDF, or choose Chapter mode."}
		}
		if count != len(book.pages) || count != q.pages || q.page > count || (q.pageID != "" && book.pages[q.page-1].id != q.pageID) {
			return "", "", contextUnmapped
		}
		rawText, issue := readStudyPageText(ctx, book, q.page)
		if issue != nil {
			return "", "", issue
		}
		text = rawText
		label = fmt.Sprintf("Page %d", q.page)
	case "chapter":
		if book.kind == "epub" {
			if book.epub == nil || q.page > count {
				return "", "", contextUnmapped
			}
			raw, err := book.epub.readChapter(ctx, q.page)
			if err != nil {
				if err == errEPUBLimit {
					return "", "", contextLimit
				}
				if err == errEPUBNoText {
					return "", "", contextMissingText
				}
				return "", "", contextUnavailable
			}
			if len(raw) > maxContextText {
				return "", "", contextLimit
			}
			text = savedPageText(raw)
			if text == "" {
				return "", "", contextMissingText
			}
			label = fmt.Sprintf("Chapter %d", q.page)
		} else {
			if count != len(book.pages) || (q.pages != 0 && count != q.pages) || q.page > count || (q.pageID != "" && book.pages[q.page-1].id != q.pageID) {
				return "", "", contextUnmapped
			}
			rawText, issue := readStudyPageText(ctx, book, q.page)
			if issue != nil {
				return "", "", issue
			}
			text = rawText
			label = fmt.Sprintf("Page %d", q.page)
		}
	default:
		return "", "", contextUnavailable
	}
	if len(text) > maxContextText {
		return "", "", contextLimit
	}
	if len(text) > studyMaxSourceBytes {
		end := studyMaxSourceBytes
		for end > 0 && !utf8.RuneStart(text[end]) {
			end--
		}
		text = strings.TrimSpace(text[:end])
	}
	if text == "" {
		return "", "", contextMissingText
	}
	return text, label, nil
}

// Read strictly text-only content from one authorized saved page (no images, no OCR).
func readStudyPageText(ctx context.Context, b *savedBook, page int) (string, *problem) {
	if b.kind == "pdf" && b.pdf == nil {
		return "", contextUnavailable
	}
	var parts []string
	switch b.kind {
	case "pdf":
		if phys := b.pages[page-1].physical; phys > 0 {
			t, _, err := b.pdf.readPage(ctx, phys, false)
			if err != nil {
				return "", contextUnavailable
			}
			if len(t) > maxContextText {
				return "", contextLimit
			}
			if clean := savedPageText(t); clean != "" {
				parts = append(parts, clean)
			}
		}
		if f := b.scene(page); f != nil {
			t, _, err := readScene(ctx, f, false)
			f.Close()
			if err == errSceneLimit {
				return "", contextLimit
			}
			if err == nil {
				if len(t) > maxContextText {
					return "", contextLimit
				}
				if clean := savedPageText(t); clean != "" {
					parts = append(parts, clean)
				}
			}
		}
	case "notebook":
		f := b.scene(page)
		if f == nil {
			return "", contextUnavailable
		}
		t, _, err := readScene(ctx, f, false)
		f.Close()
		if err == errSceneLimit {
			return "", contextLimit
		}
		if err != nil {
			return "", contextUnavailable
		}
		if len(t) > maxContextText {
			return "", contextLimit
		}
		if clean := savedPageText(t); clean != "" {
			parts = append(parts, clean)
		}
	default:
		return "", contextUnavailable
	}
	joined := strings.Join(parts, "\n\n")
	if len(joined) > maxContextText {
		return "", contextLimit
	}
	if strings.TrimSpace(joined) == "" {
		return "", contextMissingText
	}
	return joined, nil
}

func (b *bridge) serveStudy(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if !checkStrictLocalHeader(r, "X-InkBot-Study") {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	if !checkStrictJSONContentType(r) {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, studyRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid study request size.")
		return
	}
	q, ok := decodeStudyRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid study request.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if b.study == nil {
		fail(w, http.StatusForbidden, "Local study storage is unavailable.")
		return
	}
	switch q.action {
	case "load", "clear":
		out, issue := b.applyStudyLocal(r.Context(), q)
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, out)
	case "generate":
		b.generateStudy(w, r, q)
	}
}

func (b *bridge) applyStudyLocal(ctx context.Context, q studyRequest) (any, *problem) {
	s := b.study
	s.mu.Lock()
	defer s.mu.Unlock()
	scope, err := b.historyScope()
	if err != nil && !errors.Is(err, errLogin) {
		return nil, &problem{http.StatusServiceUnavailable, "Account settings unavailable. Retry Study shortly."}
	}
	if scope != s.scope {
		return nil, &problem{http.StatusConflict, "InkBot account changed. Reopen the panel."}
	}
	if q.action == "load" {
		deck, issue := s.loadDeck(ctx, q.id)
		if issue != nil {
			return nil, issue
		}
		return map[string]any{"deck": deck}, nil
	}
	if issue := s.clearDeck(ctx, q.id); issue != nil {
		return nil, issue
	}
	return map[string]bool{"ok": true}, nil
}

func (b *bridge) generateStudy(w http.ResponseWriter, r *http.Request, q studyRequest) {
	// Strict Document Access permission check BEFORE reading any file or calling a model.
	if b.demo {
		fail(w, http.StatusForbidden, "Study mode requires a live provider. Demo cannot read saved documents.")
		return
	}
	root := b.libraryRoot()
	if root == "" {
		fail(w, http.StatusForbidden, "Study mode requires document tools enabled for this provider.")
		return
	}
	if !b.access.current().Text {
		fail(w, http.StatusForbidden, "Saved text is off. Turn on Saved text in Sharing › Document access to generate study cards.")
		return
	}
	slot := &activeChat{done: make(chan struct{})}
	if !b.active.CompareAndSwap(nil, slot) {
		fail(w, http.StatusLocked, "Finish the current request first.")
		return
	}
	defer func() {
		b.active.Store(nil)
		close(slot.done)
	}()
	if b.updates.installing() {
		fail(w, http.StatusLocked, "InkBot is restarting for an update.")
		return
	}
	initialScope, err := b.historyScope()
	if err != nil || initialScope == "" || initialScope != b.study.scope {
		fail(w, http.StatusConflict, "InkBot account changed. Reopen the panel.")
		return
	}
	timeout := b.chatTimeout()
	if timeout > defaultChatTimeout*time.Second {
		_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(timeout + 20*time.Second))
	}
	ctx, cancel := context.WithTimeout(r.Context(), timeout)
	defer cancel()
	text, sourceLabel, issue := extractStudySource(ctx, root, q)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	// Re-verify Document Access and active scope before contacting any provider.
	if !b.access.current().Text || b.libraryRoot() != root {
		fail(w, http.StatusForbidden, "Saved text is off. Turn on Saved text in Sharing › Document access to generate study cards.")
		return
	}
	if nowScope, err := b.historyScope(); err != nil || nowScope != initialScope {
		fail(w, http.StatusConflict, "InkBot account changed. Reopen the panel.")
		return
	}
	messages := buildStudyPrompt(q.mode, sourceLabel, text, q.count)
	step := b.api.step
	if b.plan != nil {
		step = b.plan.step
	} else if b.completions != nil {
		step = b.completions.step
	}
	// Isolated single turn: zero chat history, zero document tools, zero web search.
	reply, issue := runQuestion(ctx, messages, toolGrant{}, step)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	cards, ok := parseStudyCards(reply, q.count)
	if !ok {
		fail(w, http.StatusBadGateway, "Model response could not be parsed into study cards. Try again or use a different model.")
		return
	}
	deck := studyDeck{
		Mode:        q.mode,
		Scope:       q.scope,
		Page:        q.page,
		SourceLabel: sourceLabel,
		Updated:     validMillis(time.Now().UnixMilli()),
		Cards:       cards,
	}
	b.study.mu.Lock()
	defer b.study.mu.Unlock()
	if nowScope, err := b.historyScope(); err != nil || nowScope != b.study.scope {
		fail(w, http.StatusConflict, "InkBot account changed. Reopen the panel.")
		return
	}
	if issue := b.study.saveDeck(ctx, q.id, deck); issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deck": deck})
}
