package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

const (
	maxBodyBytes  = 8 << 20
	maxMessages   = 11
	maxUserBytes  = 4096
	maxReplyBytes = 32768
)

type bridge struct {
	demo        bool
	api         claudeClient
	plan        *chatGPTClient
	completions *completionsClient
	session     string // random instance ID, not an OAuth credential
	busy        atomic.Bool
	views       *viewServer
}

func (b *bridge) provider() string {
	if b.demo {
		return "demo"
	}
	if b.plan != nil {
		return "chatgpt"
	}
	if b.completions != nil {
		return b.completions.profile.Provider
	}
	return "anthropic"
}

func (b *bridge) libraryRoot() string {
	if b.demo || (b.completions != nil && !b.completions.profile.Tools) {
		return ""
	}
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return ""
	}
	return filepath.Join(home, defaultLibraryRoot)
}

type chatRequest struct {
	Session   string           `json:"session,omitempty"`
	Messages  history          `json:"messages"`
	Context   *pageContext     `json:"context"`
	PageImage json.RawMessage  `json:"pageImage"`
	Documents *documentRequest `json:"documents,omitempty"`
}

type message struct {
	Role string `json:"role"`
	Text string `json:"text"`
	Ink  *ink   `json:"ink,omitempty"`
}

type history []message

func (h *history) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]message)(h), maxMessages)
}

var errListLimit = errors.New("Too many messages, ink strokes or points.")

// Stop before growing a large slice. An 8 MiB body can otherwise decode to
// millions of empty messages or strokes even though none would pass validation.
func decodeList[T any](raw []byte, list *[]T, limit int) error {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if start, err := dec.Token(); err != nil || start != json.Delim('[') {
		return errors.New("expected an array")
	}
	*list = nil
	for dec.More() {
		if len(*list) >= limit {
			return errListLimit
		}
		var item T
		if err := dec.Decode(&item); err != nil {
			return err
		}
		*list = append(*list, item)
	}
	_, err := dec.Token()
	return err
}

func (b *bridge) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	// Only the native Qt client needs access. Also pin Host to prevent DNS rebinding.
	if r.Host != listenAddr || len(r.Header.Values("Origin")) != 0 || r.Header.Get("Sec-Fetch-Site") != "" {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	switch r.URL.Path {
	case "/health":
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", "GET")
			fail(w, http.StatusMethodNotAllowed, "Use GET.")
			return
		}
		health := map[string]any{"ok": true, "demo": b.demo, "provider": b.provider(), "session": b.session}
		if b.views.available() {
			health["rmShot"] = true
		}
		if root := b.libraryRoot(); root != "" && documentLibraryAvailable(root) {
			health["documents"] = true
		}
		writeJSON(w, http.StatusOK, health)
	case "/v1/view/reserve", "/v1/view/claim", "/v1/view/discard":
		b.views.serve(w, r)
	case "/v1/chat":
		if r.Method != http.MethodPost {
			w.Header().Set("Allow", "POST")
			fail(w, http.StatusMethodNotAllowed, "Use POST.")
			return
		}
		b.chat(w, r)
	default:
		fail(w, http.StatusNotFound, "Unknown endpoint.")
	}
}

