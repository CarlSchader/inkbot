package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"sync"
	"unicode/utf8"
)

const (
	historyDirName      = "inkbot-history"
	historyPairs        = 20
	historyThreadBytes  = 2 << 20
	historyTotalBytes   = 64 << 20
	historyMaxFiles     = 512
	historyRequestBytes = 512 << 10
	historyMaxChats     = 32
	historyPageLimit    = 1024
	historyLastPage     = 10_000_000
)

// Preserve the existing InkPad wire format. This is never the page-view PNG.
func (p point) MarshalJSON() ([]byte, error) {
	b := strconv.AppendInt([]byte{'['}, int64(p.x), 10)
	b = strconv.AppendInt(append(b, ','), int64(p.y), 10)
	return append(b, ']'), nil
}

// A provider's identity is the effective configuration used by this bridge,
// not a provider name, document title, client argument or service session.
// Length-prefix each component. No raw account or credential enters a path,
// record, response or log. This scopes plaintext storage; it isn't encryption.
func historyDigest(parts ...string) string {
	h := sha256.New()
	for _, p := range parts {
		h.Write(binary.BigEndian.AppendUint64(nil, uint64(len(p))))
		io.WriteString(h, p)
	}
	return hex.EncodeToString(h.Sum(nil))
}

func (b *bridge) historyScope() (string, error) {
	switch {
	case b.demo:
		return historyDigest("demo"), nil
	case b.plan != nil:
		// Inspect the pinned registration locally, without renewing or sending
		// tokens. Normal access/refresh rotation doesn't start a new thread.
		s, err := openPlanStore(b.plan.path, false)
		if err != nil {
			return "", err
		}
		defer s.dir.Close()
		if !s.signedIn() || s.Generation != b.plan.generation {
			return "", errLogin
		}
		return historyDigest("chatgpt", s.HostID, s.Active, s.account(s.Active).Subject, s.Generation, s.Model), nil
	case b.completions != nil:
		p := b.completions.profile
		if !validProfileName(p.Provider) || p.Endpoint == "" || p.Model == "" || (p.APIKey == "" && p.Provider != "custom") {
			return "", errLogin
		}
		if p.CustomName == "" && p.TimeoutSeconds == 0 && p.MaxTokens == 0 {
			return historyDigest(p.Provider, p.Endpoint, p.Model, p.APIKey, strconv.FormatBool(p.Tools), strconv.FormatBool(p.DisableStreaming)), nil
		}
		return historyDigest(p.Provider, p.Endpoint, p.Model, p.APIKey, strconv.FormatBool(p.Tools), strconv.FormatBool(p.DisableStreaming), p.CustomName, strconv.Itoa(p.TimeoutSeconds), strconv.Itoa(p.MaxTokens)), nil
	case b.api.key != "" && b.api.model != "" && b.api.endpoint != "":
		return historyDigest("anthropic", b.api.endpoint, b.api.model, b.api.key), nil
	}
	return "", errLogin
}

type historyStore struct {
	mu          sync.Mutex
	closed      bool
	path, scope string
	owner       os.FileInfo
	// A mere load mustn't create a document trail on disk. Keep a bounded
	// set of revisions for absent threads. Eviction just forces a reload.
	empty [64]struct{ name, revision string }
	next  int
}

func historyTablet() bool {
	return runtime.GOOS == "linux" && (runtime.GOARCH == "arm" || runtime.GOARCH == "arm64") && os.Geteuid() == 0 && os.Getenv("HOME") == "/home/root"
}

func localHistory(b *bridge) *historyStore {
	if !historyTablet() {
		return nil
	}
	config, err := profileConfigDir(true)
	if err != nil {
		return nil
	}
	path := filepath.Join(config, historyDirName)
	if checkProfileDir(path, true, true) != nil {
		return nil
	}
	return newHistoryStore(path, b)
}

func newHistoryStore(path string, b *bridge) *historyStore {
	dir, err := libraryDirectory(path) // only descriptor-relative traversal, no library lookup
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
	return &historyStore{path: path, owner: owner, scope: scope}
}

// Let any in-progress atomic replacement finish on a normal bridge stop.
func (s *historyStore) close() {
	if s != nil {
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
	}
}

