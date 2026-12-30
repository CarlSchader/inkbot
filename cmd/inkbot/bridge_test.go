package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const textChat = `{"messages":[{"role":"user","text":"private question"}]}`

func post(b *bridge, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/chat", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

func checkResponse(t *testing.T, w *httptest.ResponseRecorder, code int, contains string) {
	t.Helper()
	if w.Code != code || w.Header().Get("Cache-Control") != "no-store" || w.Header().Get("Access-Control-Allow-Origin") != "" {
		t.Fatalf("got status %d, headers %v, body %q; want %d, private", w.Code, w.Header(), w.Body, code)
	}
	var out map[string]string
	key := "reply"
	if code != 200 {
		key = "error"
	}
	if json.Unmarshal(w.Body.Bytes(), &out) != nil || len(out) != 1 || out[key] == "" || !strings.Contains(out[key], contains) {
		t.Fatalf("expected %s containing %q, got %q", key, contains, w.Body)
	}
}

func TestConfigurationAndOfflineMode(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("ANTHROPIC_API_KEY", "")
	t.Setenv("ANTHROPIC_MODEL", "")
	if _, err := newBridge(false); err == nil {
		t.Fatal("missing key must not silently enable demo")
	}
	t.Setenv("ANTHROPIC_API_KEY", " test-key ")
	live, err := newBridge(false)
	if err != nil || live.demo || live.api.key != "test-key" || live.api.model != "claude-sonnet-4-6" ||
		live.api.endpoint != "https://api.anthropic.com/v1/messages" || live.api.http.Timeout != 90*time.Second {
		t.Fatal("unexpected production defaults")
	}
	t.Setenv("ANTHROPIC_MODEL", "alternate-model")
	live, err = newBridge(false)
	if err != nil || live.api.model != "alternate-model" {
		t.Fatal("model override ignored")
	}
	demo, err := newBridge(true)
	if err != nil || !demo.demo || demo.api.http != nil || demo.api.key != "" {
		t.Fatal("demo must not use credentials or initialize a network client")
	}
	checkResponse(t, post(demo, textChat), 200, "Offline demo: received your text.")
	checkResponse(t, post(demo, withInk("[0,0]")), 200, "Offline demo: received your ink.")
	for _, b := range []*bridge{live, demo} {
		w := httptest.NewRecorder()
		b.ServeHTTP(w, httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil))
		var health map[string]any
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil || health["ok"] != true || health["demo"] != b.demo || health["provider"] != b.provider() || len(b.session) != 32 || health["session"] != b.session ||
			health["requestId"] != nil || (b.demo && (len(health) != 4 || health["streaming"] != nil)) || (!b.demo && (len(health) != 5 || health["streaming"] != true)) {
			t.Fatalf("unexpected health response: %d %q", w.Code, w.Body)
		}
	}
}

func TestNativeOnly(t *testing.T) {
	for _, tc := range []struct {
		method, path, host, header, value string
		code                              int
	}{
		{"POST", "/v1/chat", "example.test:47831", "", "", 403},
		{"POST", "/v1/chat", listenAddr, "Origin", "https://example.test", 403},
		{"POST", "/v1/chat", listenAddr, "Origin", "null", 403},
		{"POST", "/v1/chat", listenAddr, "Origin", "", 403},
		{"POST", "/v1/chat", listenAddr, "Sec-Fetch-Site", "cross-site", 403},
		{"POST", "/v1/chat", listenAddr, "Content-Type", "text/plain", 415},
		{"POST", "/v1/chat", listenAddr, "Content-Type", "", 415},
		{"GET", "/v1/chat", listenAddr, "", "", 405},
		{"OPTIONS", "/v1/chat", listenAddr, "", "", 405},
		{"POST", "/health", listenAddr, "", "", 405},
		{"GET", "/", listenAddr, "", "", 404},
	} {
		r := httptest.NewRequest(tc.method, "http://"+tc.host+tc.path, strings.NewReader(textChat))
		r.Header.Set("Content-Type", "application/json")
		if tc.header != "" {
			r.Header.Set(tc.header, tc.value)
		}
		w := httptest.NewRecorder()
		(&bridge{demo: true}).ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
	}
}

func withInk(points string) string {
	return `{"messages":[{"role":"user","ink":{"width":1000,"height":500,"strokes":[[` + points + `]]}}]}`
}