func (b *bridge) chat(w http.ResponseWriter, r *http.Request) {
	media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "application/json" {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	// Reject, don't queue: a second tap must not turn into another paid request.
	if !b.busy.CompareAndSwap(false, true) {
		fail(w, http.StatusTooManyRequests, "A request is already in progress.")
		return
	}
	defer b.busy.Store(false)

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			fail(w, http.StatusRequestEntityTooLarge, "Chat exceeds 8 MiB. Remove the page image or start a new chat.")
		} else {
			fail(w, http.StatusBadRequest, "Could not read chat.")
		}
		return
	}
	var chat chatRequest
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	err = dec.Decode(&chat)
	if errors.Is(err, errListLimit) {
		fail(w, http.StatusBadRequest, errListLimit.Error())
		return
	}
	if err != nil || !utf8.Valid(body) || len(bytes.TrimSpace(body[dec.InputOffset():])) != 0 {
		fail(w, http.StatusBadRequest, "Invalid chat JSON. Use integer [x,y] ink points.")
		return
	}
	// Never send an old panel's history to a newly connected account.
	// Legacy clients can only use demo or Claude without document access.
	needsSession := b.plan != nil || b.completions != nil || (chat.Documents != nil && !b.demo)
	if (chat.Session != "" && chat.Session != b.session) || (needsSession && chat.Session == "") {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel and start a new chat.")
		return
	}
	if err := validate(chat.Messages); err != nil {
		fail(w, http.StatusBadRequest, err.Error())
		return
	}
	// A single deadline covers the entire question, not each tool round.
	ctx, cancel := context.WithTimeout(r.Context(), 95*time.Second)
	defer cancel()
	var docs *documentTools
	if chat.Documents != nil {
		if root := b.libraryRoot(); root != "" {
			docs, err = newDocumentTools(ctx, root, chat.Documents, chat.Context)
			if err != nil {
				fail(w, http.StatusBadRequest, err.Error())
				return
			}
		}
	}
	references, err := chat.references(docs.location())
	if err != nil {
		fail(w, http.StatusBadRequest, err.Error())
		return
	}
	messages, err := prepareMessages(chat.Messages, references)
	if err != nil {
		fail(w, http.StatusInternalServerError, "Could not prepare handwriting image.")
		return
	}
	if b.demo {
		writeJSON(w, http.StatusOK, map[string]string{"reply": chat.demoReply()})
		return
	}
	var grant toolGrant
	if docs != nil {
		grant = toolGrant{library: chat.Documents.Library, images: chat.Documents.Images, invoke: docs.call}
	}
	step := b.api.step
	if b.plan != nil {
		step = b.plan.step
	} else if b.completions != nil {
		step = b.completions.step
	}
	reply, issue := runQuestion(ctx, messages, grant, step)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		Reply   string   `json:"reply"`
		Sources []string `json:"sources,omitempty"`
	}{reply, docs.sources()})
}

func (c *chatRequest) demoReply() string {
	last := c.Messages[len(c.Messages)-1]
	kind := "text"
	if last.Ink != nil {
		kind = "ink"
		if strings.TrimSpace(last.Text) != "" {
			kind = "text and ink"
		}
	}
	var extras []string
	if c.Context != nil {
		extras = append(extras, "context")
	}
	if c.PageImage != nil {
		extras = append(extras, "page image")
	}
	if len(extras) != 0 {
		kind += " with " + strings.Join(extras, " and ")
	}
	return "Offline demo: received your " + kind + ". Nothing was sent to an AI service."
}

// Only fixed validation messages are safe to show. Never echo the input or a decoder error.
func validate(messages []message) error {
	if len(messages) > maxMessages || len(messages)%2 != 1 {
		return errors.New("Send up to five conversation pairs and one new message.")
	}
	for i, m := range messages {
		if i%2 == 1 {
			if m.Role != "assistant" || m.Ink != nil || strings.TrimSpace(m.Text) == "" || len(m.Text) > maxReplyBytes {
				return errors.New("Invalid assistant history. Start a new chat.")
			}
			continue
		}
		if m.Role != "user" || (strings.TrimSpace(m.Text) == "" && m.Ink == nil) {
			return errors.New("Each user message needs text or handwriting.")
		}
		if len(m.Text) > maxUserBytes {
			return errors.New("Shorten the message to 4096 UTF-8 bytes.")
		}
		if m.Ink != nil {
			if err := m.Ink.validate(); err != nil {
				return err
			}
		}
	}
	return nil
}

func fail(w http.ResponseWriter, status int, text string) {
	writeJSON(w, status, map[string]string{"error": text})
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
