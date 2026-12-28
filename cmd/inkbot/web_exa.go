package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	exaTool       = "web_search_advanced_exa"
	exaURL        = "https://mcp.exa.ai/mcp?tools=" + exaTool
	maxExaRawRows = 16
)

var (
	errExaLimited = errors.New("Exa search limit reached.")
	errExaDenied  = errors.New("Exa search access denied.")
)

// Anonymous access requires a direct IPv4 connection. Keep the hostname for
// the system's HTTPS certificate check; never use an environment proxy.
func exaTransport() *http.Transport {
	dialer := net.Dialer{Timeout: 4 * time.Second}
	return &http.Transport{
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			return dialer.DialContext(ctx, "tcp4", addr)
		},
		ForceAttemptHTTP2: true, DisableKeepAlives: true, MaxResponseHeaderBytes: 32 << 10,
		TLSHandshakeTimeout: 4 * time.Second, ResponseHeaderTimeout: 5 * time.Second,
	}
}

// One stateless MCP call. No discovery, remote session, credentials, result
// fetches or fallbacks. Only the short query and optional date can vary.
func searchExa(ctx context.Context, query, startPublishedDate string) ([]webResult, error) {
	return searchExaWith(ctx, query, startPublishedDate, exaTransport())
}

func searchExaWith(ctx context.Context, query, startPublishedDate string, transport http.RoundTripper) ([]webResult, error) {
	if transport == nil || ctx.Err() != nil || !validWebQuery(query) || documentUUID.MatchString(query) || privateWebTerms.MatchString(query) {
		return nil, errWebUnavailable
	}
	now := time.Now()
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	args := map[string]any{"query": query, "type": "auto", "numResults": maxWebResults, "enableHighlights": true, "textMaxCharacters": 450}
	if startPublishedDate != "" {
		if !validExaStartDate(startPublishedDate, now) {
			return nil, errWebUnavailable
		}
		args["startPublishedDate"] = startPublishedDate + "T00:00:00Z"
	}
	body, err := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "tools/call",
		"params": map[string]any{"name": exaTool, "arguments": args}})
	if err != nil {
		return nil, errWebUnavailable
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, exaURL, bytes.NewReader(body))
	if err != nil {
		return nil, errWebUnavailable
	}
	req.GetBody = nil
	req.Header.Set("User-Agent", "InkBot (+https://github.com/CarlSchader/inkbot)")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	client := http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errWebUnavailable
	}
	defer resp.Body.Close()
	if ctx.Err() != nil {
		return nil, errWebUnavailable
	}
	switch resp.StatusCode {
	case http.StatusForbidden:
		return nil, errExaDenied
	case http.StatusTooManyRequests:
		return nil, errExaLimited
	case http.StatusOK:
	default:
		return nil, errWebUnavailable
	}
	kind, params, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if err != nil || len(resp.Header.Values("Content-Type")) != 1 || (kind != "application/json" && kind != "text/event-stream") ||
		(len(params) != 0 && (len(params) != 1 || !strings.EqualFold(params["charset"], "utf-8"))) ||
		len(resp.Header.Values("Content-Encoding")) != 0 || resp.ContentLength > maxWebPage {
		return nil, errWebUnavailable
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxWebPage+1))
	if err != nil || ctx.Err() != nil || len(data) > maxWebPage || !utf8.Valid(data) ||
		(resp.ContentLength >= 0 && resp.ContentLength != int64(len(data))) {
		return nil, errWebUnavailable
	}
	if kind == "text/event-stream" {
		data = exaEvent(data)
	}
	results, err := parseExa(data, now)
	if ctx.Err() != nil {
		return nil, errWebUnavailable
	}
	return results, err
}

// Unlike model streams there is exactly one JSON-RPC reply. Require the
// terminating blank line, and reject a second event even after a valid result.
func exaEvent(data []byte) []byte {
	var payload []byte
	var named, done bool
	for len(data) > 0 {
		line, rest, ok := bytes.Cut(data, []byte{'\n'})
		if !ok {
			return nil
		}
		data = rest
		line = bytes.TrimSuffix(line, []byte{'\r'})
		switch {
		case len(line) == 0:
			if named && len(payload) == 0 {
				return nil
			}
			done = len(payload) > 0
		case line[0] == ':': // keepalive comment
		case done:
			return nil
		case bytes.HasPrefix(line, []byte("data:")):
			payload = append(payload, bytes.TrimPrefix(line[5:], []byte{' '})...)
			payload = append(payload, '\n')
		case !named && bytes.HasPrefix(line, []byte("event:")) && strings.TrimSpace(string(line[6:])) == "message":
			named = true
		case bytes.HasPrefix(line, []byte("id:")) && len(line) <= 259 && !bytes.ContainsRune(line, 0):
		default:
			return nil
		}
	}
	if !done {
		return nil
	}
	return payload
}

