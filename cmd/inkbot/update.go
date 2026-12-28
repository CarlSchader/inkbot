package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime"
	"net"
	"net/http"
	"path/filepath"
	"time"
	"unicode/utf8"
)

// Only the real bridge startup can attach a production updater. Never create
// state or enable network checks for a desktop, managed or unknown install.
func localUpdateManager() *updateManager {
	if !canUpdate() {
		return nil
	}
	config, err := profileConfigDir(true)
	if err != nil {
		return nil
	}
	dir := filepath.Join(config, "inkbot-updates")
	if checkProfileDir(dir, true, true) != nil {
		return nil
	}
	return newUpdateManager(dir, updateBackend{
		check: checkRelease, now: time.Now, result: updateResult,
		stage: func(ctx context.Context, rel releaseInfo) (updateCandidate, error) {
			s, err := stageUpdate(ctx, rel)
			if err != nil || s == nil {
				return nil, err
			}
			return s, nil
		},
	})
}

// Accept one small flat object. Reject duplicate, unexpected, null, or
// action-inappropriate fields rather than accepting a client-supplied URL,
// destination, digest, command or approval flag.
func updateRequest(data []byte) map[string]string {
	d := json.NewDecoder(bytes.NewReader(data))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(data) {
		return nil
	}
	fields := make(map[string]string)
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		if err != nil || !ok || fields[key] != "" {
			return nil
		}
		v, err := d.Token()
		value, ok := v.(string)
		if err != nil || !ok || value == "" {
			return nil
		}
		fields[key] = value
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') || len(bytes.TrimSpace(data[d.InputOffset():])) != 0 || fields["session"] == "" {
		return nil
	}
	switch fields["action"] {
	case "open", "status", "check", "enable", "disable", "later", "cancel":
		if len(fields) != 2 {
			return nil
		}
	case "download", "install":
		if !newerVersion(fields["version"], appVersion) {
			return nil
		}
		if fields["action"] == "install" {
			if len(fields) != 4 || !validRequestID(fields["ticket"]) {
				return nil
			}
		} else if len(fields) != 3 {
			return nil
		}
	default:
		return nil
	}
	return fields
}

func (b *bridge) update(w http.ResponseWriter, r *http.Request) {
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
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1024))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid update request size.")
		return
	}
	fields := updateRequest(data)
	if fields == nil {
		fail(w, http.StatusBadRequest, "Invalid update request.")
		return
	}
	if fields["session"] != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	if b.updates == nil {
		fail(w, http.StatusForbidden, "In-app updates are not available for this installation.")
		return
	}
	if r.Context().Err() != nil {
		return
	}
	status, issue := b.updates.action(b, fields)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, status)
}

func (m *updateManager) action(b *bridge, fields map[string]string) (updateStatus, *problem) {
	m.mu.Lock()
	defer m.mu.Unlock()
	busy := &problem{http.StatusLocked, "Finish the current request first."}
	stale := &problem{http.StatusGone, "This update is no longer ready. Check for updates again."}
	if m.closed {
		return updateStatus{}, busy
	}
	now := m.backend.now()
	if m.state == "ready" && !now.Before(m.expires) {
		m.expire()
	}
	m.reconcileInstall()
	action := fields["action"]
	if m.state == "installing" && action != "status" && action != "open" {
		return updateStatus{}, busy
	}
	due := m.settings.Checked.IsZero() || !now.Before(m.settings.Checked.Add(updateInterval))
	if m.state == "available" && due {
		m.state, m.offer = "idle", releaseInfo{}
		m.message = "Release information expired. Check for updates again."
	}
	switch action {
	case "open", "check":
		if action == "open" && (b.demo || !m.settings.Automatic || !due) {
			break
		}
		switch m.state {
		case "checking": // coalesce repeated checks
		case "downloading", "ready", "installing":
			if action == "check" {
				return updateStatus{}, busy
			}
		default:
			m.check(action == "open")
		}
	case "enable", "disable", "later":
		s := m.settings
		if action == "later" {
			if m.state != "available" {
				return updateStatus{}, stale
			}
			s.Later = m.offer.Version
		} else if b.demo {
			return updateStatus{}, &problem{403, "Daily checks are not available in demo mode."}
		} else {
			s.Automatic = action == "enable"
		}
		if !m.save(s) {
			return updateStatus{}, &problem{503, "Could not save update settings. Check permissions and free space."}
		}
		if !s.Automatic && m.autoCheck {
			m.canceled = true
			m.cancel()
		}
	case "download":
		if m.state != "available" || fields["version"] != m.offer.Version {
			return updateStatus{}, stale
		}
		m.download()
	case "cancel":
		switch m.state {
		case "downloading":
			m.canceled, m.message = true, "Canceling download."
			m.cancel()
		case "ready":
			m.takeCandidate().discard()
			m.state, m.message = "available", ""
		}
	case "install":
		if m.state != "ready" || fields["version"] != m.offer.Version || fields["ticket"] != m.ticket {
			return updateStatus{}, stale
		}
		// Chat claims its slot before checking installing() under this same
		// lock. Racing admissions cannot both reach their external operation.
		if b.active.Load() != nil {
			return updateStatus{}, busy
		}
		b.reviews.invalidate()
		m.install(b.provider())
	}
	return m.snapshot(b.demo), nil
}
