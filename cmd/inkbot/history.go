package main

import (
	"bytes"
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
		return historyDigest(p.Provider, p.Endpoint, p.Model, p.APIKey, strconv.FormatBool(p.Tools), strconv.FormatBool(p.DisableStreaming)), nil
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
	return purgeHistory(filepath.Join(config, historyDirName)) == nil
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
	pair                          []message
}

// Load has no revision. Every mutation is a compare-and-swap. Append takes
// exactly one completed pair, never a replacement transcript or chat request.
func decodeHistoryRequest(raw []byte) (historyRequest, bool) {
	var q historyRequest
	d := json.NewDecoder(bytes.NewReader(raw))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(raw) {
		return q, false
	}
	seen := make(map[string]bool)
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		if err != nil || !ok || seen[key] {
			return q, false
		}
		seen[key] = true
		if key == "messages" {
			var encoded json.RawMessage
			if d.Decode(&encoded) != nil || decodeList(encoded, &q.pair, 2) != nil || len(q.pair) != 2 || !validHistoryContent(q.pair) {
				return q, false
			}
			continue
		}
		t, err := d.Token()
		value, ok := t.(string)
		if err != nil || !ok || value == "" {
			return q, false
		}
		switch key {
		case "session":
			q.session = value
		case "id":
			q.id = localUUID(value)
		case "action":
			q.action = value
		case "revision":
			q.revision = value
		default:
			return q, false
		}
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 ||
		q.session == "" || q.id == "" || q.id == "00000000-0000-0000-0000-000000000000" || seen["messages"] != (q.action == "append") {
		return q, false
	}
	switch q.action {
	case "load":
		return q, !seen["revision"]
	case "append", "clear", "disable", "enable":
		return q, validRequestID(q.revision)
	}
	return q, false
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
	store := b.history
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if store == nil {
		fail(w, http.StatusForbidden, "Local chat history is unavailable.")
		return
	}
	scope, err := b.historyScope()
	if err != nil && !errors.Is(err, errLogin) {
		fail(w, http.StatusServiceUnavailable, "Account settings unavailable. Retry local history shortly.")
		return
	}
	if scope != store.scope {
		fail(w, http.StatusConflict, "InkBot account changed. Reopen the panel.")
		return
	}
	thread, issue := store.apply(r.Context(), q)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	out := map[string]any{"remember": thread.Remember, "revision": thread.Revision}
	if q.action == "load" {
		out["messages"] = thread.Messages
	}
	writeJSON(w, http.StatusOK, out)
}