func TestChatLimits(t *testing.T) {
	b := &bridge{demo: true}
	const pair = `{"role":"user","text":"hi"},{"role":"assistant","text":"hello"},`
	const last = `{"role":"user","text":"next"}]}`
	full := `{"messages":[` + strings.Repeat(pair, 5) + last
	stroke := "[0,0]" + strings.Repeat(",[1000,0],[0,0]", 125)
	for _, body := range []string{
		full, strings.Replace(textChat, "private question", strings.Repeat("é", 2048), 1),
		strings.Replace(full, "hello", strings.Repeat("x", maxReplyBytes), 1),
		strings.Replace(withInk("[2048,2048]"), `1000,"height":500`, `2048,"height":2048`, 1),
		withInk(stroke), withInk("[0,0]" + strings.Repeat(",[0,0]", 16383)),
		withInk("[0,0]" + strings.Repeat("],[[0,0]", 1023)), withInk("[ 1000 , 500 ]"),
		textChat + strings.Repeat(" ", maxBodyBytes-len(textChat)),
	} {
		checkResponse(t, post(b, body), 200, "Offline demo")
	}
	for _, body := range []string{
		``, `{}`, `null`, textChat + `{}`, `{"messages":[]}`, `{"messages":[{}]}`,
		strings.Replace(textChat, `"user"`, `"system"`, 1), strings.Replace(textChat, `"text"`, `"unknown"`, 1),
		strings.Replace(textChat, "private question", ` \t `, 1), strings.Replace(textChat, "private question", "\xff", 1),
		strings.Replace(textChat, "private question", strings.Repeat("é", 2049), 1),
		`{"messages":[` + strings.Repeat(pair, 6) + last, strings.TrimSuffix(full, ","+last) + `]}`,
		strings.Replace(full, "assistant", "user", 1), strings.Replace(full, "hello", "", 1),
		strings.Replace(full, "hello", strings.Repeat("x", maxReplyBytes+1), 1),
		strings.Replace(full, `"hello"`, `"hello","ink":{"width":1,"height":1,"strokes":[[[0,0]]]}`, 1),
		strings.Replace(withInk("[0,0]"), "1000", "0", 1), strings.Replace(withInk("[0,0]"), "500", "2049", 1),
		withInk(stroke + ",[1,0]"), withInk("[0,0]" + strings.Repeat(",[0,0]", 16384)),
		withInk("[0,0]" + strings.Repeat("],[[0,0]", 1024)),
		withInk("[0,0]" + strings.Repeat(",[0,0]", 16383) + "],[[1,1]"),
		withInk(""), withInk("[1]"), withInk("[1,2,3]"), withInk("null"), withInk("[null,0]"),
		withInk("[1.5,0]"), withInk("[1001,0]"), withInk("[0,501]"), withInk("[-1,0]"),
		withInk("[0,18446744073709551615]"),
	} {
		checkResponse(t, post(b, body), 400, "")
	}
	checkResponse(t, post(b, strings.Repeat(" ", maxBodyBytes)+textChat), 413, "8 MiB")
}

func TestNoConcurrentBilling(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	b := mockBridge(t, func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) == 1 {
			close(started)
			<-release
		}
		_, _ = w.Write([]byte(`{"content":[{"type":"text","text":"ok"}]}`))
	})
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- post(b, textChat) }()
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		close(release)
		t.Fatal("request never reached the mock")
	}
	second := post(b, textChat)
	close(release)
	checkResponse(t, second, 429, "in progress")
	checkResponse(t, <-done, 200, "ok")
	checkResponse(t, post(b, textChat), 200, "ok")
	if calls.Load() != 2 {
		t.Fatalf("got %d calls, want 2", calls.Load())
	}
}

type healthRoundTripper func(*http.Request) (*http.Response, error)

func (f healthRoundTripper) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestCheckBridgeHealth(t *testing.T) {
	demo := &bridge{demo: true, session: randomHex(16)}
	okTransport := healthRoundTripper(func(r *http.Request) (*http.Response, error) {
		w := httptest.NewRecorder()
		demo.ServeHTTP(w, r)
		return w.Result(), nil
	})
	if !checkBridgeHealth("http://"+listenAddr+"/health", okTransport) {
		t.Fatalf("expected healthy bridge to pass checkBridgeHealth")
	}

	for _, tc := range []struct {
		name string
		fn   func(*http.Request) (*http.Response, error)
	}{
		{"ok-false", func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(`{"ok":false}`))}, nil
		}},
		{"invalid-json", func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(`not json`))}, nil
		}},
		{"trailing-garbage", func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(`{"ok":true} junk`))}, nil
		}},
		{"status-503", func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 503, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(`{"ok":true}`))}, nil
		}},
		{"redirect-refused", func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"http://127.0.0.1:47831/other"}}, Body: io.NopCloser(strings.NewReader(`{"ok":true}`))}, nil
		}},
		{"network-error", func(*http.Request) (*http.Response, error) {
			return nil, errors.New("connection refused")
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if checkBridgeHealth("http://"+listenAddr+"/health", healthRoundTripper(tc.fn)) {
				t.Fatalf("expected checkBridgeHealth to fail for %s", tc.name)
			}
		})
	}
}
