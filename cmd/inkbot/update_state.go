package main

import (
	"context"
	"errors"
	"sync"
	"time"
)

const (
	updateInterval  = 24 * time.Hour
	updateTicketTTL = 10 * time.Minute
)

type updateCandidate interface {
	discard()
	install(context.Context, string) error
}

type updateBackend struct {
	check  func(context.Context) (releaseInfo, error)
	stage  func(context.Context, releaseInfo) (updateCandidate, error)
	result func() string
	now    func() time.Time
}

type updateStatus struct {
	State      string `json:"state"`
	Current    string `json:"current"`
	Automatic  bool   `json:"automatic"`
	Notify     bool   `json:"notify"`
	Latest     string `json:"latest,omitempty"`
	Notes      string `json:"notes,omitempty"`
	Bytes      int64  `json:"bytes,omitempty"`
	Ticket     string `json:"ticket,omitempty"`
	Message    string `json:"message,omitempty"`
	LastResult string `json:"lastResult,omitempty"`
}

// One manager per bridge. Only an explicit local action starts work; no
// periodic checks or download/install retries. The mutex covers admissions
// and state transitions, never the network or job handoff.
type updateManager struct {
	mu             sync.Mutex
	workers        sync.WaitGroup
	closed         bool
	backend        updateBackend
	dir            string
	settings       updateSettings
	state, message string
	offer          releaseInfo

	// Exactly one running operation or one prepared candidate. Cancellation
	// does not free the slot until the worker has cleaned up its own output.
	cancel              context.CancelFunc
	autoCheck, canceled bool
	candidate           updateCandidate
	ticket              string
	expires             time.Time
	timer               *time.Timer
	handedOff           time.Time
}

func newUpdateManager(dir string, backend updateBackend) *updateManager {
	s, ok := loadUpdateSettings(dir)
	if !ok || backend.check == nil || backend.stage == nil || backend.result == nil || backend.now == nil {
		return nil
	}
	return &updateManager{backend: backend, dir: dir, settings: s, state: "idle"}
}

func (m *updateManager) close() {
	if m == nil {
		return
	}
	m.mu.Lock()
	m.closed = true
	if m.cancel != nil {
		m.cancel()
	}
	if m.candidate != nil {
		m.takeCandidate().discard()
	}
	m.mu.Unlock()
	m.workers.Wait()
}

func (m *updateManager) installing() bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.reconcileInstall()
	return m.state == "installing" || m.closed
}

// This bridge may still be alive if the independent job refused the switch.
// Consult the durable result before blocking a new chat indefinitely. Neither
// a successful launch nor a timeout can establish that a new version is live.
func (m *updateManager) reconcileInstall() {
	if m.state != "installing" || m.handedOff.IsZero() {
		return
	}
	switch m.backend.result() {
	case "failed", "manual", "rolled-back":
		m.fail("Update did not complete. Check the last update result.")
	default:
		// Match the interrupted-job receipt window, including rollback.
		if !m.backend.now().Before(m.handedOff.Add(4 * time.Minute)) {
			m.fail("Restart not confirmed. Use desktop setup to check the installation.")
		}
	}
}

func (m *updateManager) fail(message string) {
	m.state, m.message, m.offer = "error", message, releaseInfo{}
}

// Never propagate a wrapped transport, provider, signed-URL or file error.
// Only canonical local sentinel messages may cross the loopback API.
func publicReleaseError(err error) error {
	for _, known := range []error{errReleaseNetwork, errReleaseLimit, errReleaseInvalid, errReleaseFile, errReleaseStorage} {
		if errors.Is(err, known) {
			return known
		}
	}
	return nil
}

