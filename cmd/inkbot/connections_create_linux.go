package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

var (
	connectionExists     = &problem{http.StatusConflict, "This profile already exists. Review the saved connection or replace it on your computer."}
	connectionInvalid    = &problem{http.StatusBadRequest, "Check the provider, model, key and server options. Nothing was saved."}
	connectionWriteError = &problem{http.StatusServiceUnavailable, "Could not confirm saving. Check the saved profile before trying again. The active connection did not change."}
	connectionCustomFull = &problem{http.StatusInsufficientStorage, "Maximum 8 custom profiles reached. Delete an unused custom profile first."}
)

func connectionPath(provider string, create bool) (string, error) {
	if provider == "anthropic" {
		dir, err := profileConfigDir(create)
		return filepath.Join(dir, "inkbot.env"), err
	}
	return providerProfilePath(provider, create)
}

// Genuine absence is the only state in which a new profile may be created.
// Never offer a way around a damaged, linked or unrecognized existing file.
func freshConnectionPath(provider string) *problem {
	path, err := connectionPath(provider, false)
	if errors.Is(err, errProfileName) {
		return connectionInvalid
	}
	if errors.Is(err, errProfileMissing) || err == nil && updateAbsent(path) {
		return nil
	}
	if err == nil {
		if saved, _ := savedConnection(provider); saved != nil {
			return connectionExists
		}
	}
	return connectionUnavailable
}

func (c *connectionSwitch) beginCreate(ctx context.Context, session, provider string) (string, *problem) {
	if !c.mu.TryLock() {
		return "", connectionBusy
	}
	defer c.mu.Unlock()
	mode, issue := c.check(ctx, session)
	if issue != nil {
		return "", issue
	}
	c.pending = nil
	if provider == c.current.activeConnection() {
		return "", connectionExists
	}
	if issue := freshConnectionPath(provider); issue != nil {
		return "", issue
	}
	if _, ok := parseCustomPreset(provider); ok {
		n, err := countCustomPresets()
		if err != nil {
			return "", connectionUnavailable
		}
		if n >= maxCustomProfiles {
			return "", connectionCustomFull
		}
	}
	// Typing a long key needs more time than confirming a saved connection.
	r := connectionReview{connectionLabel: connectionLabel{Provider: provider}, Ticket: randomHex(16)}
	c.pending = &connectionTicket{choice: r, mode: mode, create: true, expires: time.Now().Add(5 * time.Minute)}
	return r.Ticket, nil
}

func parseOptionalBoundedInt(raw json.RawMessage, minVal, maxVal int) (int, bool) {
	s := string(raw)
	if s == "0" {
		return 0, true
	}
	if !strictPosInt.MatchString(s) {
		return 0, false
	}
	n, err := strconv.Atoi(s)
	return n, err == nil && n >= minVal && n <= maxVal
}

// Require explicit choices, even for false booleans and keyless custom
// servers. No omitted/null field may silently select the desktop defaults.
func newConnectionData(provider string, raw []byte) []byte {
	if len(raw) > maxProfileBytes || !utf8.Valid(raw) {
		return nil
	}
	var model, key, base *string
	var timeoutRaw, maxTokensRaw json.RawMessage
	var s providerSettings
	fields := map[string]any{"model": &model, "api_key": &key}
	custom := isCustomProvider(provider)
	if validProfileTarget(provider) {
		fields["tools"] = &s.Tools
	} else if provider != "anthropic" {
		return nil
	}
	if custom {
		fields["base_url"], fields["allow_http"], fields["disable_streaming"] = &base, &s.AllowHTTP, &s.DisableStreaming
		fields["timeout_seconds"], fields["max_tokens"] = &timeoutRaw, &maxTokensRaw
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if readChatObject(d, fields) != nil || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 || model == nil || key == nil || !publicConnectionValue(*model, *key) {
		return nil
	}
	if custom {
		if fields["timeout_seconds"] == nil {
			n, ok := parseOptionalBoundedInt(timeoutRaw, minTimeoutSeconds, maxTimeoutSeconds)
			if !ok {
				return nil
			}
			s.TimeoutSeconds = n
		}
		delete(fields, "timeout_seconds")
		if fields["max_tokens"] == nil {
			n, ok := parseOptionalBoundedInt(maxTokensRaw, minMaxTokens, maxMaxTokens)
			if !ok {
				return nil
			}
			s.MaxTokens = n
		}
		delete(fields, "max_tokens")
	}
	if len(fields) != 0 {
		return nil
	}
	s.Model, s.APIKey = *model, *key
	if provider == "anthropic" {
		data, _ := encodeClaudeSettings(s)
		return data
	}
	if custom {
		if base == nil || s.APIKey != "" && strings.Contains(*base, s.APIKey) || connectionSecret.MatchString(*base) {
			return nil
		}
		s.BaseURL = *base
	}
	p, err := s.profile(provider)
	var label connectionLabel
	if err != nil || !validOpenRouterID(s.Model) || custom && !label.custom(p) {
		return nil
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil || len(data)+1 > maxProfileBytes {
		return nil
	}
	return append(data, '\n')
}

// A desktop wizard may have saved a profile since the editor opened. Use
// RENAME_NOREPLACE, not the wizard's intentional replacement operation.
func publishConnectionFile(path string, data []byte, ready func() bool) bool {
	dir := filepath.Dir(path)
	f, err := os.CreateTemp(dir, ".pending-*")
	if err != nil {
		return false
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err != nil || closeErr != nil || !ready() {
		return false
	}
	return updateRename(f.Name(), path, renameNew) == nil && updateSyncDir(dir)
}

func (c *connectionSwitch) save(ctx context.Context, session, ticket string, raw []byte) *problem {
	if !c.mu.TryLock() {
		return connectionBusy
	}
	defer c.mu.Unlock()
	a, issue := c.take(ctx, session, ticket, true)
	if issue != nil {
		return issue
	}
	provider := a.choice.Provider
	if issue := freshConnectionPath(provider); issue != nil {
		return issue
	}
	if _, ok := parseCustomPreset(provider); ok {
		n, err := countCustomPresets()
		if err != nil {
			return connectionUnavailable
		}
		if n >= maxCustomProfiles {
			return connectionCustomFull
		}
	}
	data := newConnectionData(provider, raw)
	if data == nil {
		return connectionInvalid
	}
	path, err := connectionPath(provider, true)
	if err != nil {
		return connectionWriteError
	}
	ready := func() bool {
		current, err := connectionPath(provider, false)
		return err == nil && path == current && runningConnectionMatches(c.current) && os.SameFile(a.mode, c.install.mode(c.current.provider())) && ctx.Err() == nil && time.Now().Before(a.expires)
	}
	if !publishConnectionFile(path, data, ready) {
		return connectionWriteError
	}
	return nil // saving never activates the profile or sends a test request
}