func runHistoryPurge() bool {
	if !historyTablet() {
		return false
	}
	config, err := profileConfigDir(false)
	if errors.Is(err, errProfileMissing) {
		return true
	}
	if err != nil {
		return false
	}
	return purgeHistory(filepath.Join(config, historyDirName)) == nil &&
		purgeDrafts(filepath.Join(config, draftsDirName)) == nil &&
		purgeStudy(filepath.Join(config, studyDirName)) == nil &&
		purgeSemantic(filepath.Join(config, semanticDirName)) == nil
}

type historyMessages []message

type historyThread struct {
	Remember bool            `json:"remember"`
	Revision string          `json:"revision"`
	Messages historyMessages `json:"messages"`
}

func validHistoryContent(messages []message) bool {
	if len(messages)%2 != 0 || validateContent(messages) != nil {
		return false
	}
	// Only the fixed InkPad canvas is restorable by the panel. The legacy
	// chat endpoint still accepts any otherwise valid canvas up to 2048².
	for _, m := range messages {
		if m.Ink != nil && (m.Ink.Width != 1440 || m.Ink.Height != 720) {
			return false
		}
	}
	return true
}

type historyRequest struct {
	session, id, action, revision string
	threads, browsing             bool
	thread, pageID                string
	page                          int
	pair                          []message
	extra                         map[string]json.RawMessage
}

func (q *historyRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func historyUUID(value string) string {
	id := localUUID(value)
	if id == "00000000-0000-0000-0000-000000000000" {
		return ""
	}
	return id
}

// Load has no revision. Every mutation is a compare-and-swap. Append takes
// exactly one completed pair, never a replacement transcript or chat request.
func decodeHistoryRequest(raw []byte) (historyRequest, bool) {
	q := historyRequest{extra: make(map[string]json.RawMessage)}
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
	if q.id == "" || q.extra["threads"] != nil && (!q.take("threads", &q.threads) || !q.threads) {
		return q, false
	}
	switch q.action {
	case "load":
		return q, len(q.extra) == 0
	case "list", "documents", "pages", "preview":
		q.browsing = true // the browser validates the exact extra fields for this action
		return q, q.threads && len(raw) <= 4096
	case "new", "resume", "delete":
		if !q.threads {
			return q, false
		}
	case "clear":
		if q.threads {
			return q, false
		}
	case "enable", "disable", "append":
	default:
		return q, false
	}
	if !q.take("revision", &q.revision) || !validRequestID(q.revision) {
		return q, false
	}
	if q.threads {
		if !q.take("thread", &q.thread) || (q.thread != "" || q.action == "resume" || q.action == "delete") && !validRequestID(q.thread) {
			return q, false
		}
		if q.action == "append" && q.extra["page"] != nil {
			if !q.take("page", &q.page) || q.page < 1 || q.page > historyLastPage {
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
		}
	}
	if q.action == "append" {
		if decodeList(q.extra["messages"], &q.pair, 2) != nil || len(q.pair) != 2 || !validHistoryContent(q.pair) {
			return q, false
		}
		delete(q.extra, "messages")
	}
	return q, len(q.extra) == 0
}

func (b *bridge) serveHistory(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() || r.URL.RawQuery != "" || r.URL.ForceQuery || len(r.Header.Values("Sec-Fetch-Site")) != 0 {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	if media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || media != "application/json" || len(r.Header.Values("Content-Type")) != 1 {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, historyRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid chat history request size.")
		return
	}
	q, ok := decodeHistoryRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid chat history request.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if b.history == nil {
		fail(w, http.StatusForbidden, "Local chat history is unavailable.")
		return
	}
	out, issue := b.applyHistory(r.Context(), q)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// A browse may wait behind another local scan. Check the account after the
// wait, and again before exposing a result if its registration can change.
func (b *bridge) applyHistory(ctx context.Context, q historyRequest) (any, *problem) {
	s := b.history
	s.mu.Lock()
	defer s.mu.Unlock()
	check := func() *problem {
		scope, err := b.historyScope()
		if err != nil && !errors.Is(err, errLogin) {
			return &problem{http.StatusServiceUnavailable, "Account settings unavailable. Retry local history shortly."}
		}
		if scope != s.scope {
			return &problem{http.StatusConflict, "InkBot account changed. Reopen the panel."}
		}
		return nil
	}
	if issue := check(); issue != nil {
		return nil, issue
	}
	out, issue := s.apply(ctx, q)
	if issue == nil && b.plan != nil && q.browsing {
		if changed := check(); changed != nil {
			return nil, changed
		}
	}
	return out, issue
}
