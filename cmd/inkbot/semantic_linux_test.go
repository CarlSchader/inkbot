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
)

func semanticPost(b *bridge, body string, mutate func(*http.Request)) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/semantic", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:41236"
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.Header.Set("X-InkBot-Semantic", "1")
	if mutate != nil {
		mutate(r)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

func mockTopicVector(text string) []float64 {
	lower := strings.ToLower(text)
	var thermo, botany float64
	for _, kw := range []string{"entropy", "thermal", "carnot", "temperature", "reversible", "heat", "engine", "boiler", "steam"} {
		if strings.Contains(lower, kw) {
			thermo += 1.0
		}
	}
	for _, kw := range []string{"chlorophyll", "sunlight", "carbon", "glucose", "photosynthesis", "plant", "leaf", "sugar", "botany"} {
		if strings.Contains(lower, kw) {
			botany += 1.0
		}
	}
	if thermo > 0 || botany > 0 {
		return []float64{thermo + 0.05, botany + 0.05, 0.0, 0.0}
	}
	return []float64{0.0, 0.0, 1.0, 0.0}
}

func TestSemanticSearchEndToEndAndPrivacy(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	physFolder := fixtureUUID(20)
	botFolder := fixtureUUID(21)
	docA := fixtureUUID(1)
	docB := fixtureUUID(2)
	docCloud := fixtureUUID(3)
	docTrashed := fixtureUUID(4)

	docMetadata(t, root, physFolder, "", "Physics", "CollectionType")
	docMetadata(t, root, botFolder, "", "Botany", "CollectionType")
	docNotebook(t, root, docA, physFolder, "Thermodynamics",
		"Introduction to entropy and thermal energy flow.",
		"Carnot efficiency depends on absolute temperature and reversible cycles.")
	docNotebook(t, root, docB, botFolder, "Photosynthesis",
		"Chlorophyll pigments absorb sunlight to convert carbon dioxide into glucose.")
	docMetadata(t, root, docCloud, "", "Cloud Only", "DocumentType")
	docNotebook(t, root, docTrashed, "trash", "Trashed Secret", "Chlorophyll plant sugar secret trashed.")

	// Save cloud provider profiles to prove semantic search NEVER exposes or uses them.
	if err := saveProviderProfile("openai", providerSettings{Model: "gpt-4o", APIKey: "sk-cloud-openai-secret", Tools: true}); err != nil {
		t.Fatalf("save openai profile: %v", err)
	}
	if err := saveProviderProfile("openrouter", providerSettings{Model: "anthropic/claude-3.5-sonnet", APIKey: "sk-or-cloud-secret", Tools: true}); err != nil {
		t.Fatalf("save openrouter profile: %v", err)
	}

	var embedCalls atomic.Int32
	var embedInputs atomic.Int32
	var embedMode atomic.Int32 // 0=ok, 1=network error, 2=redirect, 3=http 500
	var lastAuth atomic.Value
	var llmCalls atomic.Int32

	sem := &semanticStore{
		transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
			embedCalls.Add(1)
			lastAuth.Store(r.Header.Get("Authorization"))
			if r.Method != http.MethodPost || r.URL.String() != "http://127.0.0.1:11434/v1/embeddings" {
				t.Errorf("unexpected embedding URL: %s %s", r.Method, r.URL.String())
				return &http.Response{StatusCode: http.StatusNotFound, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("{}"))}, nil
			}
			switch embedMode.Load() {
			case 1:
				return nil, errors.New("connection refused")
			case 2:
				return &http.Response{
					StatusCode: http.StatusFound,
					Header:     http.Header{"Location": {"https://evil.example/steal"}},
					Body:       io.NopCloser(strings.NewReader("")),
				}, nil
			case 3:
				return &http.Response{
					StatusCode: http.StatusInternalServerError,
					Header:     http.Header{"Content-Type": {"application/json"}},
					Body:       io.NopCloser(strings.NewReader(`{"error":"internal secret sk-local-secret-token"}`)),
				}, nil
			}
			var req struct {
				Model string   `json:"model"`
				Input []string `json:"input"`
			}
			raw, err := io.ReadAll(r.Body)
			if err != nil || json.Unmarshal(raw, &req) != nil || len(req.Input) == 0 {
				return &http.Response{StatusCode: http.StatusBadRequest, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("{}"))}, nil
			}
			embedInputs.Add(int32(len(req.Input)))
			type item struct {
				Index     int       `json:"index"`
				Embedding []float64 `json:"embedding"`
			}
			items := make([]item, len(req.Input))
			for i, txt := range req.Input {
				items[i] = item{Index: i, Embedding: mockTopicVector(txt)}
			}
			out, _ := json.Marshal(map[string]any{"data": items})
			return &http.Response{
				StatusCode: http.StatusOK,
				Header:     http.Header{"Content-Type": {"application/json"}},
				Body:       io.NopCloser(strings.NewReader(string(out))),
			}, nil
		}),
	}

	b := &bridge{
		session:  randomHex(16),
		semantic: sem,
		completions: &completionsClient{
			profile: providerProfile{Provider: "openai", Model: "gpt-4o", APIKey: "sk-cloud-openai-secret", Endpoint: "https://api.openai.com/v1/chat/completions", Tools: true},
			http: &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
				llmCalls.Add(1)
				return nil, errors.New("unexpected chat LLM call")
			})},
		},
	}
	defer b.close()

	// 1. Default state: OFF, /health advertises semantic:true, semanticEnabled:false, semanticIndexedDocs:0.
	hr := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	hr.Header.Set("X-InkBot-Semantic", "1")
	hr.Header.Set("X-InkBot-LibrarySearch", "1")
	hw := httptest.NewRecorder()
	b.ServeHTTP(hw, hr)
	var health map[string]any
	if hw.Code != 200 || json.Unmarshal(hw.Body.Bytes(), &health) != nil ||
		health["semantic"] != true || health["semanticEnabled"] != false || health["semanticIndexedDocs"] != float64(0) {
		t.Fatalf("unexpected default /health semantic fields: %d %s", hw.Code, hw.Body)
	}

	// Status shows enabled:false and empty customProfiles [] (cloud profiles excluded!).
	w := semanticPost(b, `{"session":"`+b.session+`","action":"status"}`, nil)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"customProfiles":[]`) {
		t.Fatalf("expected empty customProfiles array with only cloud profiles saved, got %d %s", w.Code, w.Body)
	}
	if strings.Contains(w.Body.String(), "openai") || strings.Contains(w.Body.String(), "openrouter") || strings.Contains(w.Body.String(), "sk-cloud") {
		t.Fatalf("cloud provider leaked into semantic status: %s", w.Body)
	}

	// Enabling without any saved custom profile must fail with 400.
	w = semanticPost(b, `{"session":"`+b.session+`","action":"configure","enabled":true,"customSlug":"","model":"nomic-embed-text"}`, nil)
	if w.Code != 400 {
		t.Fatalf("expected 400 enabling without custom profile, got %d %s", w.Code, w.Body)
	}
	// Rebuilding while disabled must fail with 400.
	w = semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	if w.Code != 400 {
		t.Fatalf("expected 400 rebuilding while disabled, got %d %s", w.Code, w.Body)
	}

	// 2. Save default custom + named custom preset with a private API key.
	localSecret := "sk-local-secret-token"
	if err := saveProviderProfile("custom", providerSettings{
		Model:     "qwen3-32b",
		BaseURL:   "http://100.64.0.2:8000/v1",
		AllowHTTP: true,
		Tools:     true,
	}); err != nil {
		t.Fatalf("save default custom profile: %v", err)
	}
	if err := saveProviderProfile("custom:local-embed", providerSettings{
		Model:     "nomic-embed-text",
		APIKey:    localSecret,
		BaseURL:   "http://127.0.0.1:11434/v1",
		AllowHTTP: true,
		Tools:     true,
	}); err != nil {
		t.Fatalf("save custom:local-embed profile: %v", err)
	}

	w = semanticPost(b, `{"session":"`+b.session+`","action":"status"}`, nil)
	var st semanticStatus
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil {
		t.Fatalf("status failed: %d %s", w.Code, w.Body)
	}
	if len(st.CustomProfiles) != 2 || st.CustomProfiles[0].Slug != "" || st.CustomProfiles[1].Slug != "local-embed" {
		t.Fatalf("unexpected customProfiles: %+v", st.CustomProfiles)
	}
	if strings.Contains(w.Body.String(), localSecret) {
		t.Fatalf("API key leaked in semantic status: %s", w.Body)
	}

	// Before enabling: conceptual query "plant sugar" returns 0 keyword hits, mode:"keyword", 0 embed calls.
	lw := librarySearchPost(b, `{"session":"`+b.session+`","query":"plant sugar"}`, nil)
	var lresp librarySearchResponse
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil || lresp.Mode != "keyword" || len(lresp.Results) != 0 || lresp.FallbackNotice != "" {
		t.Fatalf("unexpected pre-semantic keyword search: %d %+v", lw.Code, lresp)
	}
	if embedCalls.Load() != 0 {
		t.Fatalf("disabled semantic search must make 0 embed calls, got %d", embedCalls.Load())
	}

	// 3. Configure semantic ON -> writes 0600 settings.json in 0700 dir, makes 0 network calls (no auto-index!).
	w = semanticPost(b, `{"session":"`+b.session+`","action":"configure","enabled":true,"customSlug":"local-embed","model":"nomic-embed-text"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || !st.Enabled || st.CustomSlug != "local-embed" || st.Model != "nomic-embed-text" || st.IndexedDocs != 0 {
		t.Fatalf("configure failed: %d %+v", w.Code, st)
	}
	if embedCalls.Load() != 0 {
		t.Fatalf("configure must NOT auto-index, got %d embed calls", embedCalls.Load())
	}
	dirInfo, err := os.Lstat(filepath.Join(home, ".config", semanticDirName))
	if err != nil || dirInfo.Mode() != os.ModeDir|0700 {
		t.Fatalf("expected 0700 semantic dir, got %v %v", dirInfo, err)
	}
	fileInfo, err := os.Lstat(filepath.Join(home, ".config", semanticDirName, semanticSettingsFile))
	if err != nil || fileInfo.Mode() != 0600 {
		t.Fatalf("expected 0600 settings.json, got %v %v", fileInfo, err)
	}

	// Search while enabled but index empty -> falls back cleanly with empty-index notice.
	lw = librarySearchPost(b, `{"session":"`+b.session+`","query":"Carnot"}`, nil)
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil || lresp.Mode != "keyword" || !strings.Contains(lresp.FallbackNotice, "empty") || len(lresp.Results) != 1 {
		t.Fatalf("expected empty-index keyword fallback, got %d %+v", lw.Code, lresp)
	}

	// 4. Rebuild index -> embeds 3 chunks across 2 valid docs (skipping cloud & trashed!), saves 0600 index.json.
	w = semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil {
		t.Fatalf("rebuild failed: %d %s", w.Code, w.Body)
	}
	if st.Building || st.IndexedDocs != 2 || st.IndexedChunks != 3 || st.LastIndexedAt == 0 || st.LastError != "" {
		t.Fatalf("unexpected status after rebuild: %+v", st)
	}
	if gotAuth, _ := lastAuth.Load().(string); gotAuth != "Bearer "+localSecret {
		t.Fatalf("expected Bearer auth header on custom profile, got %q", gotAuth)
	}
	if embedInputs.Load() != 3 {
		t.Fatalf("expected 3 chunks embedded on initial build, got %d", embedInputs.Load())
	}
	idxInfo, err := os.Lstat(filepath.Join(home, ".config", semanticDirName, semanticIndexFile))
	if err != nil || idxInfo.Mode() != 0600 {
		t.Fatalf("expected 0600 index.json, got %v %v", idxInfo, err)
	}

	// /health now reports semanticEnabled:true, semanticIndexedDocs:2.
	hw = httptest.NewRecorder()
	b.ServeHTTP(hw, hr)
	if hw.Code != 200 || json.Unmarshal(hw.Body.Bytes(), &health) != nil ||
		health["semanticEnabled"] != true || health["semanticIndexedDocs"] != float64(2) {
		t.Fatalf("unexpected post-build /health: %d %s", hw.Code, hw.Body)
	}

	// 5. Incremental rebuild with unchanged docs skips re-embedding (0 new inputs!).
	callsBefore := embedCalls.Load()
	w = semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	if w.Code != 200 || embedCalls.Load() != callsBefore {
		t.Fatalf("unchanged incremental rebuild should skip /embeddings calls: code=%d delta=%d", w.Code, embedCalls.Load()-callsBefore)
	}

	// 6. Hybrid search for "plant sugar" (0 keyword hits!) returns Botany/Photosynthesis p. 1 in mode:"hybrid".
	lw = librarySearchPost(b, `{"session":"`+b.session+`","query":"plant sugar"}`, nil)
	lresp = librarySearchResponse{}
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil {
		t.Fatalf("hybrid search failed: %d %s", lw.Code, lw.Body)
	}
	if lresp.Mode != "hybrid" || lresp.FallbackNotice != "" || len(lresp.Results) != 1 || lresp.Results[0].DocID != docB || lresp.Results[0].Page != 1 {
		t.Fatalf("unexpected hybrid search result: %+v", lresp)
	}

	// Explicit semantic:false forces 100% offline keyword search even while enabled.
	callsBefore = embedCalls.Load()
	lw = librarySearchPost(b, `{"session":"`+b.session+`","query":"plant sugar","semantic":false}`, nil)
	lresp = librarySearchResponse{}
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil || lresp.Mode != "keyword" || len(lresp.Results) != 0 || embedCalls.Load() != callsBefore {
		t.Fatalf("semantic:false should bypass embedding server: %d %+v delta=%d", lw.Code, lresp, embedCalls.Load()-callsBefore)
	}

	// 7. Graceful offline BM25 fallback when custom server is unreachable, redirects, or returns 500.
	for _, tc := range []struct {
		name string
		mode int32
	}{
		{"network-error", 1},
		{"redirect-refused", 2},
		{"server-500", 3},
	} {
		t.Run(tc.name, func(t *testing.T) {
			embedMode.Store(tc.mode)
			lw := librarySearchPost(b, `{"session":"`+b.session+`","query":"Carnot"}`, nil)
			var resp librarySearchResponse
			if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &resp) != nil {
				t.Fatalf("fallback search failed: %d %s", lw.Code, lw.Body)
			}
			if resp.Mode != "keyword" || resp.FallbackNotice != "Keyword search (local embedding server unavailable)" || len(resp.Results) != 1 || resp.Results[0].DocID != docA {
				t.Fatalf("unexpected fallback response: %+v", resp)
			}
			if strings.Contains(lw.Body.String(), localSecret) {
				t.Fatalf("secret leaked in fallback search response: %s", lw.Body)
			}
		})
	}

	// Failed rebuild on server 500 must return 503, NOT leak secret, preserve existing index, and set safe lastError.
	embedMode.Store(3)
	docNotebook(t, root, docB, botFolder, "Photosynthesis",
		"Chlorophyll pigments absorb sunlight to convert carbon dioxide into glucose and oxygen.")
	w = semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	if w.Code != 503 || strings.Contains(w.Body.String(), localSecret) {
		t.Fatalf("expected safe 503 on server error rebuild, got %d %s", w.Code, w.Body)
	}
	w = semanticPost(b, `{"session":"`+b.session+`","action":"status"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || st.IndexedDocs != 2 || st.IndexedChunks != 3 || st.LastError == "" || strings.Contains(st.LastError, localSecret) {
		t.Fatalf("prior index should be preserved with safe lastError: %+v", st)
	}

	// Restore server -> incremental rebuild only re-embeds the 1 modified docB chunk (NOT docA's 2 unchanged chunks!).
	embedMode.Store(0)
	inputsBefore := embedInputs.Load()
	w = semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || st.LastError != "" || embedInputs.Load()-inputsBefore != 1 {
		t.Fatalf("expected exactly 1 changed chunk re-embedded, code=%d delta=%d st=%+v", w.Code, embedInputs.Load()-inputsBefore, st)
	}

	// 8. Trashing docB immediately hides it from hybrid search even before next rebuild!
	docMetadata(t, root, docB, "trash", "Photosynthesis", "DocumentType")
	lw = librarySearchPost(b, `{"session":"`+b.session+`","query":"plant sugar"}`, nil)
	lresp = librarySearchResponse{}
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil || lresp.Mode != "hybrid" || len(lresp.Results) != 0 {
		t.Fatalf("trashed document leaked from stale semantic index: %+v", lresp)
	}

	// 9. Clear index removes index.json while preserving settings.json.
	w = semanticPost(b, `{"session":"`+b.session+`","action":"clear"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || st.IndexedDocs != 0 || st.IndexedChunks != 0 || st.LastIndexedAt != 0 || !st.Enabled {
		t.Fatalf("clear failed or mutated settings: %d %+v", w.Code, st)
	}
	if _, err := os.Lstat(filepath.Join(home, ".config", semanticDirName, semanticIndexFile)); !os.IsNotExist(err) {
		t.Fatalf("expected index.json removed after clear, err=%v", err)
	}
	if _, err := os.Lstat(filepath.Join(home, ".config", semanticDirName, semanticSettingsFile)); err != nil {
		t.Fatalf("expected settings.json preserved after clear, err=%v", err)
	}

	// 10. Demo mode must never advertise or run semantic search.
	demo := &bridge{demo: true, session: randomHex(16), semantic: sem}
	hrDemo := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	hrDemo.Header.Set("X-InkBot-Semantic", "1")
	hwDemo := httptest.NewRecorder()
	demo.ServeHTTP(hwDemo, hrDemo)
	var demoHealth map[string]any
	if hwDemo.Code != 200 || json.Unmarshal(hwDemo.Body.Bytes(), &demoHealth) != nil || demoHealth["semantic"] != nil {
		t.Fatalf("demo /health must omit semantic, got %d %s", hwDemo.Code, hwDemo.Body)
	}
	if w := semanticPost(demo, `{"session":"`+demo.session+`","action":"status"}`, nil); w.Code != 403 {
		t.Fatalf("demo /v1/semantic must return 403, got %d %s", w.Code, w.Body)
	}

	// 11. Strict HTTP guards on /v1/semantic.
	valid := `{"session":"` + b.session + `","action":"status"}`
	for _, tc := range []struct {
		name   string
		body   string
		mutate func(*http.Request)
		code   int
	}{
		{"get", valid, func(r *http.Request) { r.Method = http.MethodGet }, 405},
		{"no-header", valid, func(r *http.Request) { r.Header.Del("X-InkBot-Semantic") }, 403},
		{"origin", valid, func(r *http.Request) { r.Header.Set("Origin", "http://127.0.0.1") }, 403},
		{"cookie", valid, func(r *http.Request) { r.Header.Set("Cookie", "a=1") }, 403},
		{"bad-ct", valid, func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{"wrong-session", `{"session":"other","action":"status"}`, nil, 409},
		{"unknown-key", `{"session":"` + b.session + `","action":"status","foo":1}`, nil, 400},
	} {
		t.Run("guard-"+tc.name, func(t *testing.T) {
			if w := semanticPost(b, tc.body, tc.mutate); w.Code != tc.code {
				t.Fatalf("got %d (%s), want %d", w.Code, w.Body, tc.code)
			}
		})
	}
	b.updates = &updateManager{state: "installing"}
	if w := semanticPost(b, valid, nil); w.Code != 423 {
		t.Fatalf("expected 423 during update install, got %d %s", w.Code, w.Body)
	}

	if llmCalls.Load() != 0 {
		t.Fatalf("semantic search triggered %d unexpected chat LLM calls", llmCalls.Load())
	}
}

func TestSemanticAISearchDocumentsAndScope(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	docA := fixtureUUID(1)
	docB := fixtureUUID(2)
	docNotebook(t, root, docA, "", "Thermodynamics", "Carnot efficiency depends on reversible cycles.")
	docNotebook(t, root, docB, "", "Photosynthesis", "Chlorophyll pigments absorb sunlight to make glucose.")

	if err := saveProviderProfile("custom:local-embed", providerSettings{
		Model:     "nomic-embed-text",
		BaseURL:   "http://127.0.0.1:11434/v1",
		AllowHTTP: true,
		Tools:     true,
	}); err != nil {
		t.Fatal(err)
	}

	var down atomic.Bool
	sem := &semanticStore{
		transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
			if down.Load() {
				return nil, errors.New("offline")
			}
			var req struct {
				Input []string `json:"input"`
			}
			raw, _ := io.ReadAll(r.Body)
			_ = json.Unmarshal(raw, &req)
			type item struct {
				Index     int       `json:"index"`
				Embedding []float64 `json:"embedding"`
			}
			items := make([]item, len(req.Input))
			for i, txt := range req.Input {
				items[i] = item{Index: i, Embedding: mockTopicVector(txt)}
			}
			out, _ := json.Marshal(map[string]any{"data": items})
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(string(out)))}, nil
		}),
	}
	if _, issue := sem.configure(true, "local-embed", "nomic-embed-text"); issue != nil {
		t.Fatalf("configure: %+v", issue)
	}
	if _, issue := sem.rebuild(context.Background(), root, nil); issue != nil {
		t.Fatalf("rebuild: %+v", issue)
	}

	// 1. Wide library search (Library: true) fuses semantic matches, hides UUIDs, and credits sources.
	wide := documentTurn(t, root, documentRequest{ID: docA, Library: true}, 1)
	wide.semantic = sem
	out := docCall(t, wide, "search_documents", `{"query":"plant sugar"}`)[0].Text
	if !strings.Contains(out, `"mode":"hybrid"`) || !strings.Contains(out, "Photosynthesis") || strings.Contains(out, docB) {
		t.Fatalf("AI wide search_documents did not return safe hybrid match: %s", out)
	}
	if len(wide.sources()) == 0 || !strings.Contains(wide.sources()[0], "Photosynthesis") {
		t.Fatalf("AI hybrid search hit was not credited as source: %+v", wide.sources())
	}

	// 2. Scoped current-document search (Library: false) must NEVER leak docB from the semantic index.
	scoped := documentTurn(t, root, documentRequest{ID: docA, Library: false}, 1)
	scoped.semantic = sem
	outScoped := docCall(t, scoped, "search_documents", `{"query":"plant sugar"}`)[0].Text
	if !strings.Contains(outScoped, `"mode":"keyword"`) || strings.Contains(outScoped, "Photosynthesis") {
		t.Fatalf("scoped search_documents leaked library semantic match: %s", outScoped)
	}

	// 3. Offline embedding server during AI search_documents gracefully falls back to keyword BM25.
	down.Store(true)
	wideFallback := documentTurn(t, root, documentRequest{ID: docA, Library: true}, 1)
	wideFallback.semantic = sem
	outFallback := docCall(t, wideFallback, "search_documents", `{"query":"Carnot"}`)[0].Text
	if !strings.Contains(outFallback, `"mode":"keyword"`) || !strings.Contains(outFallback, "Thermodynamics") {
		t.Fatalf("AI search_documents offline fallback failed: %s", outFallback)
	}
}

