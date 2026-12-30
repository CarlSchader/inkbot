//go:build linux

package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestCustomProfileTimeoutMaxTokensAndIsolation(t *testing.T) {
	profileHome(t)

	// Valid bounded timeout_seconds and max_tokens for custom & named custom preset.
	sparkSettings := providerSettings{
		Model:            "qwen3-32b",
		BaseURL:          "http://100.64.0.12:8000/v1",
		AllowHTTP:        true,
		Tools:            true,
		DisableStreaming: false,
		TimeoutSeconds:   300,
		MaxTokens:        4096,
	}
	if err := saveProviderProfile("custom:spark", sparkSettings); err != nil {
		t.Fatalf("save custom:spark failed: %v", err)
	}
	p, err := loadProviderProfile("custom:spark")
	if err != nil || p.Provider != "custom" || p.CustomName != "spark" || p.TimeoutSeconds != 300 || p.MaxTokens != 4096 {
		t.Fatalf("loaded custom:spark mismatch: %+v err=%v", p, err)
	}

	// Verify completionsClient applies TimeoutSeconds and MaxTokens.
	var gotMaxTokens float64
	client := newCompletionsClient(p)
	if client.http.Timeout != 300*time.Second {
		t.Fatalf("expected 300s timeout, got %v", client.http.Timeout)
	}
	client.http.Transport = responsesTransport(func(r *http.Request) (*http.Response, error) {
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			return nil, err
		}
		gotMaxTokens, _ = body["max_tokens"].(float64)
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(`{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"ok"}}]}`)),
		}, nil
	})
	reply, issue := runQuestion(context.Background(), []apiMessage{{Role: "user", Content: []block{{Type: "text", Text: "hi"}}}}, toolGrant{}, client.step)
	if issue != nil || reply != "ok" || gotMaxTokens != 4096 {
		t.Fatalf("custom step failed: reply=%q issue=%v max_tokens=%v", reply, issue, gotMaxTokens)
	}

	// Existing default custom profile without timeout/max_tokens preserves 1024 default and v0.15.0 historyScope.
	legacy := providerSettings{Model: "qwen3-32b", BaseURL: "http://100.64.0.12:8000/v1", AllowHTTP: true, Tools: true}
	if err := saveProviderProfile("custom", legacy); err != nil {
		t.Fatal(err)
	}
	lp, err := loadProviderProfile("custom")
	if err != nil {
		t.Fatal(err)
	}
	bLegacy := &bridge{completions: newCompletionsClient(lp)}
	bSpark := &bridge{completions: newCompletionsClient(p)}
	if bLegacy.chatTimeout() != defaultChatTimeout*time.Second || bSpark.chatTimeout() != 300*time.Second {
		t.Fatal("wrong chatTimeout")
	}
	wantV015Scope := historyDigest("custom", lp.Endpoint, lp.Model, lp.APIKey, "true", "false")
	gotLegacyScope, err := bLegacy.historyScope()
	gotSparkScope, err2 := bSpark.historyScope()
	if err != nil || err2 != nil || gotLegacyScope != wantV015Scope || gotSparkScope == gotLegacyScope {
		t.Fatalf("historyScope compatibility or isolation failed: legacy=%s want=%s spark=%s", gotLegacyScope, wantV015Scope, gotSparkScope)
	}

	// Reject out-of-range, non-integer, and non-custom timeout_seconds / max_tokens.
	for _, bad := range []providerSettings{
		{Model: "m", BaseURL: "https://h.invalid/v1", TimeoutSeconds: 29},
		{Model: "m", BaseURL: "https://h.invalid/v1", TimeoutSeconds: 601},
		{Model: "m", BaseURL: "https://h.invalid/v1", MaxTokens: 255},
		{Model: "m", BaseURL: "https://h.invalid/v1", MaxTokens: 16385},
	} {
		if err := saveProviderProfile("custom:bad", bad); err == nil {
			t.Fatalf("accepted out-of-range custom settings: %+v", bad)
		}
	}
	for _, nonCustom := range []string{"openai", "openrouter"} {
		if err := saveProviderProfile(nonCustom, providerSettings{Model: "gpt-5", APIKey: "k", MaxTokens: 2048}); err == nil {
			t.Fatalf("%s accepted max_tokens", nonCustom)
		}
		if err := saveProviderProfile(nonCustom, providerSettings{Model: "gpt-5", APIKey: "k", TimeoutSeconds: 120}); err == nil {
			t.Fatalf("%s accepted timeout_seconds", nonCustom)
		}
	}
	// Reject bad custom slugs.
	for _, badSlug := range []string{"custom:", "custom:UPPER", "custom:_active", "custom:../x", "custom:a b", "custom:" + strings.Repeat("a", 33)} {
		if err := saveProviderProfile(badSlug, sparkSettings); err == nil {
			t.Fatalf("accepted invalid custom slug %q", badSlug)
		}
	}

	// Startup resolution honors _active.json and falls back to custom.json when cleared,
	// while -check-profile validates the exact named profile (never silently substituting _active.json).
	if err := writeCustomActive("spark"); err != nil {
		t.Fatal(err)
	}
	boot, err := loadStartupProviderProfile("custom")
	if err != nil || boot.CustomName != "spark" {
		t.Fatalf("startup did not load active custom preset: %+v %v", boot, err)
	}
	if b, err := selectBridge(false, false, "custom:spark", true, false); b != nil || err != nil {
		t.Fatalf("-provider custom:spark -check-profile failed: %v", err)
	}
	// Remove default custom.json while _active.json still points to spark:
	// -provider custom -check-profile MUST fail (missing custom.json), NOT pass via spark!
	defaultCustomPath, err := providerProfilePath("custom", false)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(defaultCustomPath); err != nil {
		t.Fatal(err)
	}
	if _, err := selectBridge(false, false, "custom", true, false); err == nil {
		t.Fatal("-provider custom -check-profile validated _active.json instead of custom.json")
	}
	// Restore custom.json, then verify deleteCustomPreset("spark") clears _active.json cleanly.
	if err := saveProviderProfile("custom", legacy); err != nil {
		t.Fatal(err)
	}
	if err := deleteCustomPreset("spark"); err != nil {
		t.Fatalf("deleteCustomPreset failed: %v", err)
	}
	if active, err := activeCustomPreset(); err != nil || active != "" {
		t.Fatalf("deleteCustomPreset left dangling _active.json: %q err=%v", active, err)
	}
	boot, err = loadStartupProviderProfile("custom")
	if err != nil || boot.CustomName != "" {
		t.Fatalf("startup did not fall back to default custom.json after deleting active preset: %+v %v", boot, err)
	}
}

