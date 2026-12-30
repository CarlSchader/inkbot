//go:build linux && integration

package main

import (
	"context"
	"net"
	"net/http"
	"os"
	"os/exec"
	"sync/atomic"
	"testing"
	"time"
)

// Real Qt and native loopback, disposable credentials and intercepted systemd.
// A chat cannot reach even a test provider through this listener.
func TestConnectionsPanel(t *testing.T) {
	for _, kind := range []string{"standalone", "vellum"} {
		t.Run(kind, func(t *testing.T) {
			c, f := connectionFixture(t, "arm64", kind == "vellum")
			connectionPlan(t, "synthetic-generation")
			grant := settingsFile("chatgpt")
			f.put("/proc/self/cgroup", []byte("0::/system.slice/inkbot.service\n"), 0600)
			active, closeActive := c.install.handler(c.current)
			defer closeActive()
			ln, err := net.Listen("tcp4", listenAddr)
			updateMust(t, err)
			nonce := "connections-" + randomHex(16)
			var calls atomic.Int32
			server := http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/fixture":
					w.Header().Set("Cache-Control", "no-store")
					writeJSON(w, 200, map[string]string{"token": nonce})
					return
				case "/health":
				case "/v1/connections":
					calls.Add(1)
				default:
					t.Error("unexpected chat or settings request")
					http.Error(w, "unexpected request", http.StatusForbidden)
					return
				}
				active.ServeHTTP(w, r)
			})}
			go server.Serve(ln)
			defer server.Close()
			runner := os.Getenv("QMLTESTRUNNER")
			if runner == "" {
				runner = "qmltestrunner"
			}
			ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_connections.qml", "-file-selector", nonce)
			home := actionHome(t)
			cmd.Env = []string{"HOME=" + home, "TMPDIR=" + home, "XDG_RUNTIME_DIR=" + home, "LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
			for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
				if value, ok := os.LookupEnv(key); ok {
					cmd.Env = append(cmd.Env, key+"="+value)
				}
			}
			if output, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("connection UI: %v: %s", err, output)
			}
			profile, err := loadProviderProfile("openai")
			if err != nil || profile.Model != "gpt-5" || profile.APIKey != "qW5" || profile.Tools || calls.Load() != 9 || c.install.mode("demo") == nil || len(f.actions) != 0 || !os.SameFile(grant, settingsFile("chatgpt")) {
				t.Fatal("unexpected saved profile, request count or service state")
			}
		})
	}
}
