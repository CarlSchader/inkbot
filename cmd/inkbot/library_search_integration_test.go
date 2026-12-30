//go:build linux && integration

package main

import (
	"context"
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

// Real Qt panel + native loopback local library search. Verifies ranked BM25
// and quoted phrase results, zero LLM calls, insert-into-draft without
// auto-send, and independence from AI Sharing -> Document access -> Search library.
func TestLibrarySearchPanel(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	folderID := fixtureUUID(10)
	docA := fixtureUUID(1)
	docB := fixtureUUID(2)
	docC := fixtureUUID(3)

	docMetadata(t, root, folderID, "", "Physics", "CollectionType")
	docNotebook(t, root, docA, folderID, "Thermodynamics",
		"Introduction to entropy and heat engines.",
		"Carnot efficiency depends on absolute temperature and reversible cycles.")
	docNotebook(t, root, docB, "", "Quantum Notes",
		"Wave function collapse and quantum entanglement in entangled pairs.",
		"Reversible unitary evolution preserves probability amplitude.")
	docNotebook(t, root, docC, "", "Carnot Efficiency", "Brief sketch summary.")

	var chatCalls atomic.Int32
	b := &bridge{
		session: randomHex(16),
		completions: &completionsClient{
			profile: providerProfile{Provider: "custom", Model: "qwen3-32b", Endpoint: "http://127.0.0.1:11434/v1/chat/completions", Tools: true},
			http: &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
				chatCalls.Add(1)
				return &http.Response{
					StatusCode: 200,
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
	nonce := "libsearch-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{
				"token": nonce,
				"id":    docA,
				"docA":  docA,
				"docB":  docB,
				"docC":  docC,
				"chats": chatCalls.Load(),
			})
			return
		case "/health", "/v1/library-search", "/v1/document-access", "/v1/chat", "/v1/chat/cancel":
			b.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected route in library-search fixture: %s", r.URL.Path)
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
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_library_search.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("library-search UI: %v: %s", err, out)
	}
	if chatCalls.Load() != 0 {
		t.Fatalf("local library search or draft insertion triggered %d LLM calls", chatCalls.Load())
	}
}