type probeMockTransport func(*http.Request) (*http.Response, error)

func (f probeMockTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.Body != nil {
		defer r.Body.Close()
	}
	return f(r)
}

func TestConnectionsNamedCustomAndTestProbe(t *testing.T) {
	c, _ := connectionFixture(t, "arm64", false)
	c.current.connections = true
	draftDir := filepath.Join(t.TempDir(), draftsDirName)
	studyDir := filepath.Join(t.TempDir(), studyDirName)
	updateMust(t, os.Mkdir(draftDir, 0700))
	updateMust(t, os.Mkdir(studyDir, 0700))
	c.current.drafts = newDraftStore(draftDir, c.current)
	c.current.study = newStudyStore(studyDir, c.current)
	defer c.close()

	var probeCalls atomic.Int32
	c.probeTransport = probeMockTransport(func(r *http.Request) (*http.Response, error) {
		probeCalls.Add(1)
		if r.Method != http.MethodGet || r.Body != nil && r.Body != http.NoBody || !strings.HasSuffix(r.URL.Path, "/models") {
			t.Errorf("probe sent non-GET or non-/models request: %s %s", r.Method, r.URL.String())
			return nil, errors.New("bad probe")
		}
		if r.Header.Get("Authorization") == "Bearer bad-secret-token" {
			return &http.Response{
				StatusCode: 401,
				Header:     http.Header{"Content-Type": {"application/json"}},
				Body:       io.NopCloser(strings.NewReader(`{"error":"SENSITIVE_SERVER_LEAK bad-secret-token"}`)),
			}, nil
		}
		if r.URL.Host == "127.0.0.1:19999" {
			return &http.Response{
				StatusCode: 302,
				Header:     http.Header{"Location": {"https://attacker.invalid/steal"}},
				Body:       io.NopCloser(strings.NewReader("")),
			}, nil
		}
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(`{"data":[{"id":"qwen3-32b"},{"id":"llama3-8b"}]}`)),
		}, nil
	})

	call := func(body string, want int) map[string]any {
		t.Helper()
		return connectionResponse(t, c, connectionPost(http.MethodPost, "/v1/connections", body), want)
	}

	sess := c.current.session
	// Initial list_custom is empty and creates no directory.
	listed := call(`{"session":"`+sess+`","action":"list_custom"}`, 200)
	if listed["active"] != "demo" || listed["defaultSaved"] != false || len(listed["presets"].([]any)) != 0 {
		t.Fatalf("unexpected initial list_custom: %v", listed)
	}

	// Create and save custom:spark with timeout_seconds & max_tokens.
	cr := call(`{"session":"`+sess+`","action":"create","provider":"custom:spark"}`, 200)
	ticket := cr["ticket"].(string)
	sparkJSON := `{"model":"qwen3-32b","api_key":"sk-spark-secret-key","base_url":"http://100.64.0.12:8000/v1","allow_http":true,"tools":true,"disable_streaming":false,"timeout_seconds":240,"max_tokens":4096}`
	call(`{"session":"`+sess+`","action":"save","ticket":"`+ticket+`","settings":`+sparkJSON+`}`, 200)

	// list_custom shows spark cleanly without API key.
	listed = call(`{"session":"`+sess+`","action":"list_custom"}`, 200)
	presets := listed["presets"].([]any)
	if len(presets) != 1 {
		t.Fatalf("expected 1 preset, got %v", listed)
	}
	p0 := presets[0].(map[string]any)
	if p0["provider"] != "custom:spark" || p0["name"] != "spark" || p0["timeoutSeconds"].(float64) != 240 || p0["maxTokens"].(float64) != 4096 || p0["authority"] != "100.64.0.12:8000" {
		t.Fatalf("unexpected preset summary: %v", p0)
	}

	// Review custom:spark -> tap Test connection -> confirm MUST STILL SUCCEED (test never invalidates review ticket!).
	rev := call(`{"session":"`+sess+`","action":"review","provider":"custom:spark"}`, 200)
	revTicket := rev["ticket"].(string)
	if rev["provider"] != "custom:spark" || rev["timeoutSeconds"].(float64) != 240 || rev["maxTokens"].(float64) != 4096 {
		t.Fatalf("unexpected review: %v", rev)
	}

	probe := call(`{"session":"`+sess+`","action":"test","provider":"custom:spark"}`, 200)
	if probe["ok"] != true || probe["reachable"] != true || probe["modelCount"].(float64) != 2 || probe["modelFound"] != true || probeCalls.Load() != 1 {
		t.Fatalf("unexpected probe result: %v (calls=%d)", probe, probeCalls.Load())
	}

	// Confirm switch using the review ticket acquired BEFORE test!
	conf := call(`{"session":"`+sess+`","action":"confirm","ticket":"`+revTicket+`"}`, 200)
	sess2 := conf["session"].(string)
	if sess2 == sess || c.current.provider() != "custom" || c.current.activeConnection() != "custom:spark" {
		t.Fatalf("switch to custom:spark failed: active=%s", c.current.activeConnection())
	}

	// /health with X-InkBot-Custom: 1 reports customProfiles, customName, customModel, chatTimeoutSeconds.
	hReq := connectionPost(http.MethodGet, "/health", "")
	hReq.Header.Set("X-InkBot-Custom", "1")
	hOut := connectionResponse(t, c, hReq, 200)
	if hOut["provider"] != "custom" || hOut["customProfiles"] != true || hOut["customName"] != "spark" || hOut["customModel"] != "qwen3-32b" || hOut["chatTimeoutSeconds"].(float64) != 240 {
		t.Fatalf("unexpected custom health: %v", hOut)
	}

	// Cannot delete active custom preset (409).
	call(`{"session":"`+sess2+`","action":"delete_custom","provider":"custom:spark"}`, 409)

	// Test active connection directly; also test demo (0 network calls).
	activeProbe := call(`{"session":"`+sess2+`","action":"test","provider":"custom:spark"}`, 200)
	if activeProbe["ok"] != true || probeCalls.Load() != 2 {
		t.Fatalf("active probe failed: %v", activeProbe)
	}
	demoProbe := call(`{"session":"`+sess2+`","action":"test","provider":"demo"}`, 200)
	if demoProbe["ok"] != true || probeCalls.Load() != 2 {
		t.Fatalf("demo probe should be local-only: %v calls=%d", demoProbe, probeCalls.Load())
	}

	// Create a second preset with bad key and verify 401 never leaks secret or server error body.
	cr2 := call(`{"session":"`+sess2+`","action":"create","provider":"custom:badauth"}`, 200)
	badAuthJSON := `{"model":"llama3","api_key":"bad-secret-token","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":true}`
	call(`{"session":"`+sess2+`","action":"save","ticket":"`+cr2["ticket"].(string)+`","settings":`+badAuthJSON+`}`, 200)
	w := httptest.NewRecorder()
	c.ServeHTTP(w, connectionPost(http.MethodPost, "/v1/connections", `{"session":"`+sess2+`","action":"test","provider":"custom:badauth"}`))
	if w.Code != 200 || strings.Contains(w.Body.String(), "bad-secret-token") || strings.Contains(w.Body.String(), "SENSITIVE_SERVER_LEAK") {
		t.Fatalf("401 probe leaked secret or error body: %d %s", w.Code, w.Body.String())
	}
	var badRes map[string]any
	updateMust(t, json.Unmarshal(w.Body.Bytes(), &badRes))
	if badRes["ok"] != false || badRes["reachable"] != true || badRes["httpStatus"].(float64) != 401 {
		t.Fatalf("unexpected 401 probe result: %v", badRes)
	}

	// Redirect must NOT be followed.
	cr3 := call(`{"session":"`+sess2+`","action":"create","provider":"custom:redir"}`, 200)
	redirJSON := `{"model":"llama3","api_key":"sk-redir-secret","base_url":"http://127.0.0.1:19999/v1","allow_http":true,"tools":false,"disable_streaming":true}`
	call(`{"session":"`+sess2+`","action":"save","ticket":"`+cr3["ticket"].(string)+`","settings":`+redirJSON+`}`, 200)
	redirRes := call(`{"session":"`+sess2+`","action":"test","provider":"custom:redir"}`, 200)
	if redirRes["ok"] != false || redirRes["httpStatus"].(float64) != 302 {
		t.Fatalf("redirect probe followed or misreported: %v", redirRes)
	}

	// Switch custom:spark -> custom:badauth (custom-to-custom switch!) then -> demo, then delete spark.
	rev2 := call(`{"session":"`+sess2+`","action":"review","provider":"custom:badauth"}`, 200)
	sess3 := call(`{"session":"`+sess2+`","action":"confirm","ticket":"`+rev2["ticket"].(string)+`"}`, 200)["session"].(string)
	if c.current.activeConnection() != "custom:badauth" {
		t.Fatalf("custom-to-custom switch failed: %s", c.current.activeConnection())
	}
	revDemo := call(`{"session":"`+sess3+`","action":"review","provider":"demo"}`, 200)
	sess4 := call(`{"session":"`+sess3+`","action":"confirm","ticket":"`+revDemo["ticket"].(string)+`"}`, 200)["session"].(string)
	call(`{"session":"`+sess4+`","action":"delete_custom","provider":"custom:spark"}`, 200)
	call(`{"session":"`+sess4+`","action":"delete_custom","provider":"custom:spark"}`, 404)
}

