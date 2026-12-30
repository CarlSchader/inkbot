package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"
)

const (
	draftsDirName      = "inkbot-drafts"
	draftsMaxPerDoc    = 8
	draftsDocBytes     = 1 << 20
	draftsTotalBytes   = 16 << 20
	draftsMaxFiles     = 256
	draftsRequestBytes = 512 << 10
)

type draftStore struct {
	mu          sync.Mutex
	closed      bool
	path, scope string
	owner       os.FileInfo
}

type storedDraft struct {
	ID      string `json:"id"`
	Text    string `json:"text"`
	Ink     *ink   `json:"ink,omitempty"`
	Mode    string `json:"mode"`
	Page    int    `json:"page,omitempty"`
	SavedAt int64  `json:"savedAt"`
}

type draftSummary struct {
	DraftID string `json:"draftId"`
	Preview string `json:"preview"`
	Mode    string `json:"mode"`
	HasText bool   `json:"hasText"`
	HasInk  bool   `json:"hasInk"`
	Page    int    `json:"page"`
	SavedAt int64  `json:"savedAt"`
}

type draftDetail struct {
	DraftID string `json:"draftId"`
	Text    string `json:"text"`
	Ink     *ink   `json:"ink,omitempty"`
	Mode    string `json:"mode"`
	HasText bool   `json:"hasText"`
	HasInk  bool   `json:"hasInk"`
	Page    int    `json:"page"`
	SavedAt int64  `json:"savedAt"`
}

type draftRequest struct {
	session, id, action, draftID string
	text, mode                   string
	ink                          *ink
	page                         int
	extra                        map[string]json.RawMessage
}

func (q *draftRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func validMillis(ms int64) int64 {
	if ms < 0 || ms > 253402300799999 {
		return 0
	}
	return ms
}

func draftPreview(text string, hasInk bool) string {
	clean := strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			return ' '
		}
		return r
	}, documentUUID.ReplaceAllString(text, "[id]"))
	clean = strings.Join(strings.Fields(clean), " ")
	if clean == "" {
		if hasInk {
			return "Ink draft"
		}
		return "Draft"
	}
	if r := []rune(clean); len(r) > 96 {
		return string(r[:95]) + "…"
	}
	return clean
}

func (d storedDraft) summary() draftSummary {
	hasText := strings.TrimSpace(d.Text) != ""
	hasInk := d.Ink != nil
	return draftSummary{
		DraftID: d.ID,
		Preview: draftPreview(d.Text, hasInk),
		Mode:    d.Mode,
		HasText: hasText,
		HasInk:  hasInk,
		Page:    d.Page,
		SavedAt: d.SavedAt,
	}
}

func (d storedDraft) detail() draftDetail {
	return draftDetail{
		DraftID: d.ID,
		Text:    d.Text,
		Ink:     d.Ink,
		Mode:    d.Mode,
		HasText: strings.TrimSpace(d.Text) != "",
		HasInk:  d.Ink != nil,
		Page:    d.Page,
		SavedAt: d.SavedAt,
	}
}

func validDraftContent(text string, drawing *ink, mode string, page int) bool {
	if mode != "type" && mode != "ink" {
		return false
	}
	if page < 0 || page > historyLastPage {
		return false
	}
	if !utf8.ValidString(text) || len(text) > maxUserBytes {
		return false
	}
	if strings.TrimSpace(text) == "" && drawing == nil {
		return false
	}
	if drawing != nil {
		if drawing.Width != 1440 || drawing.Height != 720 || drawing.validate() != nil {
			return false
		}
	}
	return true
}

func localDrafts(b *bridge) *draftStore {
	if !historyTablet() {
		return nil
	}
	config, err := profileConfigDir(true)
	if err != nil {
		return nil
	}
	path := filepath.Join(config, draftsDirName)
	if checkProfileDir(path, true, true) != nil {
		return nil
	}
	return newDraftStore(path, b)
}

func newDraftStore(path string, b *bridge) *draftStore {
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
	return &draftStore{path: path, owner: owner, scope: scope}
}

func (s *draftStore) close() {
	if s != nil {
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
	}
}

// Strict loopback-only JSON request decoding; never echoes untrusted input.
func decodeDraftRequest(raw []byte) (draftRequest, bool) {
	q := draftRequest{extra: make(map[string]json.RawMessage)}
	d := json.NewDecoder(bytes.NewReader(raw))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(raw) {
		return q, false
	}
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		var value json.RawMessage
		if err != nil || !ok || len(key) > 32 || len(q.extra) >= 12 || q.extra[key] != nil || d.Decode(&value) != nil {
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
	case "list", "clear":
		return q, len(q.extra) == 0
	case "load", "delete":
		if !q.take("draftId", &q.draftID) || !validRequestID(q.draftID) {
			return q, false
		}
		return q, len(q.extra) == 0
	case "save":
		if !q.take("text", &q.text) || !q.take("mode", &q.mode) {
			return q, false
		}
		if q.extra["page"] != nil && !q.take("page", &q.page) {
			return q, false
		}
		if rawInk := q.extra["ink"]; rawInk != nil {
			delete(q.extra, "ink")
			if bytes.Equal(rawInk, []byte("null")) {
				return q, false
			}
			drawing := &ink{}
			if !contextObject(rawInk, map[string]any{"width": &drawing.Width, "height": &drawing.Height, "strokes": &drawing.Strokes}) {
				return q, false
			}
			q.ink = drawing
		}
		return q, len(q.extra) == 0 && validDraftContent(q.text, q.ink, q.mode, q.page)
	default:
		return q, false
	}
}

func checkStrictLocalHeader(r *http.Request, optHeader string) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	opt := r.Header.Values(optHeader)
	if err != nil || !net.ParseIP(host).IsLoopback() || r.URL.RawPath != "" || r.URL.RawQuery != "" || r.URL.ForceQuery || len(opt) != 1 || opt[0] != "1" {
		return false
	}
	for _, name := range []string{"Origin", "Sec-Fetch-Site", "Authorization", "Proxy-Authorization", "Cookie", "Content-Encoding"} {
		if len(r.Header.Values(name)) != 0 {
			return false
		}
	}
	return true
}

func checkStrictJSONContentType(r *http.Request) bool {
	media, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "application/json" || len(r.Header.Values("Content-Type")) != 1 {
		return false
	}
	return len(params) == 0 || (len(params) == 1 && strings.EqualFold(params["charset"], "UTF-8"))
}

// Local-only queued draft store. Saving or loading a draft never contacts a
// provider or triggers /v1/chat; the user must explicitly review and tap Send.
func (b *bridge) serveDrafts(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if !checkStrictLocalHeader(r, "X-InkBot-Drafts") {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	if !checkStrictJSONContentType(r) {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, draftsRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid draft request size.")
		return
	}
	q, ok := decodeDraftRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid draft request.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if b.drafts == nil {
		fail(w, http.StatusForbidden, "Local draft queue is unavailable.")
		return
	}
	out, issue := b.applyDrafts(r.Context(), q)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

func (b *bridge) applyDrafts(ctx context.Context, q draftRequest) (any, *problem) {
	s := b.drafts
	s.mu.Lock()
	defer s.mu.Unlock()
	scope, err := b.historyScope()
	if err != nil && !errors.Is(err, errLogin) {
		return nil, &problem{http.StatusServiceUnavailable, "Account settings unavailable. Retry drafts shortly."}
	}
	if scope != s.scope {
		return nil, &problem{http.StatusConflict, "InkBot account changed. Reopen the panel."}
	}
	return s.apply(ctx, q)
}
