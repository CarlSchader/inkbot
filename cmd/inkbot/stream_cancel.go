package main

import (
	"context"
	"encoding/json"
	"io"
	"mime"
	"net/http"
	"slices"
	"sync"
	"time"
)

// Qt can continue draining an aborted XHR. A separate local Stop targets only
// the particular paid turn the panel submitted. The single-request slot stays
// occupied until the original handler returns, including after cancellation.
type activeChat struct {
	accepted chan struct{} // closed after validating the body and setting id/cancel
	done     chan struct{} // closed after releasing the slot, even on rejection
	id       string
	cancel   context.CancelFunc
}

// A Stop may beat its POST (including while Qt uploads a page image). Mark
// that single-use handle spent before checking the active slot. Conversely,
// chat publishes the slot before consuming its handle. Thus one operation
// always sees the other. No turn content or unbounded queue is retained.
type chatHandles struct {
	mu   sync.Mutex
	used [64]string
	next int
}

func (h *chatHandles) consume(id string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if slices.Contains(h.used[:], id) {
		return false
	}
	h.used[h.next] = id
	h.next = (h.next + 1) % len(h.used)
	return true
}

func validRequestID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range id {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func (b *bridge) cancelChat(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || media != "application/json" {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	var stop struct {
		Session   string `json:"session"`
		RequestID string `json:"requestId"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512))
	dec.DisallowUnknownFields()
	if dec.Decode(&stop) != nil || dec.Decode(new(any)) != io.EOF || !validRequestID(stop.RequestID) {
		fail(w, http.StatusBadRequest, "Invalid Stop request.")
		return
	}
	if b.demo || stop.Session == "" || stop.Session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel and start a new chat.")
		return
	}
	b.handles.consume(stop.RequestID)
	if slot := b.active.Load(); slot != nil {
		// Acknowledge a matching request only after releasing the busy slot.
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		select {
		case <-slot.accepted:
			if slot.id == stop.RequestID {
				slot.cancel()
				select {
				case <-slot.done:
				case <-ctx.Done():
					fail(w, http.StatusServiceUnavailable, "Could not confirm Stop.")
					return
				}
			}
		case <-slot.done:
		case <-ctx.Done():
			fail(w, http.StatusServiceUnavailable, "Could not confirm Stop.")
			return
		}
	}
	// Finishing before Stop arrives is normal. Don't disclose other activity.
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
