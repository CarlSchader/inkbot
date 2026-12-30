//go:build linux && integration

package main

import (
	"context"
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

// Real Qt panel + native loopback draft queue. Verifies offline failure ->
// Save draft -> reload -> Load into composer (zero auto-send) -> explicit Send.
func TestDraftsPanel(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	draftDir := filepath.Join(home, ".config", draftsDirName)
	if err := os.MkdirAll(draftDir, 0700); err != nil {
		t.Fatal(err)
	}

	var online atomic.Bool
	var chatCalls atomic.Int32
	b := &bridge{
		session: randomHex(16),
		completions: &completionsClient{
			profile: providerProfile{Provider: "custom", Model: "qwen3-32b", Endpoint: "http://127.0.0.1:11434/v1/chat/completions"},
			http: &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
				chatCalls.Add(1)
				if !online.Load() {
					return nil, errors.New("offline")
				}
				return &http.Response{
					StatusCode: 200,
					Header:     http.Header{"Content-Type": {"application/json"}},
					Body:       io.NopCloser(strings.NewReader(`{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Draft sent after review."}}]}`)),
				}, nil
			})},
		},
	}
	b.drafts = newDraftStore(draftDir, b)
	if b.drafts == nil {
		t.Fatal("draft store unavailable")
	}
	defer b.drafts.close()

	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "drafts-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{"token": nonce, "id": panelBookA, "chats": chatCalls.Load()})
			return
		case "/fixture/offline":
			online.Store(false)
			w.WriteHeader(http.StatusNoContent)
			return
		case "/fixture/online":
			online.Store(true)
			w.WriteHeader(http.StatusNoContent)
			return
		case "/health", "/v1/drafts", "/v1/chat", "/v1/chat/cancel":
			b.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected route in drafts fixture: %s", r.URL.Path)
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
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_drafts.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("drafts UI: %v: %s", err, out)
	}
	entries, err := os.ReadDir(draftDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), draftsPending) {
			t.Fatalf("leftover pending draft file: %s", e.Name())
		}
		if st, err := e.Info(); err != nil || !privateProfileFile(st) {
			t.Fatalf("unsafe draft file permissions: %s", e.Name())
		}
	}
}