// The JSON-RPC envelope and MCP content are exact, single-valued objects.
// Treat tool errors as errors, never as a result or a user-visible message.
func parseExa(data []byte, now time.Time) ([]webResult, error) {
	var version string
	var id, result, content, meta json.RawMessage
	var failed bool
	if !json.Valid(data) || !contextObject(data, map[string]any{"jsonrpc": &version, "id": &id, "result": &result}) || version != "2.0" || string(id) != "1" ||
		!contextObject(result, map[string]any{"content": &content, "isError": &failed, "_meta": &meta}) {
		return nil, errWebUnavailable
	}
	if meta != nil {
		fields := trailerFields(meta)
		if fields == nil || hasProviderError(fields["error"]) {
			return nil, errWebUnavailable
		}
		switch string(fields["ai.exa/ratelimited"]) {
		case "true":
			return nil, errExaLimited
		case "", "false":
		default:
			return nil, errWebUnavailable
		}
	}
	var parts []json.RawMessage
	var kind, text string
	if failed || decodeList(content, &parts, 1) != nil || len(parts) != 1 ||
		!contextObject(parts[0], map[string]any{"type": &kind, "text": &text}) || kind != "text" || !json.Valid([]byte(text)) {
		return nil, errWebUnavailable
	}
	// Search metadata is not reference data. Ignore unrelated fields, but
	// never allow a second result/error or duplicate (even escaped) keys.
	fields := trailerFields([]byte(text))
	var rows []json.RawMessage
	if fields == nil || fields["error"] != nil || fields["iserror"] != nil || fields["_meta"] != nil || fields["result"] != nil ||
		fields["ai.exa/ratelimited"] != nil || decodeList(fields["results"], &rows, maxExaRawRows) != nil {
		return nil, errWebUnavailable
	}
	var results []webResult
	seen := make(map[string]bool)
	for _, raw := range rows {
		row := trailerFields(raw)
		var title, target, date, snippet string
		if row == nil ||
			(row["title"] != nil && json.Unmarshal(row["title"], &title) != nil) ||
			(row["url"] != nil && json.Unmarshal(row["url"], &target) != nil) ||
			(row["publisheddate"] != nil && json.Unmarshal(row["publisheddate"], &date) != nil) ||
			(row["text"] != nil && json.Unmarshal(row["text"], &snippet) != nil) {
			return nil, errWebUnavailable
		}
		if highlights := row["highlights"]; len(highlights) != 0 && !bytes.Equal(highlights, []byte("null")) {
			var items []string
			if decodeList(highlights, &items, 16) != nil {
				return nil, errWebUnavailable
			}
			if label := webLabel(strings.Join(items, " "), 400); label != "" {
				snippet = label
			}
		}
		if len(results) >= maxWebResults {
			continue
		}
		u := webTarget(target)
		r := webResult{Title: webLabel(title, 140), URL: u, Snippet: webLabel(snippet, 400), PublishedDate: exaPublishedDay(date, now)}
		if u != "" && !seen[u] && r.Title != "" && r.Snippet != "" {
			results = append(results, r)
			seen[u] = true
		}
	}
	if len(rows) > 0 && len(results) == 0 {
		return nil, errWebUnavailable
	}
	return results, nil
}

func validExaStartDate(s string, now time.Time) bool {
	if len(s) != len(time.DateOnly) {
		return false
	}
	t, err := time.Parse(time.DateOnly, s)
	if err != nil || t.Format(time.DateOnly) != s || t.Year() < 1990 {
		return false
	}
	return s <= now.UTC().AddDate(0, 0, 1).Format(time.DateOnly)
}

// Keep only unambiguous calendar dates or UTC-normalized RFC 3339 timestamps.
// Omit epoch sentinels, malformed strings and dates past tomorrow UTC rather
// than inventing, clamping or certifying an unreliable publication date.
func exaPublishedDay(s string, now time.Time) string {
	if len(s) < len(time.DateOnly) || len(s) > 35 || strings.TrimSpace(s) != s {
		return ""
	}
	var day string
	if len(s) == len(time.DateOnly) {
		t, err := time.Parse(time.DateOnly, s)
		if err != nil || t.Format(time.DateOnly) != s || t.Year() < 1900 || t.Unix() == 0 {
			return ""
		}
		day = s
	} else {
		if s[10] != 'T' {
			return ""
		}
		t, err := time.Parse(time.RFC3339, s)
		if err != nil {
			return ""
		}
		_, offset := t.Zone()
		if offset < -12*3600 || offset > 14*3600 || t.Year() < 1900 || t.Unix() == 0 {
			return ""
		}
		u := t.UTC()
		if u.Year() < 1900 {
			return ""
		}
		day = u.Format(time.DateOnly)
	}
	if day > now.UTC().AddDate(0, 0, 1).Format(time.DateOnly) {
		return ""
	}
	return day
}