func TestCustomProfileLimitAndProbeVariants(t *testing.T) {
	c, _ := connectionFixture(t, "arm64", false)
	c.current.connections = true
	defer c.close()

	call := func(body string, want int) map[string]any {
		t.Helper()
		return connectionResponse(t, c, connectionPost(http.MethodPost, "/v1/connections", body), want)
	}
	sess := c.current.session

	// Create up to maxCustomProfiles (8) named presets; 9th must return 507.
	for i := 1; i <= maxCustomProfiles; i++ {
		name := "custom:p" + string(rune('0'+i))
		tkt := call(`{"session":"`+sess+`","action":"create","provider":"`+name+`"}`, 200)["ticket"].(string)
		cfg := `{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false}`
		call(`{"session":"`+sess+`","action":"save","ticket":"`+tkt+`","settings":`+cfg+`}`, 200)
	}
	call(`{"session":"`+sess+`","action":"create","provider":"custom:p9"}`, 507)

	// Invalid optional timeout_seconds / max_tokens in newConnectionData are rejected.
	for _, bad := range []string{
		`{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false,"timeout_seconds":null}`,
		`{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false,"timeout_seconds":10}`,
		`{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false,"timeout_seconds":30.5}`,
		`{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false,"max_tokens":"2048"}`,
		`{"model":"qwen3","api_key":"","base_url":"http://127.0.0.1:11434/v1","allow_http":true,"tools":false,"disable_streaming":false,"max_tokens":99999}`,
	} {
		if newConnectionData("custom:valid", []byte(bad)) != nil {
			t.Fatalf("accepted invalid custom payload: %s", bad)
		}
	}

	// Ollama {"models":[{"name":"..."}]} format + network error + timeout error probes.
	c.probeTransport = probeMockTransport(func(r *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(`{"models":[{"name":"mistral:7b"}]}`)),
		}, nil
	})
	res := call(`{"session":"`+sess+`","action":"test","provider":"custom:p1"}`, 200)
	if res["ok"] != true || res["modelCount"].(float64) != 1 || res["modelFound"] != false {
		t.Fatalf("unexpected Ollama probe result: %v", res)
	}

	c.probeTransport = probeMockTransport(func(*http.Request) (*http.Response, error) {
		return nil, context.DeadlineExceeded
	})
	res = call(`{"session":"`+sess+`","action":"test","provider":"custom:p1"}`, 200)
	if res["ok"] != false || res["reachable"] != false || !strings.Contains(res["status"].(string), "Timed out") {
		t.Fatalf("unexpected timeout probe result: %v", res)
	}
}
