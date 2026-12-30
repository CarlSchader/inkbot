//go:build linux && integration

package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func fixtureTopicVector(text string) []float64 {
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

// Real Qt panel + native loopback opt-in local semantic search. Verifies OFF
// by default, custom-server-only settings (no auto-index on save), explicit
// Build index, hybrid BM25 + semantic RRF recall, graceful offline BM25
// fallback when the local embedding server is unreachable, Clear index, zero
// LLM chat calls, and explicit-Send draft insertion.
func TestSemanticSearchPanel(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	physFolder := fixtureUUID(20)
	botFolder := fixtureUUID(21)
	docA := fixtureUUID(1)
	docB := fixtureUUID(2)

	docMetadata(t, root, physFolder, "", "Physics", "CollectionType")
	docMetadata(t, root, botFolder, "", "Botany", "CollectionType")
	docNotebook(t, root, docA, physFolder, "Thermodynamics",
		"Introduction to entropy and thermal energy flow.",
		"Carnot efficiency depends on absolute temperature and reversible cycles.")
	docNotebook(t, root, docB, botFolder, "Photosynthesis",
		"Chlorophyll pigments absorb sunlight to convert carbon dioxide into glucose.")

	if err := saveProviderProfile("custom:local-embed", providerSettings{
		Model:     "nomic-embed-text",
		BaseURL:   "http://127.0.0.1:11434/v1",
		AllowHTTP: true,
		Tools:     true,
	}); err != nil {
		t.Fatalf("save custom:local-embed profile: %v", err)
	}

	var chatCalls atomic.Int32
	var embedCalls atomic.Int32
	var embedDown atomic.Bool

	sem := &semanticStore{
		transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
			embedCalls.Add(1)
			if r.Method != http.MethodPost || r.URL.String() != "http://127.0.0.1:11434/v1/embeddings" {
				t.Errorf("unexpected embedding request: %s %s", r.Method, r.URL.String())
				return &http.Response{StatusCode: http.StatusNotFound, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("{}"))}, nil
			}
			if embedDown.Load() {
				return nil, errors.New("mock local embedding server offline")
			}
			var req struct {
				Model string   `json:"model"`
				Input []string `json:"input"`
			}
			raw, err := io.ReadAll(r.Body)
			if err != nil || json.Unmarshal(raw, &req) != nil || req.Model != "nomic-embed-text" || len(req.Input) == 0 {
				return &http.Response{StatusCode: http.StatusBadRequest, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("{}"))}, nil
			}
			type embItem struct {
				Index     int       `json:"index"`
				Embedding []float64 `json:"embedding"`
			}
			items := make([]embItem, len(req.Input))
			for i, txt := range req.Input {
				items[i] = embItem{Index: i, Embedding: fixtureTopicVector(txt)}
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
			profile: providerProfile{Provider: "custom", CustomName: "local-embed", Model: "nomic-embed-text", Endpoint: "http://127.0.0.1:11434/v1/chat/completions", Tools: true},
			http: &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
				chatCalls.Add(1)
				return &http.Response{
					StatusCode: http.StatusOK,
					Header:     http.Header{"Content-Type": {"application/json"}},
					Body:       io.NopCloser(strings.NewReader(`{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Unexpected chat call."}}]}`)),
				}, nil
			})},
		},
	}
	defer b.close()

	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "semantic-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{
				"token":      nonce,
				"id":         docA,
				"docA":       docA,
				"docB":       docB,
				"customSlug": "local-embed",
				"embedModel": "nomic-embed-text",
				"chats":      chatCalls.Load(),
				"embedCalls": embedCalls.Load(),
				"embedDown":  embedDown.Load(),
			})
			return
		case "/fixture/embed-down":
			w.Header().Set("Cache-Control", "no-store")
			embedDown.Store(true)
			writeJSON(w, http.StatusOK, map[string]any{"embedDown": true})
			return
		case "/fixture/embed-up":
			w.Header().Set("Cache-Control", "no-store")
			embedDown.Store(false)
			writeJSON(w, http.StatusOK, map[string]any{"embedDown": false})
			return
		case "/health", "/v1/library-search", "/v1/semantic", "/v1/document-access", "/v1/chat", "/v1/chat/cancel":
			b.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected route in semantic-search fixture: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	})}
	go srv.Serve(ln)
	defer srv.Close()

	runner := os.Getenv("QMLTESTRUNNER")
	if runner == "" {
		runner = "qmltestrunner"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_semantic_search.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("semantic-search UI: %v: %s", err, out)
	}
	if chatCalls.Load() != 0 {
		t.Fatalf("semantic search or draft insertion triggered %d LLM calls", chatCalls.Load())
	}
}
