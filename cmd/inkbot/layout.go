package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"sync"
)

const layoutSettingsDir = "inkbot-layout"

// Ratios are in ten-thousandths of the host width/height. Zero restores the
// corresponding default; presentation clamps each ratio to the current screen.
type panelLayout struct {
	Dock   string `json:"dock"`
	Side   uint16 `json:"side"`
	Bottom uint16 `json:"bottom"`
}

func (l panelLayout) valid() bool {
	return (l.Dock == "side" || l.Dock == "bottom") && l.Side < 10000 && l.Bottom < 10000
}

func (l panelLayout) data() []byte {
	data, _ := json.Marshal(l)
	return append(data, '\n')
}

func decodeLayout(data []byte) (panelLayout, bool) {
	var l panelLayout
	// Recognize only our canonical file, not a partial, duplicate or newer
	// schema. Health never rewrites the user's settings to repair a bad read.
	if json.Unmarshal(data, &l) != nil || !l.valid() || !bytes.Equal(data, l.data()) {
		return panelLayout{}, false
	}
	return l, true
}

func readLayout() panelLayout {
	if data, err := readSetting(layoutSettingsDir); err == nil {
		if layout, ok := decodeLayout(data); ok {
			return layout
		}
	}
	return panelLayout{Dock: "side"}
}

// A concurrent rename can make an already-open old file look unlinked to the
// private-file checks. During a save, health returns the previous layout rather
// than spuriously resetting it or making a Send preflight wait for fsync.
type layoutSettings struct {
	mu         sync.Mutex
	beforeSave *panelLayout
}

func (s *layoutSettings) current() panelLayout {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.beforeSave != nil {
		return *s.beforeSave
	}
	return readLayout()
}

func (s *layoutSettings) beginSave() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.beforeSave != nil {
		return false
	}
	old := readLayout()
	s.beforeSave = &old
	return true
}

func (s *layoutSettings) endSave() {
	s.mu.Lock()
	s.beforeSave = nil
	s.mu.Unlock()
}

func (b *bridge) serveLayout(w http.ResponseWriter, r *http.Request) {
	var l panelLayout
	var side, bottom *uint16 // JSON null must not be interpreted as a reset.
	fields := map[string]any{"dock": &l.Dock, "side": &side, "bottom": &bottom}
	if !b.readSettingRequest(w, r, fields) {
		return
	}
	if side == nil || bottom == nil {
		fail(w, http.StatusBadRequest, "Invalid panel size.")
		return
	}
	l.Side, l.Bottom = *side, *bottom
	if !l.valid() {
		fail(w, http.StatusBadRequest, "Invalid panel layout.")
		return
	}
	// Unlike permissions, this preference never affects what a chat sends.
	// Don't start a save mid-turn, queue old sizes or make Send wait for disk.
	if r.Context().Err() != nil {
		return
	}
	if b.active.Load() != nil || b.updates.installing() || !b.layout.beginSave() {
		fail(w, http.StatusLocked, "Finish the current request before saving the layout.")
		return
	}
	saved := saveSetting(layoutSettingsDir, l.data(), func(old []byte) bool {
		_, ok := decodeLayout(old)
		return ok
	})
	b.layout.endSave()
	if !saved {
		fail(w, http.StatusServiceUnavailable, "Could not save the layout. Check permissions and free space.")
		return
	}
	writeJSON(w, http.StatusOK, l)
}
