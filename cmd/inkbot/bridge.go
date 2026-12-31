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
	connections bool   // verified tablet service; settings still require explicit review
	switched    bool   // no sessionless legacy chat after a connection change
	active      atomic.Pointer[activeChat]
	handles     chatHandles
	views       *viewServer
	reviews     contextTickets
	exports     exportTickets
	updates     *updateManager
	history     *historyStore
	drafts      *draftStore
	study       *studyStore
	semantic    *semanticStore
	layout      layoutSettings
	launcher    launcherSettings
	access      documentSettings
	web         webSettings
	search      webLookup // only real startup installs the network transport
}

func (b *bridge) webCapable() bool {
	return b.search != nil && !b.demo && (b.completions == nil || b.completions.profile.Tools)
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

func (b *bridge) activeConnection() string {
	if b.completions != nil && b.completions.profile.CustomName != "" {
		return "custom:" + b.completions.profile.CustomName
	}
	return b.provider()
}

func (b *bridge) chatTimeout() time.Duration {
	if b.completions != nil && b.completions.profile.TimeoutSeconds > 0 {
		return time.Duration(b.completions.profile.TimeoutSeconds) * time.Second
	}
	return defaultChatTimeout * time.Second
}

// Report the actual running model, not an on-disk replacement or a catalog
// guess. A manually configured credential or URL is not a public model ID.
func (b *bridge) runningOpenRouterModel() string {
	if b.provider() != "openrouter" {
		return ""
	}
	p := b.completions.profile
	if !validOpenRouterID(p.Model) || (p.APIKey != "" && strings.Contains(p.Model, p.APIKey)) {
		return ""
	}
	return p.Model
}

func (b *bridge) runningCustomModel() string {
	if b.provider() != "custom" || b.completions == nil {
		return ""
	}
	p := b.completions.profile
	if !validOpenRouterID(p.Model) || !publicConnectionValue(p.Model, p.APIKey) {
		return ""
	}
	return p.Model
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

// Local document store root for strictly offline, local-only features
// (standalone PDF export and local library search). Never grants AI tools.
func (b *bridge) documentStoreRoot() string {
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return ""
	}
	root := filepath.Join(home, defaultLibraryRoot)
	if !documentLibraryAvailable(root) {
		return ""
	}
	return root
}

type chatRequest struct {
	Stream    bool             `json:"stream,omitempty"`
	WebSearch bool             `json:"webSearch,omitempty"`
	WebEngine string           `json:"webEngine,omitempty"`
	RequestID string           `json:"requestId,omitempty"`
	Session   string           `json:"session,omitempty"`
	Messages  history          `json:"messages"`
	Context   *pageContext     `json:"context"`
	PageImage json.RawMessage  `json:"pageImage"`
	Documents *documentRequest `json:"documents,omitempty"`
}

var errChatObject = errors.New("Invalid chat JSON. Use integer [x,y] ink points.")

// A duplicate scope, selection flag or coordinate could change the authorized
// rectangle into a different area or an ordinary, wider document request.
// Decode each of these small objects once, with exact names and no last-wins
// semantics. Large message/ink arrays still use their existing bounded readers.
func readChatObject(d *json.Decoder, fields map[string]any) error {
	if v, err := d.Token(); err != nil || v != json.Delim('{') {
		return errChatObject
	}
	for d.More() {
		v, err := d.Token()
		key, ok := v.(string)
		if err != nil || !ok || fields[key] == nil {
			return errChatObject
		}
		target := fields[key]
		delete(fields, key)
		if flag, isFlag := target.(*bool); isFlag {
			// Decode(&bool) accepts null, which must not unset an explicit scope.
			val, err := d.Token()
			if *flag, ok = val.(bool); err != nil || !ok {
				return errChatObject
			}
		} else if err := d.Decode(target); err != nil {
			return err
		}
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') {
		return errChatObject
	}
	return nil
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
		if !b.demo {
			if v := r.Header.Values("X-InkBot-Cancel"); len(v) == 1 && v[0] == "1" {
				health["requestId"] = randomHex(16) // fresh per submit; not retained here
			}
			if b.completions == nil || !b.completions.profile.DisableStreaming {
				health["streaming"] = true
			}
		}
		if v := r.Header.Values("X-InkBot-Connections"); b.connections && len(v) == 1 && v[0] == "1" {
			health["connections"] = true
		}
		if v := r.Header.Values("X-InkBot-Custom"); len(v) == 1 && v[0] == "1" {
			if b.connections {
				health["customProfiles"] = true
			}
			if b.completions != nil && b.completions.profile.Provider == "custom" {
				if b.completions.profile.CustomName != "" {
					health["customName"] = b.completions.profile.CustomName
				}
				if id := b.runningCustomModel(); id != "" {
					health["customModel"] = id
				}
				if b.completions.profile.TimeoutSeconds > 0 {
					health["chatTimeoutSeconds"] = b.completions.profile.TimeoutSeconds
				}
			}
		}
		if v := r.Header.Values("X-InkBot-Drafts"); len(v) == 1 && v[0] == "1" && b.drafts != nil {
			health["drafts"] = true
		}
		if v := r.Header.Values("X-InkBot-Updates"); len(v) == 1 && v[0] == "1" {
			health["version"], health["updates"] = appVersion, b.updates != nil
		}
		if v := r.Header.Values("X-InkBot-History"); len(v) == 1 && v[0] == "1" && b.history != nil {
			health["history"] = true
			if v := r.Header.Values("X-InkBot-Threads"); len(v) == 1 && v[0] == "1" {
				health["historyThreads"] = true
			}
		}
		if v := r.Header.Values("X-InkBot-Layout"); len(v) == 1 && v[0] == "1" {
			health["layout"] = b.layout.current()
		}
		if v := r.Header.Values("X-InkBot-Launcher"); len(v) == 1 {
			switch v[0] {
			case "1":
				health["launcher"] = b.launcher.current().v1()
			case "2":
				health["launcher"] = b.launcher.current().v2()
			}
		}
		// Older panels name a different recipient. Don't offer them Web,
		// even as false: that would still show a misleading enable switch.
		if v := r.Header.Values("X-InkBot-Web"); len(v) == 1 && v[0] == "2" {
			if choice := b.webPreference(); choice != "" {
				health["webEngine"] = webEngine
				health["webSearch"] = choice == webOn
				health["webPending"] = choice == webPending
			}
		}
		if b.views.available() {
			health["rmShot"] = true
		}
		v := r.Header.Values("X-InkBot-Access")
		access := len(v) == 1 && v[0] == "1"
		if access {
			if id := b.runningOpenRouterModel(); id != "" {
				health["openRouterModel"] = id
			}
		}
		if root := b.libraryRoot(); root != "" && documentLibraryAvailable(root) {
			health["documents"] = true
			if access {
				health["documentAccess"] = b.access.current()
			}
			if v := r.Header.Values("X-InkBot-Actions"); len(v) == 1 && v[0] == "1" {
				health["documentActions"] = true
			}
			if v := r.Header.Values("X-InkBot-Context"); len(v) == 1 && v[0] == "1" {
				health["documentPreview"] = true
			}
			if v := r.Header.Values("X-InkBot-Study"); len(v) == 1 && v[0] == "1" && b.study != nil {
				health["study"] = true
			}
		}
		if b.documentStoreRoot() != "" {
			if v := r.Header.Values("X-InkBot-Export"); len(v) == 1 && v[0] == "1" {
				health["exportPdf"] = true
			}
			if v := r.Header.Values("X-InkBot-LibrarySearch"); len(v) == 1 && v[0] == "1" {
				health["librarySearch"] = true
			}
			if !b.demo && b.semantic != nil {
				if v := r.Header.Values("X-InkBot-Semantic"); len(v) == 1 && v[0] == "1" {
					summary := b.semantic.healthSummary()
					health["semantic"] = true
					health["semanticEnabled"] = summary.enabled
					health["semanticIndexedDocs"] = summary.indexedDocs
				}
			}
		}
		writeJSON(w, http.StatusOK, health)
	case "/v1/view/reserve", "/v1/view/claim", "/v1/view/discard":
		b.views.serve(w, r)
	case "/v1/layout":
		b.serveLayout(w, r)
	case "/v1/launcher":
		b.serveLauncher(w, r)
	case "/v1/document-preview", "/v1/document-discard":
		b.serveContext(w, r)
	case "/v1/document-access":
		b.serveDocumentAccess(w, r)
	case "/v1/export-pdf":
		b.serveExportPDF(w, r)
	case "/v1/library-search":
		b.serveLibrarySearch(w, r)
	case "/v1/semantic":
		b.serveSemantic(w, r)
	case "/v1/web":
		b.serveWeb(w, r)
	case "/v1/history":
		b.serveHistory(w, r)
	case "/v1/drafts":
		b.serveDrafts(w, r)
	case "/v1/study":
		b.serveStudy(w, r)
	case "/v1/update":
		b.update(w, r)
	case "/v1/chat/cancel":
		b.cancelChat(w, r)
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
	slot := &activeChat{accepted: make(chan struct{}), done: make(chan struct{})}
	if !b.active.CompareAndSwap(nil, slot) {
		fail(w, http.StatusTooManyRequests, "A request is already in progress.")
		return
	}
	defer func() {
		b.active.Store(nil)
		close(slot.done)
	}()
	if b.updates.installing() {
		fail(w, http.StatusServiceUnavailable, "InkBot is restarting for an update.")
		return
	}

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
	var review contextReview
	fields := map[string]any{
		"stream": &chat.Stream, "webSearch": &chat.WebSearch, "webEngine": &chat.WebEngine,
		"requestId": &chat.RequestID, "session": &chat.Session,
		"messages": &chat.Messages, "context": &chat.Context, "pageImage": &chat.PageImage, "documents": &chat.Documents,
		"review": &review,
	}
	err = readChatObject(dec, fields)
	if err == nil && !chat.WebSearch && fields["webEngine"] == nil {
		err = errChatObject
	}
	if err == nil && fields["review"] == nil && !validContextChat(r, &chat, fields, body) {
		err = errChatObject
	}
	if errors.Is(err, errListLimit) {
		fail(w, http.StatusBadRequest, errListLimit.Error())
		return
	}
	if err != nil || !utf8.Valid(body) || len(bytes.TrimSpace(body[dec.InputOffset():])) != 0 {
		fail(w, http.StatusBadRequest, errChatObject.Error())
		return
	}
	// Never send an old panel's history to a newly connected account.
	// Legacy clients can only use demo or Claude without document access.
	if chat.RequestID != "" && !validRequestID(chat.RequestID) {
		fail(w, http.StatusBadRequest, "Invalid request identifier.")
		return
	}
	needsSession := b.switched || chat.WebSearch || b.plan != nil || b.completions != nil || ((chat.Documents != nil || chat.RequestID != "") && !b.demo)
	if (chat.Session != "" && chat.Session != b.session) || (needsSession && chat.Session == "") {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel and start a new chat.")
		return
	}
	if err := validate(chat.Messages); err != nil {
		fail(w, http.StatusBadRequest, err.Error())
		return
	}
	// A single deadline covers the entire question, not each tool round.
	timeout := b.chatTimeout()
	if timeout > defaultChatTimeout*time.Second {
		_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(timeout + 20*time.Second))
	}
	ctx, cancel := context.WithTimeout(r.Context(), timeout)
	defer cancel()
	slot.id, slot.cancel = chat.RequestID, cancel
	close(slot.accepted)
	if review.Ticket == "" {
		b.reviews.invalidate()
	}
	if chat.RequestID != "" && !b.handles.consume(chat.RequestID) {
		if review.Ticket != "" {
			b.reviews.take(review.Ticket)
		}
		fail(w, http.StatusGone, "This question was stopped or already submitted.")
		return
	}
	if chat.WebSearch && (chat.WebEngine != webEngine || b.webPreference() != webOn) {
		fail(w, http.StatusForbidden, "Web search is off or unavailable. Check Web before sending again.")
		return
	}
	var docs *documentTools
	if req := chat.Documents; req != nil {
		root := b.libraryRoot()
		if req.Selection && (root == "" || chat.PageImage != nil || req.Library) {
			fail(w, http.StatusBadRequest, errSelection.Error())
			return
		}
		if root != "" {
			// The request can narrow but never widen the saved choices. Do
			// this before resolving the document or contacting a provider.
			if !b.access.current().allows(req) {
				fail(w, http.StatusForbidden, "Document access changed. Review Document access before sending again.")
				return
			}
			docs, err = newDocumentTools(ctx, root, req, chat.Context)
			if err != nil {
				fail(w, http.StatusBadRequest, err.Error())
				return
			}
			if docs != nil && docs.library && !b.demo && b.semantic != nil {
				docs.semantic = b.semantic
			}
		}
		// Never fall back to a library-wide search when the open item is
		// unavailable. Older callers can still explicitly request library only.
		if req.RequireCurrent && (docs == nil || docs.refs["current"].id == "" || docs.refs["current"].id == "00000000-0000-0000-0000-000000000000") {
			fail(w, http.StatusBadRequest, "Cannot verify the open document. Save and reopen it or turn off Document access.")
			return
		}
	}
	var references []block
	if review.Ticket != "" {
		var issue *problem
		references, issue = b.consumeContext(ctx, review, chat.Messages[0])
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
	} else {
		references, err = chat.references(docs.location())
		if err != nil {
			fail(w, http.StatusBadRequest, err.Error())
			return
		}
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
		grant = toolGrant{library: docs.library, images: docs.images, selection: docs.selected != nil, invoke: docs.call}
	}
	if chat.WebSearch {
		if docs == nil {
			// Web-only answers can report sources without granting document tools.
			docs = &documentTools{wantPages: chat.Documents != nil && chat.Documents.SourcePages, shared: make(map[documentSource]bool)}
		}
		// Older panels reject unfamiliar terminal statuses. Only an already
		// authorized Web turn can opt in to diagnostics and stricter routing.
		if v := r.Header.Values("X-InkBot-Web-Status"); len(v) == 1 && v[0] == "1" {
			docs.webStatus = "unused"
			grant.requireWebTools = true
		}
		grant.web = (&webTool{search: b.search, sources: docs}).call
	}
	step := b.api.step
	if b.plan != nil {
		step = b.plan.step
	} else if b.completions != nil {
		step = b.completions.step
	}
	if chat.Stream {
		turn := modelTurn{messages: messages, grant: grant}
		turn.serveStream(ctx, w, docs, step)
		return
	}
	reply, issue := runQuestion(ctx, messages, grant, step)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, docs.answer(reply))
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
	return validateContent(messages)
}

