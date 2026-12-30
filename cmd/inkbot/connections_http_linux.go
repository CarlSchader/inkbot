package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime"
	"net"
	"net/http"
	"os"
	"strings"
	"time"
	"unicode/utf8"
)

func connectionHandler(b *bridge) (http.Handler, func()) {
	if install, ok := localConnectionInstall(); ok {
		return install.handler(b)
	}
	return b, b.close
}

func (t connectionInstall) handler(b *bridge) (http.Handler, func()) {
	// Do not offer switching to a direct invocation of the same binary.
	// Check the actual systemd MainPID and unit again for every mutation.
	groups, _ := os.ReadFile(t.path("/proc/self/cgroup"))
	for _, line := range strings.Split(string(groups), "\n") {
		fields := strings.SplitN(line, ":", 3)
		if len(fields) == 3 && (fields[1] == "" || fields[1] == "name=systemd") && fields[2] == "/system.slice/"+bridgeUnit && t.layout(b.provider()) != nil && t.tabletFirmware() != "" {
			b.connections = true
			c := &connectionSwitch{current: b, install: t}
			return c, c.close
		}
	}
	return b, b.close
}

func (c *connectionSwitch) close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.pending = nil
	if c.current != nil {
		c.current.close()
		c.current = nil
	}
}

func (c *connectionSwitch) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/v1/connections" && c.mu.TryRLock() {
		defer c.mu.RUnlock()
		if c.current != nil && !c.quarantined {
			c.current.ServeHTTP(w, r)
			return
		}
		connectionFailure(w, connectionUncertain)
		return
	}
	if r.URL.Path != "/v1/connections" {
		connectionFailure(w, connectionBusy)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	opt := r.Header.Values("X-InkBot-Connections")
	if err != nil || host != "127.0.0.1" || r.Host != listenAddr || r.URL.RawPath != "" || r.URL.RawQuery != "" || r.URL.ForceQuery || len(opt) != 1 || opt[0] != "1" {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	for _, name := range []string{"Origin", "Sec-Fetch-Site", "Authorization", "Proxy-Authorization", "Cookie", "Content-Encoding"} {
		if len(r.Header.Values(name)) != 0 {
			fail(w, http.StatusForbidden, "Only local app requests are accepted.")
			return
		}
	}
	media, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "application/json" || len(r.Header.Values("Content-Type")) != 1 || len(params) > 0 && (len(params) != 1 || !strings.EqualFold(params["charset"], "UTF-8")) {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxProfileBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid connection request size.")
		return
	}
	result, issue := c.action(r.Context(), raw)
	if issue != nil {
		connectionFailure(w, issue)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func connectionFailure(w http.ResponseWriter, p *problem) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	fail(w, p.status, p.message)
}

// Only the write-only Save step accepts settings. It cannot name a provider:
// the previous Create binds that decision. Never echo a submitted field.
func (c *connectionSwitch) action(parent context.Context, raw []byte) (any, *problem) {
	var session, action, provider, ticket string
	var settings json.RawMessage
	fields := map[string]any{"session": &session, "action": &action, "provider": &provider, "ticket": &ticket, "settings": &settings}
	d := json.NewDecoder(bytes.NewReader(raw))
	if !utf8.Valid(raw) || readChatObject(d, fields) != nil || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 || !validRequestID(session) {
		return nil, connectionInvalid
	}
	timeout := 5 * time.Second
	if action == "test" {
		timeout = 8 * time.Second
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	if action == "list_custom" && len(fields) == 3 {
		return c.listCustom(ctx, session)
	}
	if len(fields) == 2 && validConnectionTarget(provider) {
		switch action {
		case "review":
			return c.review(ctx, session, provider)
		case "create":
			id, issue := c.beginCreate(ctx, session, provider)
			return map[string]string{"ticket": id}, issue
		case "test":
			return c.testConnection(ctx, session, provider)
		case "delete_custom":
			if _, ok := parseCustomPreset(provider); ok {
				return map[string]bool{"ok": true}, c.deleteCustom(ctx, session, provider)
			}
		}
	}
	if validRequestID(ticket) {
		switch {
		case action == "cancel" && len(fields) == 2:
			return map[string]bool{"ok": true}, c.cancel(session, ticket)
		case action == "confirm" && len(fields) == 2:
			id, issue := c.confirm(ctx, session, ticket)
			return map[string]string{"session": id}, issue
		case action == "save" && len(fields) == 1 && settings != nil:
			return map[string]bool{"saved": true}, c.save(ctx, session, ticket, settings)
		}
	}
	return nil, connectionInvalid
}
