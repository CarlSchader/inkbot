package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"sync"
)

const launcherSettingsDir = "inkbot-launcher"

// Opt-in launcher visibility preference stored independently from panel layout
// so older InkBot builds keep reading the strict 3-field layout schema on
// rollback. Missing or unreadable records always fail open (default false).
type launcherPreference struct {
	HideWithToolbar bool `json:"hideWithToolbar"`
}

func (p launcherPreference) data() []byte {
	data, _ := json.Marshal(p)
	return append(data, '\n')
}

func decodeLauncher(data []byte) (launcherPreference, bool) {
	var p launcherPreference
	// Recognize only our canonical file, not a partial, duplicate or newer
	// schema. Health never rewrites the user's settings to repair a bad read.
	if json.Unmarshal(data, &p) != nil || !bytes.Equal(data, p.data()) {
		return launcherPreference{}, false
	}
	return p, true
}

func readLauncher() launcherPreference {
	if data, err := readSetting(launcherSettingsDir); err == nil {
		if pref, ok := decodeLauncher(data); ok {
			return pref
		}
	}
	return launcherPreference{}
}

// A concurrent rename can make an already-open old file look unlinked to the
// private-file checks. During a save, health returns the previous preference
// rather than spuriously resetting it or making a Send preflight wait for fsync.
type launcherSettings struct {
	mu         sync.Mutex
	beforeSave *launcherPreference
}

func (s *launcherSettings) current() launcherPreference {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.beforeSave != nil {
		return *s.beforeSave
	}
	return readLauncher()
}

func (s *launcherSettings) beginSave() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.beforeSave != nil {
		return false
	}
	old := readLauncher()
	s.beforeSave = &old
	return true
}

func (s *launcherSettings) endSave() {
	s.mu.Lock()
	s.beforeSave = nil
	s.mu.Unlock()
}

func (b *bridge) serveLauncher(w http.ResponseWriter, r *http.Request) {
	var p launcherPreference
	fields := map[string]any{"hideWithToolbar": &p.HideWithToolbar}
	if !b.readSettingRequest(w, r, fields) {
		return
	}
	// Like layout, this preference never affects what a chat sends.
	// Don't start a save mid-turn or make Send wait for disk.
	if r.Context().Err() != nil {
		return
	}
	if b.active.Load() != nil || b.updates.installing() || !b.launcher.beginSave() {
		fail(w, http.StatusLocked, "Finish the current request before saving the launcher setting.")
		return
	}
	saved := saveSetting(launcherSettingsDir, p.data(), func(old []byte) bool {
		_, ok := decodeLauncher(old)
		return ok
	})
	b.launcher.endSave()
	if !saved {
		fail(w, http.StatusServiceUnavailable, "Could not save the launcher setting. Check permissions and free space.")
		return
	}
	writeJSON(w, http.StatusOK, p)
}