// Also validate completed, locally stored pairs with the same role, text and
// ink restrictions. The provider's five-pair request limit is independent.
func validateContent(messages []message) error {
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

func runHealthCheck() bool {
	return checkBridgeHealth("http://"+listenAddr+"/health", nil)
}

// Strict loopback-only health check for tablet autostart settle verification.
// Zero env proxy, no redirects, 2s hard timeout, never prints response bytes.
func checkBridgeHealth(endpoint string, transport http.RoundTripper) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return false
	}
	req.Host = listenAddr
	req.Header.Set("Accept", "application/json")
	if transport == nil {
		transport = &http.Transport{
			Proxy:                 nil,
			DisableKeepAlives:     true,
			ResponseHeaderTimeout: 2 * time.Second,
		}
	}
	client := &http.Client{
		Transport: transport,
		Timeout:   2 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return false
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4096+1))
	if err != nil || len(body) == 0 || len(body) > 4096 || !utf8.Valid(body) {
		return false
	}
	var payload struct {
		OK bool `json:"ok"`
	}
	dec := json.NewDecoder(bytes.NewReader(body))
	if err := dec.Decode(&payload); err != nil || len(bytes.TrimSpace(body[dec.InputOffset():])) != 0 {
		return false
	}
	return payload.OK
}
