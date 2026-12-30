package main

import (
	"context"
	"net/http"
	"os"
	"sync"
	"time"
)

var (
	connectionUncertain   = &problem{http.StatusServiceUnavailable, "Cannot confirm the active connection. Stop InkBot and check setup from your computer."}
	connectionBusy        = &problem{http.StatusLocked, "Finish the current request or update first."}
	connectionStale       = &problem{http.StatusConflict, "Connection changed. Reopen InkBot and check the active provider."}
	connectionExpired     = &problem{http.StatusGone, "This choice is no longer current. Review the connection again."}
	connectionUnavailable = &problem{http.StatusServiceUnavailable, "Cannot verify this installation or its saved settings. Use computer setup."}
	connectionNotSaved    = &problem{http.StatusNotFound, "No usable saved connection. Check setup for this provider."}
)

type connectionReview struct {
	connectionLabel
	Ticket string `json:"ticket"`
}

// No credentials or candidate clients survive a review. The private scope is
// the same identity used for history (including plan generation or profile key).
type connectionTicket struct {
	choice  connectionReview
	create  bool
	scope   string
	mode    os.FileInfo
	expires time.Time
}

// Ordinary requests hold the read side for their entire lifetime, including
// streaming and local writes. A switch never queues behind a request. No
// field of a bridge that might still be used by a handler is mutated in place.
type connectionSwitch struct {
	mu          sync.RWMutex
	current     *bridge
	install     connectionInstall
	pending     *connectionTicket
	quarantined bool
}

func (c *connectionSwitch) check(ctx context.Context, session string) (os.FileInfo, *problem) {
	b := c.current
	if c.quarantined {
		return nil, connectionUncertain
	}
	if b == nil || session == "" || session != b.session {
		return nil, connectionStale
	}
	if ctx.Err() != nil || b.active.Load() != nil {
		return nil, connectionBusy
	}
	if m := b.updates; m != nil {
		m.mu.Lock()
		busy := m.closed || m.cancel != nil || m.candidate != nil || m.state == "installing"
		m.mu.Unlock()
		if busy {
			return nil, connectionBusy
		}
	}
	mode := c.install.verify(ctx, b.provider())
	if mode == nil || !runningConnectionMatches(b) {
		return nil, connectionUnavailable
	}
	return mode, nil
}

func runningConnectionMatches(b *bridge) bool {
	saved, _ := savedConnection(b.provider())
	if saved == nil {
		return false
	}
	actual, err := b.historyScope()
	if err != nil || b.history != nil && b.history.scope != actual {
		return false
	}
	expected, err := saved.historyScope()
	return err == nil && actual == expected
}

func (c *connectionSwitch) review(ctx context.Context, session, provider string) (connectionReview, *problem) {
	if !c.mu.TryLock() {
		return connectionReview{}, connectionBusy
	}
	defer c.mu.Unlock()
	mode, issue := c.check(ctx, session)
	if issue != nil {
		return connectionReview{}, issue
	}
	c.pending = nil
	if provider == c.current.provider() {
		return connectionReview{}, connectionStale
	}
	candidate, label := savedConnection(provider)
	if candidate == nil {
		if issue := freshConnectionPath(provider); issue == nil || provider == "chatgpt" {
			return connectionReview{}, connectionNotSaved
		}
		return connectionReview{}, connectionUnavailable
	}
	scope, err := candidate.historyScope()
	if err != nil || ctx.Err() != nil {
		return connectionReview{}, connectionUnavailable
	}
	choice := connectionReview{label, randomHex(16)}
	c.pending = &connectionTicket{choice: choice, scope: scope, mode: mode, expires: time.Now().Add(90 * time.Second)}
	return choice, nil
}

// A stale tab cannot cancel a different choice. Cancel never changes files.
func (c *connectionSwitch) cancel(session, ticket string) *problem {
	if !c.mu.TryLock() {
		return connectionBusy
	}
	defer c.mu.Unlock()
	if c.current == nil || session != c.current.session {
		return connectionStale
	}
	if c.pending == nil || ticket != c.pending.choice.Ticket {
		return connectionExpired
	}
	c.pending = nil
	return nil
}

// Called with the exclusive gate held. Consume before rechecking files or
// validating a submitted secret. Save and Switch are separate approvals.
func (c *connectionSwitch) take(ctx context.Context, session, ticket string, create bool) (*connectionTicket, *problem) {
	if c.current == nil || session != c.current.session {
		return nil, connectionStale
	}
	a := c.pending
	if a == nil || ticket != a.choice.Ticket {
		return nil, connectionExpired
	}
	c.pending = nil
	if a.create != create || !time.Now().Before(a.expires) {
		return nil, connectionExpired
	}
	mode, issue := c.check(ctx, session)
	if issue != nil {
		return nil, issue
	}
	if !os.SameFile(mode, a.mode) {
		return nil, connectionStale
	}
	return a, nil
}

func (c *connectionSwitch) confirm(ctx context.Context, session, ticket string) (string, *problem) {
	if !c.mu.TryLock() {
		return "", connectionBusy
	}
	defer c.mu.Unlock()
	approval, issue := c.take(ctx, session, ticket, false)
	if issue != nil {
		return "", issue
	}
	old := c.current
	next, label := savedConnection(approval.choice.Provider)
	if next == nil || label != approval.choice.connectionLabel {
		return "", connectionStale
	}
	scope, err := next.historyScope()
	if err != nil || scope != approval.scope {
		return "", connectionStale
	}
	next.session = randomHex(16)
	next.connections, next.switched = true, true
	if old.history != nil {
		next.history = newHistoryStore(old.history.path, next)
		if next.history == nil || next.history.scope != scope || !os.SameFile(old.history.owner, next.history.owner) {
			return "", connectionUnavailable
		}
	}
	// Reuse the authorized updater only when idle. Preserve process-level
	// restrictive guards even across demo/no-tools or a failed Off write.
	next.search, next.updates = old.search, old.updates
	next.web.off, next.access.last = old.web.off, old.access.last
	next.views = newViewServer()
	// Another setup may replace the selected file while the selector is
	// being synced. Revalidate both the approved label and effective scope
	// without holding the plan's credential lock through filesystem I/O.
	matches := func() bool {
		saved, current := savedConnection(label.Provider)
		if saved == nil || current != label {
			return false
		}
		fresh, err := saved.historyScope()
		return err == nil && fresh == scope
	}
	ready := func() bool {
		return runningConnectionMatches(old) && matches() && ctx.Err() == nil && time.Now().Before(approval.expires)
	}
	if result := c.install.switchMode(approval.mode, old.provider(), label.Provider, ready, matches); result != selectorCommitted {
		next.history.close()
		next.views.close()
		if result == selectorUncertain || !os.SameFile(approval.mode, c.install.mode(old.provider())) || !runningConnectionMatches(old) {
			old.reviews.invalidate()
			c.quarantined = true
			return "", connectionUncertain
		}
		return "", connectionUnavailable
	}
	// From the selector commit on, cancellation or a lost reply cannot undo
	// the switch. Only the new, freshly negotiated session may send again.
	c.current = next
	old.updates = nil // the idle manager belongs to next, not the old session
	old.close()
	return next.session, nil
}
