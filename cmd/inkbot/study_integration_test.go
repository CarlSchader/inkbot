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

// Real Qt panel + native loopback Study mode. Verifies Saved text permission
// enforcement, card generation, navigation, and explicit Clear deck.
func TestStudyPanel(t *testing.T) {
	root := selectedNotebook(t)
	docID := fixtureUUID(1)
	page1 := fixtureUUID(10000)
	page2 := fixtureUUID(10001)
	name := docID + "/" + page1 + ".rm"
	raw, err := os.ReadFile(filepath.Join(root, name))
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, name, v6Join(raw, v6Text(v6Item(16, 0, 0, 0, "Photosynthesis converts light into chemical energy."))))

	var calls atomic.Int32
	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		body, _ := io.ReadAll(r.Body)
		wire := string(body)
		for _, forbidden := range []string{`"tools"`, `search_web`, `search_documents`, pagePrefix} {
			if strings.Contains(wire, forbidden) {
				t.Errorf("study request leaked forbidden field %q", forbidden)
			}
		}
		resp := `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{\"cards\":[{\"front\":\"What does photosynthesis convert?\",\"back\":\"Light into chemical energy.\"},{\"front\":\"What is the input energy?\",\"back\":\"Light energy.\"},{\"front\":\"What is the stored energy?\",\"back\":\"Chemical energy.\"}]}"}}]}`
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(resp)),
		}, nil
	})
	studyDir := filepath.Join(t.TempDir(), studyDirName)
	if err := os.Mkdir(studyDir, 0700); err != nil {
		t.Fatal(err)
	}
	b.study = newStudyStore(studyDir, b)
	if b.study == nil {
		t.Fatal("study store unavailable")
	}
	defer b.study.close()
	threadBridge(t, actionHome(t), b)
	defer b.history.close()

	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "study-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{
				"token": nonce,
				"id":    docID,
				"pages": []string{page1, page2},
				"calls": calls.Load(),
			})
			return
		case "/health", "/v1/study", "/v1/document-access", "/v1/history":
			b.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected route in study fixture: %s", r.URL.Path)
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
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_study.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("study UI: %v: %s", err, out)
	}
	entries, err := os.ReadDir(studyDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), studyPending) {
			t.Fatalf("leftover pending study file: %s", e.Name())
		}
		if st, err := e.Info(); err != nil || !privateProfileFile(st) {
			t.Fatalf("unsafe study file permissions: %s", e.Name())
		}
	}
}
