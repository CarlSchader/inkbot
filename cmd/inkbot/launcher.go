package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"sync"
)

const (
	launcherSettingsDir     = "inkbot-launcher"
	launcherPlacementCorner = "corner"
	launcherPlacementRail   = "rail"
)

// Opt-in launcher visibility and placement preference stored independently from
// panel layout so older InkBot builds keep reading the strict 3-field layout
// schema on rollback. Missing or unreadable records always fail open
// (top-right corner, always visible).
//
// Canonical on-disk encodings:
//   - {"hideWithToolbar":false}\n                     (default: top-right always)
//   - {"hideWithToolbar":true}\n                      (top-right, hide with toolbar)
//   - {"hideWithToolbar":true,"placement":"rail"}\n   (in-rail square button)
//
// Keeping both corner encodings byte-identical to v0.17.0-v0.19.0 preserves
// seamless rollbacks; an older bridge reading the newer "rail" record fails
// open to corner-always without overwriting it.
type launcherPreference struct {
	HideWithToolbar bool   `json:"hideWithToolbar"`
	Placement       string `json:"placement,omitempty"`
}

// v1 wire response for X-InkBot-Launcher: 1 clients (strictly 1 field).
type launcherPreferenceV1 struct {
	HideWithToolbar bool `json:"hideWithToolbar"`
}

// v2 wire response for X-InkBot-Launcher: 2 clients (always both fields).
type launcherPreferenceV2 struct {
	HideWithToolbar bool   `json:"hideWithToolbar"`
	Placement       string `json:"placement"`
}

func (p launcherPreference) normalized() (launcherPreference, bool) {
	switch p.Placement {
	case "", launcherPlacementCorner:
		return launcherPreference{HideWithToolbar: p.HideWithToolbar}, true
	case launcherPlacementRail:
		if !p.HideWithToolbar {
			return launcherPreference{}, false
		}
		return launcherPreference{HideWithToolbar: true, Placement: launcherPlacementRail}, true
	default:
		return launcherPreference{}, false
	}
}

func (p launcherPreference) v1() launcherPreferenceV1 {
	return launcherPreferenceV1{HideWithToolbar: p.HideWithToolbar}
}

func (p launcherPreference) v2() launcherPreferenceV2 {
	placement := launcherPlacementCorner
	if p.Placement == launcherPlacementRail {
		placement = launcherPlacementRail
	}
	return launcherPreferenceV2{
		HideWithToolbar: p.HideWithToolbar,
		Placement:       placement,
	}
}

func (p launcherPreference) data() []byte {
	norm, ok := p.normalized()
	if !ok {
		return nil
	}
	data, _ := json.Marshal(norm)
	return append(data, '\n')
}

func decodeLauncher(data []byte) (launcherPreference, bool) {
	var p launcherPreference
	// Recognize only our canonical v1/v2 files, not a partial, duplicate or
	// newer schema. Health never rewrites settings to repair a bad read.
	if json.Unmarshal(data, &p) != nil {
		return launcherPreference{}, false
	}
	norm, ok := p.normalized()
	if !ok || !bytes.Equal(data, norm.data()) {
		return launcherPreference{}, false
	}
	return norm, true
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
	var hide *bool
	var placement *string
	fields := map[string]any{"hideWithToolbar": &hide, "placement": &placement}
	if !b.readSettingFields(w, r, fields) {
		return
	}
	if _, missingHide := fields["hideWithToolbar"]; missingHide || hide == nil {
		fail(w, http.StatusBadRequest, "Invalid launcher setting request.")
		return
	}
	_, v1Only := fields["placement"]
	raw := launcherPreference{HideWithToolbar: *hide}
	if !v1Only {
		if placement == nil || (*placement != launcherPlacementCorner && *placement != launcherPlacementRail) {
			fail(w, http.StatusBadRequest, "Invalid launcher placement.")
			return
		}
		raw.Placement = *placement
	}
	p, ok := raw.normalized()
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid launcher setting combination.")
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
	if v1Only {
		writeJSON(w, http.StatusOK, p.v1())
		return
	}
	writeJSON(w, http.StatusOK, p.v2())
}
