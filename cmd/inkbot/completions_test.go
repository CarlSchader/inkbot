package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
)

func TestProfileSelectionAndSessions(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("ANTHROPIC_API_KEY", "unrelated-fixture")
	for _, tc := range []struct {
		demo, plan       bool
		name             string
		check, configure bool
	}{
		{true, true, "", false, false}, {true, false, "openai", false, false}, {false, true, "custom", false, false},
		{false, false, "", true, false}, {false, false, "", false, true}, {false, false, "custom", true, true},
		{false, false, "unknown", false, false}, {false, false, "openai", false, false}, // profile missing: no fallback
	} {
		if b, err := selectBridge(tc.demo, tc.plan, tc.name, tc.check, tc.configure); b != nil || err == nil {
			t.Fatal("invalid or missing mode accepted")
		}
	}
	for _, name := range []string{"openai", "openrouter", "custom"} {
		s := providerSettings{Model: "fixture-model", APIKey: "fixture-" + name, Tools: false}
		if name == "custom" {
			s.BaseURL, s.AllowHTTP, s.APIKey = "http://127.0.0.1:9876/v1", true, ""
		}
		if err := saveProviderProfile(name, s); err != nil {
			t.Fatal(err)
		}
		if b, err := selectBridge(false, false, name, true, false); b != nil || err != nil {
			t.Fatal("offline validation did not exit cleanly")
		}
		b, err := selectBridge(false, false, name, false, false)
		if err != nil || b.demo || b.plan != nil || b.api.key != "" || b.provider() != name || len(b.session) != 32 || b.libraryRoot() != "" {
			t.Fatal("wrong provider or implicit library access")
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil))
		var info map[string]any
		if json.Unmarshal(w.Body.Bytes(), &info) != nil || info["provider"] != name || info["session"] != b.session || info["documents"] != nil || strings.Contains(w.Body.String(), "fixture") || strings.Contains(w.Body.String(), "9876") {
			t.Fatal("provider health omitted identity or leaked settings")
		}
		calls := 0
		b.completions.http.Transport = responsesTransport(func(r *http.Request) (*http.Response, error) {
			calls++
			data, _ := io.ReadAll(r.Body)
			if bytes.Contains(data, []byte(`"tools"`)) || bytes.Contains(data, []byte("unrelated-fixture")) || bytes.Contains(data, []byte(b.session)) || r.Header.Get("x-api-key") != "" {
				t.Fatal("tools or unrelated credentials sent")
			}
			return testPlanResponse(200, `{"choices":[{"message":{"role":"assistant","content":"plain text"}}]}`), nil
		})
		checkResponse(t, post(b, textChat), 409, "changed")
		checkResponse(t, post(b, strings.Replace(textChat, "{", `{"session":"stale",`, 1)), 409, "changed")
		body := strings.Replace(textChat, "{", `{"session":"`+b.session+`","documents":{"library":true},`, 1)
		checkResponse(t, post(b, body), 200, "plain text")
		if calls != 1 {
			t.Fatal("incorrect provider request count")
		}
	}
}

func TestDocumentMetadataOnlyOnFirstCall(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("descriptor-relative library is Linux-only")
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	const parent = "00000000-0000-0000-0000-000000000001"
	const id = "00000000-0000-0000-0000-000000000002"
	const page = "00000000-0000-0000-0000-000000000003"
	for path, contents := range map[string]string{
		parent + ".metadata": `{"type":"CollectionType","visibleName":"Folder","parent":""}`,
		id + ".metadata":     `{"type":"DocumentType","visibleName":"Book","parent":"` + parent + `"}`,
		id + ".content":      `{"fileType":"pdf","pageCount":1,"pages":["` + page + `"]}`,
		id + ".pdf":          "synthetic unsent content",
	} {
		if err := os.WriteFile(filepath.Join(root, path), []byte(contents), 0600); err != nil {
			t.Fatal(err)
		}
	}
	const docs = `"documents":{"id":"{` + id + `}","pageId":"` + page + `","region":{"left":0,"top":0,"right":0.45,"bottom":1}}`
	body := `{"session":"fixture-session",` + docs + `,"context":{"title":"` + id + `","page":1,"viewport":{"x":12,"y":21,"width":30,"height":40}},"messages":[{"role":"user","text":"What is here?"}]}`
	var requests atomic.Int32
	b := mockBridge(t, func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		data, _ := io.ReadAll(r.Body)
		for _, forbidden := range []string{parent, id, page, root, "synthetic unsent content", "fixture-session", "0.45", `"image"`, `"library"`} {
			if bytes.Contains(data, []byte(forbidden)) {
				t.Error("unexpected disclosure in initial provider request")
			}
		}
		var req struct {
			Messages []apiMessage
			Tools    []any
		}
		if json.Unmarshal(data, &req) != nil || len(req.Messages) != 1 || len(req.Messages[0].Content) != 2 || len(req.Tools) != 2 ||
			!strings.Contains(req.Messages[0].Content[0].Text, `"path":"Folder/Book"`) || !strings.Contains(req.Messages[0].Content[0].Text, `"viewport":{"x":12`) {
			t.Error("expected virtual path, page and viewport; no excerpt")
		}
		_, _ = io.WriteString(w, `{"content":[{"type":"text","text":"No read needed"}]}`)
	})
	b.session = "fixture-session"
	w := httptest.NewRecorder()
	b.ServeHTTP(w, httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil))
	if !strings.Contains(w.Body.String(), `"documents":true`) {
		t.Fatal("missing library capability")
	}
	checkResponse(t, post(b, strings.Replace(body, `"session":"fixture-session",`, "", 1)), 409, "changed")
	checkResponse(t, post(b, strings.Replace(body, id, "../forbidden", 1)), 400, "")
	checkResponse(t, post(b, body), 200, "No read needed")
	if requests.Load() != 1 {
		t.Fatal("unexpected provider requests")
	}
}

func TestCompletionsRejectsFailuresWithoutRetry(t *testing.T) {
	for _, tc := range []struct {
		status int
		body   string
		want   int
	}{
		{302, "private", 502}, {401, "private", 401}, {413, "private", 413}, {429, "private", 429}, {500, "private", 503},
		{200, `{"error":{"message":"private"},"choices":[{"message":{"content":"private"}}]}`, 502},
		{200, `{"choices":[{"finish_reason":"length","message":{"content":"private"}}]}`, 502},
		{200, `{"choices":[{"message":{"tool_calls":[{"id":"1","type":"function","function":{"name":"read_document","arguments":"{}"}}]}}]}`, 502},
		{200, strings.Repeat(" ", 256<<10) + `{"choices":[{"message":{"content":"private"}}]}`, 502},
	} {
		client := newCompletionsClient(providerProfile{Provider: "custom", Model: "fixture-model", Endpoint: "http://127.0.0.1:8391/v1/chat/completions"})
		calls := 0
		client.http.Transport = responsesTransport(func(r *http.Request) (*http.Response, error) {
			calls++
			h := http.Header{"Location": {"https://example.invalid/redirect"}}
			return &http.Response{StatusCode: tc.status, Body: io.NopCloser(strings.NewReader(tc.body)), Header: h}, nil
		})
		text, p := runQuestion(context.Background(), toolMessages(), toolGrant{}, client.step)
		if text != "" || p == nil || p.status != tc.want || strings.Contains(p.message, "private") || calls != 1 {
			t.Fatal("provider failure retried or leaked details")
		}
	}
}
