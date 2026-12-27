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
	"strings"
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

const (
	webSettingOn  = `{"enabled":true}`
	webSettingOff = `{"enabled":false}`
)

func webSettingsPath(create bool) (string, error) {
	config, err := profileConfigDir(create)
	if config == "" { // Missing or untrusted HOME is not a missing setting.
		return "", errProfileStorage
	}
	if err != nil {
		return "", err
	}
	dir := filepath.Join(config, "inkbot-web")
	return filepath.Join(dir, "settings.json"), checkProfileDir(dir, create, true)
}

func (b *bridge) webPreference() (enabled, available bool) {
	if !b.webCapable() {
		return false, false
	}
	b.web.mu.Lock()
	defer b.web.mu.Unlock()
	if b.web.off {
		return false, true
	}
	path, err := webSettingsPath(false)
	var data []byte
	if err == nil {
		data, err = readPrivateProfile(path)
	}
	// Boot and GET never create or repair files. Only genuine absence defaults on.
	enabled = errors.Is(err, errProfileMissing) || (err == nil && strings.TrimSuffix(string(data), "\n") == webSettingOn)
	b.web.off = !enabled
	return enabled, true
}

func (s *webSettings) save(enabled bool) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.off = true
	path, err := webSettingsPath(true)
	if err != nil {
		return false
	}
	value := webSettingOff
	if enabled {
		value = webSettingOn
	}
	if savePrivateProfile(path, []byte(value+"\n"), func(old []byte) bool {
		text := strings.TrimSuffix(string(old), "\n")
		return text == webSettingOn || text == webSettingOff
	}) != nil {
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
	if data, err := readPrivateProfile(path); err != nil || string(data) != value+"\n" {
		return false
	}
	s.off = !enabled
	return true
}

func (b *bridge) serveWeb(w http.ResponseWriter, r *http.Request) {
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
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 512))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid web setting request size.")
		return
	}
	var session string
	var enabled bool
	fields := map[string]any{"session": &session, "enabled": &enabled}
	dec := json.NewDecoder(bytes.NewReader(data))
	if !utf8.Valid(data) || readChatObject(dec, fields) != nil || len(fields) != 0 || session == "" || len(bytes.TrimSpace(data[dec.InputOffset():])) != 0 {
		fail(w, http.StatusBadRequest, "Invalid web setting request.")
		return
	}
	if session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if !b.webCapable() {
		fail(w, http.StatusForbidden, "Web search is unavailable for this provider.")
		return
	}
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
	if !b.web.save(enabled) {
		fail(w, http.StatusServiceUnavailable, "Web search is off for this session. Could not save the setting. Check permissions and free space.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"enabled": enabled})
}