func (m *updateManager) check(automatic bool) {
	s := m.settings
	s.Checked = m.backend.now().UTC()
	if !m.save(s) {
		m.fail("Could not save update settings. Check permissions and free space.")
		return
	}
	m.state, m.message, m.offer = "checking", "", releaseInfo{}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	m.cancel, m.autoCheck, m.canceled = cancel, automatic, false
	m.workers.Add(1)
	go func() {
		defer m.workers.Done()
		defer cancel()
		rel, err := m.backend.check(ctx)
		m.mu.Lock()
		defer m.mu.Unlock()
		m.cancel, m.autoCheck = nil, false
		_, valid := releaseVersion(rel.Version)
		public := publicReleaseError(err)
		switch {
		case m.closed || m.canceled:
			m.state = "idle"
		case public != nil:
			m.fail(public.Error())
		case err != nil || ctx.Err() != nil:
			m.fail("Could not check for a verified update. Check Wi-Fi or use desktop setup.")
		case !valid || rel.Bytes <= 0 || rel.Bytes > maxReleaseBytes || !validReleaseDigest(rel.SHA256):
			m.fail(errReleaseInvalid.Error())
		case newerVersion(rel.Version, appVersion):
			m.state, m.offer = "available", rel
		default:
			m.state = "current"
		}
	}()
}

func (m *updateManager) download() {
	m.state, m.message = "downloading", ""
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Second)
	m.cancel, m.canceled = cancel, false
	rel := m.offer
	m.workers.Add(1)
	go func() {
		defer m.workers.Done()
		defer cancel()
		candidate, err := m.backend.stage(ctx, rel)
		m.mu.Lock()
		defer m.mu.Unlock()
		m.cancel = nil
		if m.closed || m.canceled || ctx.Err() != nil || err != nil || candidate == nil {
			if candidate != nil {
				candidate.discard()
			}
			if m.closed || m.canceled {
				m.state, m.message = "available", ""
			} else if public := publicReleaseError(err); public != nil {
				m.fail(public.Error())
			} else {
				m.fail("Could not prepare this update. Check compatibility and free space, or use desktop setup.")
			}
			return
		}
		key := randomHex(16)
		m.state, m.candidate, m.ticket = "ready", candidate, key
		m.expires = m.backend.now().Add(updateTicketTTL)
		m.timer = time.AfterFunc(updateTicketTTL, func() {
			m.mu.Lock()
			defer m.mu.Unlock()
			if m.ticket == key {
				m.expire()
			}
		})
	}()
}

func (m *updateManager) takeCandidate() updateCandidate {
	c := m.candidate
	m.timer.Stop()
	m.timer, m.candidate, m.ticket = nil, nil, ""
	return c
}

func (m *updateManager) expire() {
	m.takeCandidate().discard()
	m.state, m.message = "available", "Prepared update expired. Download it again to install."
}

// The confirmation consumes the ticket before any work begins. A successful
// launch transfers ownership to an independent job; it is not proof of a
// completed update. Only that job can write an installation receipt.
func (m *updateManager) install(provider string) {
	candidate := m.takeCandidate()
	m.state, m.message = "installing", "Waiting for InkBot and the tablet interface to restart."
	m.handedOff = time.Time{}
	m.workers.Add(1)
	go func() {
		defer m.workers.Done()
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		err := candidate.install(ctx, provider)
		if err != nil {
			candidate.discard()
		}
		m.mu.Lock()
		defer m.mu.Unlock()
		if err != nil {
			m.fail("Could not start the update. Check the installation or use desktop setup.")
		} else {
			m.handedOff = m.backend.now()
		}
	}()
}

func (m *updateManager) snapshot(demo bool) updateStatus {
	auto := !demo && m.settings.Automatic
	view := updateStatus{State: m.state, Current: appVersion, Automatic: auto, Message: m.message,
		Latest: m.offer.Version, Notes: m.offer.Notes, Bytes: m.offer.Bytes, Ticket: m.ticket,
		Notify: auto && m.state == "available" && m.settings.Later != m.offer.Version}
	if m.state == "installing" {
		return view
	}
	switch m.backend.result() {
	case "installed":
		view.LastResult = "The last update was installed successfully."
	case "rolled-back":
		view.LastResult = "The last update failed. The previous version was restored."
	case "failed":
		view.LastResult = "The last update failed. Use desktop setup to check the installation."
	case "manual":
		view.LastResult = "The tablet interface did not recover. Save your work and review the recovery instructions."
	}
	return view
}
