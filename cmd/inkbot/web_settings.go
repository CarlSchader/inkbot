package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"unicode/utf8"
)

// One local preference across providers, independent of saved-document grants.
// Never widen access after an unsafe read or failed Off, even if the file later
// disappears. Only an explicit, successful enable can lift this process guard.
type webSettings struct {
	mu  sync.Mutex
	off bool
}

// The empty choice means unavailable. Neither the old default (no file)
// nor the legacy On switch gave permission to send search terms to Exa.
type webChoice string

const (
	webSettingsDir = "inkbot-web"
	webEngine      = "exa"
	webLegacyOn    = `{"enabled":true}`
	webSettingOn   = `{"enabled":true,"engine":"exa"}` + "\n"
	webSettingOff  = `{"enabled":false}`

	webPending webChoice = "pending"
	webOff     webChoice = "off"
	webOn      webChoice = "on"
)

// Each preference uses an independent, fixed private directory. Neither
// the filesystem path nor the on-disk representation comes from the panel.
func settingPath(name string, create bool) (string, error) {
	config, err := profileConfigDir(create)
	if config == "" { // Missing or untrusted HOME is not a missing setting.
		return "", errProfileStorage
	}
	if err != nil {
		return "", err
	}
	dir := filepath.Join(config, name)
	return filepath.Join(dir, "settings.json"), checkProfileDir(dir, create, true)
}

func readSetting(name string) ([]byte, error) {
	path, err := settingPath(name, false)
	if err != nil {
		return nil, err
	}
	return readPrivateProfile(path)
}

func webRecord(data []byte) webChoice {
	switch string(data) {
	case webSettingOn:
		return webOn
	case webLegacyOn, webLegacyOn + "\n":
		return webPending
	case webSettingOff, webSettingOff + "\n":
		return webOff
	}
	return ""
}

func (s *webSettings) loadLocked() (webChoice, bool) {
	data, err := readSetting(webSettingsDir)
	var choice webChoice
	switch {
	case errors.Is(err, errProfileMissing):
		choice = webPending
	case err == nil:
		choice = webRecord(data)
	}
	if choice == "" || choice == webOff {
		s.off = true
	}
	if s.off {
		return webOff, choice != ""
	}
	return choice, true
}

func (b *bridge) webPreference() webChoice {
	if !b.webCapable() {
		return ""
	}
	b.web.mu.Lock()
	defer b.web.mu.Unlock()
	choice, _ := b.web.loadLocked()
	return choice
}

func (s *webSettings) save(enabled bool, expected webChoice) *problem {
	s.mu.Lock()
	defer s.mu.Unlock()
	current, valid := s.loadLocked()
	// Never turn a stale first-use prompt into permission after another
	// panel chose Off. Saving Off always narrows and is safe to repeat.
	if valid && enabled && current != expected {
		return &problem{http.StatusPreconditionFailed, "Web access changed. Check Web before turning it on."}
	}
	value := webSettingOff + "\n"
	if enabled {
		value = webSettingOn
	}
	if !valid || !saveSetting(webSettingsDir, []byte(value), func(old []byte) bool {
		return webRecord(old) != ""
	}) {
		s.off = true
		return &problem{http.StatusServiceUnavailable, "Web search is off for this session. Could not save the setting. Check permissions and free space."}
	}
	s.off = !enabled
	return nil
}

func saveSetting(name string, value []byte, recognized func([]byte) bool) bool {
	path, err := settingPath(name, true)
	if err != nil || savePrivateProfile(path, value, recognized) != nil {
		return false
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return false
	}
	defer dir.Close()
	if err = dir.Sync(); err != nil && !errors.Is(err, syscall.EINVAL) {
		return false
	}
	data, err := readSetting(name)
	return err == nil && bytes.Equal(data, value)
}

func (b *bridge) serveWeb(w http.ResponseWriter, r *http.Request) {
	var enabled bool
	var engine string
	var expected webChoice
	fields := map[string]any{"enabled": &enabled, "webEngine": &engine, "expected": &expected}
	if !b.readSettingFields(w, r, fields) {
		return
	}
	// Positive requests must name the recipient and the choice shown on
	// screen. Off accepts only the original, two-field request.
	if fields["enabled"] != nil || (!enabled && len(fields) != 2) ||
		(enabled && (engine != webEngine || (expected != webPending && expected != webOff))) {
		fail(w, http.StatusBadRequest, "Invalid Web setting request.")
		return
	}
	b.withSettingSlot(w, r, func() {
		if !b.webCapable() {
			fail(w, http.StatusForbidden, "Web search is unavailable for this provider.")
			return
		}
		if issue := b.web.save(enabled, expected); issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		if enabled {
			writeJSON(w, http.StatusOK, map[string]any{"enabled": true, "webEngine": webEngine})
		} else {
			writeJSON(w, http.StatusOK, map[string]bool{"enabled": false})
		}
	})
}

// Require a local POST, all named fields and the current bridge session.
func (b *bridge) readSettingRequest(w http.ResponseWriter, r *http.Request, fields map[string]any) bool {
	if !b.readSettingFields(w, r, fields) {
		return false
	}
	if len(fields) != 0 {
		fail(w, http.StatusBadRequest, "Invalid setting request.")
		return false
	}
	return true
}

// Consumed keys are removed from fields. Callers check the remaining keys
// against the allowed request shape before reserving a write.
func (b *bridge) readSettingFields(w http.ResponseWriter, r *http.Request, fields map[string]any) bool {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return false
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() || r.URL.RawPath != "" || r.URL.RawQuery != "" || r.URL.ForceQuery || len(r.Header.Values("Sec-Fetch-Site")) != 0 {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return false
	}
	if media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || media != "application/json" || len(r.Header.Values("Content-Type")) != 1 {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return false
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 512))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid setting request size.")
		return false
	}
	var session string
	fields["session"] = &session
	dec := json.NewDecoder(bytes.NewReader(data))
	if !utf8.Valid(data) || readChatObject(dec, fields) != nil || session == "" || len(bytes.TrimSpace(data[dec.InputOffset():])) != 0 {
		fail(w, http.StatusBadRequest, "Invalid setting request.")
		return false
	}
	if session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return false
	}
	return true
}

func (b *bridge) changeSetting(w http.ResponseWriter, r *http.Request, fields map[string]any, apply func()) {
	if b.readSettingRequest(w, r, fields) {
		b.withSettingSlot(w, r, apply)
	}
}

func (b *bridge) withSettingSlot(w http.ResponseWriter, r *http.Request, apply func()) {
	// Reserve the same slot as a chat before checking for an update handoff.
	// A setting must not slip between a question's preflight and tool calls.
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
	if r.Context().Err() != nil {
		return
	}
	// Both Web and document changes invalidate even an away-and-back
	// approval. Never hold the ticket lock while loading or saving settings.
	b.reviews.invalidate()
	apply()
}
