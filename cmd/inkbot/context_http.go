package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"mime"
	"net"
	"net/http"
	"unicode/utf8"
)

const (
	maxContextRequest  = 512 << 10 // one bounded user message, never an uploaded document
	maxContextResponse = 6 << 20   // 4 MiB PNG as base64, escaped UTF-8 text and envelope
)

type contextReview struct {
	Ticket string        `json:"ticket"`
	Source contextSource `json:"source"`
}

func contextObject(data []byte, fields map[string]any) bool {
	d := json.NewDecoder(bytes.NewReader(data))
	d.DisallowUnknownFields()
	return utf8.Valid(data) && readChatObject(d, fields) == nil && len(bytes.TrimSpace(data[d.InputOffset():])) == 0
}

func (s *contextSource) UnmarshalJSON(data []byte) error {
	fields := map[string]any{
		"scope": &s.Scope, "id": &s.ID, "page": &s.Page, "pages": &s.Pages, "pageId": &s.PageID,
		"image": &s.Image, "region": &s.Region, "viewport": &s.Viewport, "pageAspect": &s.PageAspect, "stamp": &s.Stamp,
	}
	if !contextObject(data, fields) || !s.valid() || fields["image"] != nil ||
		(fields["pageId"] == nil && s.PageID == "") || (fields["region"] == nil && s.Region == nil) ||
		(fields["viewport"] == nil && s.Viewport == nil) || (fields["pageAspect"] == nil && s.PageAspect == nil) {
		return errChatObject
	}
	return nil
}

func validReviewTicket(ticket string) bool {
	return len(ticket) == 64 && validRequestID(ticket[:32]) && validRequestID(ticket[32:])
}

func (r *contextReview) UnmarshalJSON(data []byte) error {
	if !contextObject(data, map[string]any{"ticket": &r.Ticket, "source": &r.Source}) || !validReviewTicket(r.Ticket) || !r.Source.valid() {
		return errChatObject
	}
	return nil
}

// Require an unambiguous draft at both ends, without changing legacy decoding.
type contextDraft message

func (m *contextDraft) UnmarshalJSON(raw []byte) error {
	var drawing json.RawMessage
	var text *string
	if !contextObject(raw, map[string]any{"role": &m.Role, "text": &text, "ink": &drawing}) || text == nil {
		return errChatObject
	}
	m.Text = *text
	if drawing != nil {
		m.Ink = &ink{}
		if !contextObject(drawing, map[string]any{"width": &m.Ink.Width, "height": &m.Ink.Height, "strokes": &m.Ink.Strokes}) {
			return errChatObject
		}
	}
	return nil
}

func localContextRequest(r *http.Request) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	return err == nil && net.ParseIP(host).IsLoopback() && r.URL.RawPath == "" && r.URL.RawQuery == "" &&
		!r.URL.ForceQuery && len(r.Header.Values("Sec-Fetch-Site")) == 0 && len(r.Header.Values("Content-Type")) == 1
}

// readChatObject removes each key it sees. For a reviewed turn the ordinary
// fields must be completely absent, not even explicit false/null placeholders.
func validContextChat(r *http.Request, chat *chatRequest, remaining map[string]any, raw []byte) bool {
	if !localContextRequest(r) || len(raw) > maxContextRequest || chat.Session == "" || !validRequestID(chat.RequestID) || len(chat.Messages) != 1 {
		return false
	}
	for _, field := range []string{"context", "documents", "pageImage", "webSearch", "webEngine"} {
		if remaining[field] == nil {
			return false
		}
	}
	var strict struct{ Messages []contextDraft }
	return json.Unmarshal(raw, &strict) == nil && len(strict.Messages) == 1
}

type contextPreview struct {
	Ticket string `json:"ticket"`
	Text   string `json:"text"`
	Image  string `json:"image,omitempty"`
	Unit   string `json:"unit"`
	Units  int    `json:"units"`
}

func (b *bridge) serveContext(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/v1/document-discard" {
		var id string
		if !b.readSettingRequest(w, r, map[string]any{"ticket": &id}) {
			return
		}
		if !validReviewTicket(id) {
			fail(w, 400, "Invalid review ticket.")
			return
		}
		b.reviews.take(id)
		writeJSON(w, 200, map[string]bool{"ok": true})
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, 405, "Use POST.")
		return
	}
	if !localContextRequest(r) {
		fail(w, 403, "Only local app requests are accepted.")
		return
	}
	if media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || media != "application/json" {
		fail(w, 415, "Send application/json.")
		return
	}
	epoch := b.reviews.epoch.Load()
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxContextRequest))
	if err != nil {
		fail(w, 413, "Invalid review request size.")
		return
	}
	var session string
	var src contextSource
	var draft contextDraft
	if !contextObject(raw, map[string]any{"session": &session, "source": &src, "message": &draft}) ||
		session == "" || !src.valid() || validate([]message{message(draft)}) != nil {
		fail(w, 400, "Invalid review. Check your question and the selected area.")
		return
	}
	if session != b.session {
		fail(w, 409, "InkBot changed. Reopen the panel.")
		return
	}
	// Share admission with paid chats and settings, but never hold the
	// slot while the user reads the review. No provider or web requests.
	slot := &activeChat{done: make(chan struct{})}
	if !b.active.CompareAndSwap(nil, slot) {
		fail(w, 423, "Finish the current request first.")
		return
	}
	defer func() {
		b.active.Store(nil)
		close(slot.done)
	}()
	if b.updates.installing() {
		fail(w, 423, "InkBot is restarting for an update.")
		return
	}
	if epoch != b.reviews.epoch.Load() {
		fail(w, contextStale.status, contextStale.message)
		return
	}
	p, issue := b.prepareContext(r.Context(), src, message(draft))
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	out := contextPreview{Ticket: p.id, Text: p.data.text, Unit: p.data.unit, Units: p.data.units}
	if p.data.png != nil {
		out.Image = pagePrefix + base64.StdEncoding.EncodeToString(p.data.png)
	}
	data, err := json.Marshal(out)
	if err != nil || len(data) > maxContextResponse || r.Context().Err() != nil {
		b.reviews.take(p.id)
		fail(w, 413, contextLimit.message)
		return
	}
	if n, err := w.Write(data); err != nil || n != len(data) {
		b.reviews.take(p.id)
	}
}
