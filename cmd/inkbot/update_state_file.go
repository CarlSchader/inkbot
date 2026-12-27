package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// Only the preference, last attempt (including failures), and snoozed version
// survive a bridge restart. Never persist a ticket, URL, changelog or session.
type updateSettings struct {
	Automatic bool      `json:"automatic"`
	Checked   time.Time `json:"checked"`
	Later     string    `json:"later,omitempty"`
}

func decodeUpdateSettings(data []byte) (updateSettings, bool) {
	var s updateSettings
	if json.Unmarshal(data, &s) != nil || (s.Later != "" && !newerVersion(s.Later, "0.0.0")) {
		return s, false
	}
	// Private, machine-written format. Don't adopt partial files, duplicate
	// keys, unknown settings or a null value silently decoded as a zero value.
	canonical, err := json.Marshal(s)
	return s, err == nil && bytes.Equal(bytes.TrimSpace(data), canonical)
}

func loadUpdateSettings(dir string) (updateSettings, bool) {
	if checkProfileDir(dir, false, true) != nil {
		return updateSettings{}, false
	}
	data, err := readPrivateProfile(filepath.Join(dir, "settings.json"))
	if errors.Is(err, errProfileMissing) {
		return updateSettings{Automatic: true}, true
	}
	if err != nil {
		return updateSettings{}, false
	}
	return decodeUpdateSettings(data)
}

// Use the same ownership, regular-file, no-link, and atomic replacement rules
// as private profiles. Persist before starting any network operation.
func (m *updateManager) save(s updateSettings) bool {
	if checkProfileDir(m.dir, false, true) != nil {
		return false
	}
	data, err := json.Marshal(s)
	if err != nil {
		return false
	}
	path := filepath.Join(m.dir, "settings.json")
	err = savePrivateProfile(path, append(data, '\n'), func(old []byte) bool {
		previous, ok := decodeUpdateSettings(old)
		return ok && previous == m.settings // never overwrite a changed preference or cooldown
	})
	if err != nil {
		return false
	}
	m.settings = s
	d, err := os.Open(m.dir)
	if err != nil {
		return false
	}
	defer d.Close()
	err = d.Sync()
	return err == nil || errors.Is(err, syscall.EINVAL)
}
