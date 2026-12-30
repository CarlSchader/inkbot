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
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Real Qt + native loopback for named custom profiles, timeout_seconds,
// max_tokens, non-sending /models test probe, and delete_custom.
func TestCustomProfilesPanel(t *testing.T) {
	c, f := connectionFixture(t, "arm64", false)
	f.put("/proc/self/cgroup", []byte("0::/system.slice/inkbot.service\n"), 0600)
	var probeCalls atomic.Int32
	c.probeTransport = probeMockTransport(func(r *http.Request) (*http.Response, error) {
		probeCalls.Add(1)
		if r.Method != http.MethodGet || !strings.HasSuffix(r.URL.Path, "/models") {
			t.Errorf("unexpected non-GET or non-/models probe: %s %s", r.Method, r.URL.String())
			return nil, errors.New("bad probe")
		}
		if r.Header.Get("Authorization") == "Bearer bad-key" {
			return &http.Response{
				StatusCode: 401,
				Header:     http.Header{"Content-Type": {"application/json"}},
				Body:       io.NopCloser(strings.NewReader(`{"error":"bad key"}`)),
			}, nil
		}
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(`{"data":[{"id":"qwen3-32b"},{"id":"llama3"}]}`)),
		}, nil
	})
	active, closeActive := c.install.handler(c.current)
	active.(*connectionSwitch).probeTransport = c.probeTransport
	defer closeActive()

	ln, err := net.Listen("tcp4", listenAddr)
	updateMust(t, err)
	nonce := "custom-" + randomHex(16)
	server := http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{"token": nonce, "probes": probeCalls.Load()})
			return
		case "/health", "/v1/connections":
			active.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected chat or settings request: %s", r.URL.Path)
			http.Error(w, "unexpected request", http.StatusForbidden)
		}
	})}
	go server.Serve(ln)
	defer server.Close()

	runner := os.Getenv("QMLTESTRUNNER")
	if runner == "" {
		runner = "qmltestrunner"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_custom_profiles.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("custom profiles UI: %v: %s", err, out)
	}
	if probeCalls.Load() < 1 || len(f.actions) != 0 {
		t.Fatalf("expected >=1 /models probe and 0 service actions, got probes=%d actions=%d", probeCalls.Load(), len(f.actions))
	}
}
