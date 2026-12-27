package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"sync"
)

const accessSettingsDir = "inkbot-access"

// These are the user's preferences, not per-question grants. Turning text
// off pauses the other two without forgetting their independently saved values.
type documentAccess struct {
	Text    bool `json:"text"`
	Library bool `json:"library"`
	Images  bool `json:"images"`
}

func (a documentAccess) allows(req *documentRequest) bool {
	if !a.Text {
		return false
	}
	if req.Selection {
		// Crop image is a separate, explicit one-turn permission. The ordinary
		// image switch neither authorizes it nor prevents the user granting it.
		return !req.Library
	}
	return (!req.Library || a.Library) && (!req.Images || a.Images)
}

func (a documentAccess) data() []byte {
	data, _ := json.Marshal(a)
	return append(data, '\n')
}

func decodeAccess(data []byte) (documentAccess, bool) {
	var a documentAccess
	// Only replace the exact format we write. Never treat absent fields,
	// null, duplicated keys or a different schema as a user's opt-in.
	if json.Unmarshal(data, &a) != nil || !bytes.Equal(data, a.data()) {
		return documentAccess{}, false
	}
	return a, true
}

type documentSettings struct {
	mu   sync.Mutex
	last *documentAccess
}

func (s *documentSettings) current() documentAccess {
	s.mu.Lock()
	defer s.mu.Unlock()
	current, _ := s.loadLocked()
	return current
}

func (s *documentSettings) loadLocked() (documentAccess, bool) {
	var a documentAccess
	data, err := readSetting(accessSettingsDir)
	valid := errors.Is(err, errProfileMissing)
	if valid {
		a = documentAccess{Text: true, Library: true, Images: true}
	} else if err == nil {
		a, valid = decodeAccess(data)
	}
	// An external change can restrict access, but a vanished file or a
	// repaired directory must not silently lift a prior or failed opt-out.
	if prev := s.last; prev != nil {
		a.Text = a.Text && prev.Text
		a.Library = a.Library && prev.Library
		a.Images = a.Images && prev.Images
	}
	s.last = &a
	return a, valid
}

// A single switch conveys both the desired settings and what the panel saw
// before that tap. Reject a stale triple rather than undoing a different
// panel's opt-out. Recovery can always request a known, restrictive all-off.
func (s *documentSettings) save(field string, a documentAccess) *problem {
	prior := a
	invalid := &problem{http.StatusBadRequest, "Invalid document setting change."}
	switch field {
	case "text":
		prior.Text = !prior.Text
	case "library":
		prior.Library = !prior.Library
	case "images":
		prior.Images = !prior.Images
	case "off":
		if a != (documentAccess{}) {
			return invalid
		}
	default:
		return invalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	current, valid := s.loadLocked()
	if valid && field != "off" && current != prior {
		return &problem{http.StatusPreconditionFailed, "Document access changed. Reopen the panel to check the saved settings."}
	}
	if !valid || !saveSetting(accessSettingsDir, a.data(), func(old []byte) bool {
		_, ok := decodeAccess(old)
		return ok
	}) {
		s.last = &documentAccess{}
		return &problem{http.StatusServiceUnavailable, "Document access is off for this session. Could not save settings. Check permissions and free space."}
	}
	s.last = &a
	return nil
}

func (b *bridge) serveDocumentAccess(w http.ResponseWriter, r *http.Request) {
	var a documentAccess
	var field string
	fields := map[string]any{"field": &field, "text": &a.Text, "library": &a.Library, "images": &a.Images}
	b.changeSetting(w, r, fields, func() {
		if root := b.libraryRoot(); root == "" || !documentLibraryAvailable(root) {
			fail(w, http.StatusForbidden, "Document access is unavailable for this connection.")
			return
		}
		if issue := b.access.save(field, a); issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, a)
	})
}