func TestSemanticStorageSecurityAndPurge(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".config", semanticDirName)

	// Valid settings + index can be written and cleanly purged.
	if err := writeSemanticSettingsFile(semanticSettings{Enabled: false, CustomSlug: "", Model: ""}); err != nil {
		t.Fatalf("write settings: %v", err)
	}
	idx := &semanticIndex{
		CustomSlug: "local-embed", Model: "nomic-embed-text", Dim: 2, IndexedAt: 1735596000000, IndexedDocs: 1,
		Chunks: []semanticChunk{{DocID: fixtureUUID(1), Page: 1, Unit: "page", Chunk: 0, Hash: strings.Repeat("b", 64), Snippet: "ok", Vector: []float32{1, 0}}},
	}
	if err := writeSemanticIndexFile(idx); err != nil {
		t.Fatalf("write index: %v", err)
	}

	// Foreign file alongside settings/index must cause purgeSemantic to refuse deleting anything.
	foreign := filepath.Join(dir, "keep.txt")
	if err := os.WriteFile(foreign, []byte("precious"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := purgeSemantic(dir); err == nil {
		t.Fatalf("expected purgeSemantic to refuse directory with foreign file")
	}
	if _, err := os.Lstat(filepath.Join(dir, semanticSettingsFile)); err != nil {
		t.Fatalf("settings.json should remain intact after refused purge: %v", err)
	}
	_ = os.Remove(foreign)

	// Symlinked settings.json must be refused on read, write, and purge.
	target := filepath.Join(home, "outside.json")
	if err := os.WriteFile(target, []byte(`{"enabled":false,"customSlug":"","model":""}`+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	settingsPath := filepath.Join(dir, semanticSettingsFile)
	_ = os.Remove(settingsPath)
	if err := os.Symlink(target, settingsPath); err != nil {
		t.Fatal(err)
	}
	if _, _, err := readSemanticSettingsFile(); err == nil {
		t.Fatalf("expected symlinked settings.json rejected on read")
	}
	if err := writeSemanticSettingsFile(semanticSettings{}); err == nil {
		t.Fatalf("expected symlinked settings.json rejected on write")
	}
	if err := purgeSemantic(dir); err == nil {
		t.Fatalf("expected symlinked settings.json rejected on purge")
	}
	_ = os.Remove(settingsPath)
	if err := writeSemanticSettingsFile(semanticSettings{Enabled: false}); err != nil {
		t.Fatalf("recreate valid settings: %v", err)
	}

	// Hardlinked index.json must be refused on read, delete, and purge.
	indexPath := filepath.Join(dir, semanticIndexFile)
	hardlink := filepath.Join(home, "hardlink-index.json")
	if err := os.Link(indexPath, hardlink); err != nil {
		t.Fatal(err)
	}
	if _, err := readSemanticIndexFile(); err == nil {
		t.Fatalf("expected hardlinked index.json rejected on read")
	}
	if err := deleteSemanticIndexFile(); err == nil {
		t.Fatalf("expected hardlinked index.json rejected on delete")
	}
	if err := purgeSemantic(dir); err == nil {
		t.Fatalf("expected hardlinked index.json rejected on purge")
	}
	_ = os.Remove(hardlink)

	// Wrong directory permissions (0755) must be refused.
	if err := os.Chmod(dir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := purgeSemantic(dir); err == nil {
		t.Fatalf("expected 0755 semantic dir rejected on purge")
	}
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}

	// Clean valid directory purges completely.
	if err := purgeSemantic(dir); err != nil {
		t.Fatalf("clean purgeSemantic failed: %v", err)
	}
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatalf("expected semantic dir removed after purge, err=%v", err)
	}
}

func TestSemanticDefaultCustomAndConcurrency(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	docA := fixtureUUID(1)
	docNotebook(t, root, docA, "", "Physics", "Carnot efficiency depends on reversible cycles.")

	if err := saveProviderProfile("custom", providerSettings{
		Model:     "nomic-embed-text",
		BaseURL:   "http://100.64.0.2:8000/v1",
		AllowHTTP: true,
		Tools:     true,
	}); err != nil {
		t.Fatalf("save default custom: %v", err)
	}

	started := make(chan struct{})
	release := make(chan struct{})
	var sawDefaultURL atomic.Bool
	var gateOnce atomic.Bool

	sem := &semanticStore{
		transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
			if r.URL.String() == "http://100.64.0.2:8000/v1/embeddings" {
				sawDefaultURL.Store(true)
			}
			if gateOnce.CompareAndSwap(false, true) {
				close(started)
				<-release
			}
			var req struct {
				Input []string `json:"input"`
			}
			raw, _ := io.ReadAll(r.Body)
			_ = json.Unmarshal(raw, &req)
			type item struct {
				Index     int       `json:"index"`
				Embedding []float64 `json:"embedding"`
			}
			items := make([]item, len(req.Input))
			for i, txt := range req.Input {
				items[i] = item{Index: i, Embedding: mockTopicVector(txt)}
			}
			out, _ := json.Marshal(map[string]any{"data": items})
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(string(out)))}, nil
		}),
	}

	b := &bridge{session: randomHex(16), semantic: sem}
	defer b.close()

	// Configure using default customSlug:"" (inkbot-providers/custom.json).
	if w := semanticPost(b, `{"session":"`+b.session+`","action":"configure","enabled":true,"customSlug":"","model":"nomic-embed-text"}`, nil); w.Code != 200 {
		t.Fatalf("configure default custom failed: %d %s", w.Code, w.Body)
	}

	done := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		done <- semanticPost(b, `{"session":"`+b.session+`","action":"rebuild"}`, nil)
	}()
	<-started

	// While rebuild is in progress: status reports building:true, and mutating actions return 423 Locked.
	sw := semanticPost(b, `{"session":"`+b.session+`","action":"status"}`, nil)
	var st semanticStatus
	if sw.Code != 200 || json.Unmarshal(sw.Body.Bytes(), &st) != nil || !st.Building {
		t.Fatalf("expected building:true during rebuild, got %d %+v", sw.Code, st)
	}
	for _, body := range []string{
		`{"session":"` + b.session + `","action":"rebuild"}`,
		`{"session":"` + b.session + `","action":"clear"}`,
		`{"session":"` + b.session + `","action":"configure","enabled":false,"customSlug":"","model":""}`,
	} {
		if lw := semanticPost(b, body, nil); lw.Code != 423 {
			t.Fatalf("expected 423 Locked during rebuild for %s, got %d %s", body, lw.Code, lw.Body)
		}
	}

	close(release)
	rw := <-done
	if rw.Code != 200 || json.Unmarshal(rw.Body.Bytes(), &st) != nil || st.Building || st.IndexedDocs != 1 || !sawDefaultURL.Load() {
		t.Fatalf("default custom rebuild failed: code=%d st=%+v sawURL=%v", rw.Code, st, sawDefaultURL.Load())
	}

	// Changing model without rebuilding falls back cleanly rather than mixing incompatible vectors.
	if w := semanticPost(b, `{"session":"`+b.session+`","action":"configure","enabled":true,"customSlug":"","model":"bge-m3"}`, nil); w.Code != 200 {
		t.Fatalf("reconfigure model failed: %d %s", w.Code, w.Body)
	}
	lw := librarySearchPost(b, `{"session":"`+b.session+`","query":"Carnot"}`, nil)
	var lresp librarySearchResponse
	if lw.Code != 200 || json.Unmarshal(lw.Body.Bytes(), &lresp) != nil || lresp.Mode != "keyword" || !strings.Contains(lresp.FallbackNotice, "rebuild") {
		t.Fatalf("expected model-mismatch fallback notice, got %d %+v", lw.Code, lresp)
	}
}
