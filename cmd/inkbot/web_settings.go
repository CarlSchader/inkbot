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
	webSettingsDir = "inkbot-web"
	webSettingOn   = `{"enabled":true}`
	webSettingOff  = `{"enabled":false}`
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

func (b *bridge) webPreference() (enabled, available bool) {
	if !b.webCapable() {
		return false, false
	}
	b.web.mu.Lock()
	defer b.web.mu.Unlock()
	if b.web.off {
		return false, true
	}
	data, err := readSetting(webSettingsDir)
	// Boot and GET never create or repair files. Only genuine absence defaults on.
	enabled = errors.Is(err, errProfileMissing) || (err == nil && strings.TrimSuffix(string(data), "\n") == webSettingOn)
	b.web.off = !enabled
	return enabled, true
}

func (s *webSettings) save(enabled bool) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.off = true
	value := webSettingOff
	if enabled {
		value = webSettingOn
	}
	if !saveSetting(webSettingsDir, []byte(value+"\n"), func(old []byte) bool {
		text := strings.TrimSuffix(string(old), "\n")
		return text == webSettingOn || text == webSettingOff
	}) {
		return false
	}
	s.off = !enabled
	return true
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
	b.changeSetting(w, r, map[string]any{"enabled": &enabled}, func() {
		if !b.webCapable() {
			fail(w, http.StatusForbidden, "Web search is unavailable for this provider.")
			return
		}
		if !b.web.save(enabled) {
			fail(w, http.StatusServiceUnavailable, "Web search is off for this session. Could not save the setting. Check permissions and free space.")
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"enabled": enabled})
	})
}

// Require a local POST, all named fields and the current bridge session.
func (b *bridge) readSettingRequest(w http.ResponseWriter, r *http.Request, fields map[string]any) bool {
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
	if !utf8.Valid(data) || readChatObject(dec, fields) != nil || len(fields) != 0 || session == "" || len(bytes.TrimSpace(data[dec.InputOffset():])) != 0 {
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
	if !b.readSettingRequest(w, r, fields) {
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
	// Both Web and document changes invalidate even an away-and-back
	// approval. Never hold the ticket lock while loading or saving settings.
	b.reviews.invalidate()
	apply()
}
