//go:build linux && integration

package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Exercise the real panel, loopback API and update controller, but never
// construct the production checker, downloader, system job or a chat client.
type panelFixture struct {
	checks, stages, cancels, discards, installs atomic.Int32
	started                                     chan struct{}
	installed                                   chan string
}

type panelCandidate struct {
	f       *panelFixture
	claimed atomic.Bool
}

func (c *panelCandidate) discard() {
	if !c.claimed.Swap(true) {
		c.f.discards.Add(1)
	}
}

func (c *panelCandidate) install(_ context.Context, provider string) error {
	if c.f.installs.Add(1) == 1 && !c.claimed.Swap(true) {
		c.f.installed <- provider
	}
	return nil
}

func (f *panelFixture) backend(demo bool) updateBackend {
	offer := releaseInfo{Version: "9.8.7", Notes: "<b>Synthetic release</b>", SHA256: strings.Repeat("a", 64), Bytes: 1 << 20}
	return updateBackend{
		now: func() time.Time { return time.Unix(1_800_000_000, 0) },
		result: func() string {
			if f.installs.Load() != 0 {
				return ""
			}
			return "rolled-back"
		},
		check: func(context.Context) (releaseInfo, error) {
			f.checks.Add(1)
			if demo {
				return releaseInfo{}, errors.New("PRIVATE_FIXTURE_ERROR")
			}
			return offer, nil
		},
		stage: func(ctx context.Context, rel releaseInfo) (updateCandidate, error) {
			if rel != offer {
				return nil, errors.New("unexpected release")
			}
			if f.stages.Add(1) == 1 {
				close(f.started)
				<-ctx.Done() // hold until the user actually cancels
				f.cancels.Add(1)
				return nil, ctx.Err()
			}
			return &panelCandidate{f: f}, nil
		},
	}
}

func TestUpdatePanel(t *testing.T) {
	for _, scenario := range []string{"live", "demo", "managed"} {
		t.Run(scenario, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			b := &bridge{session: randomHex(16), demo: scenario == "demo"}
			if !b.demo {
				b.completions = &completionsClient{profile: providerProfile{Provider: "custom"}}
			}
			f := &panelFixture{started: make(chan struct{}), installed: make(chan string, 1)}
			if scenario != "managed" {
				dir := t.TempDir()
				if err := os.Chmod(dir, 0700); err != nil {
					t.Fatal(err)
				}
				b.updates = newUpdateManager(dir, f.backend(b.demo))
				if b.updates == nil {
					t.Fatal("fixture settings unavailable")
				}
				defer b.updates.close()
			}
			// Bind before launching Qt; never attach to a running user's bridge.
			ln, err := net.Listen("tcp4", listenAddr)
			if err != nil {
				t.Fatal(err)
			}
			nonce := "fixture-" + randomHex(16)
			srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/fixture":
					// The QML test must handshake before opening the live panel.
					w.Header().Set("Cache-Control", "no-store")
					w.Header().Set("Content-Type", "application/json")
					writeJSON(w, http.StatusOK, map[string]any{
						"token": nonce, "scenario": scenario, "checks": f.checks.Load(),
						"stages": f.stages.Load(), "installs": f.installs.Load(),
					})
				case "/fixture/started":
					select {
					case <-f.started:
						w.WriteHeader(http.StatusNoContent)
					case <-r.Context().Done():
					}
				case "/health", "/v1/update":
					if scenario == "managed" && r.URL.Path == "/v1/update" {
						t.Error("managed installation requested an update action")
					}
					b.ServeHTTP(w, r)
				default:
					t.Error("unexpected request from update UI")
					w.WriteHeader(http.StatusNotFound)
				}
			})}
			go srv.Serve(ln)
			defer srv.Close()

			runner := os.Getenv("QMLTESTRUNNER")
			if runner == "" {
				runner = "qmltestrunner"
			}
			ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_update.qml", "-file-selector", nonce)
			cmd.Env = []string{"HOME=" + home, "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
			for _, name := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE"} {
				if value, ok := os.LookupEnv(name); ok {
					cmd.Env = append(cmd.Env, name+"="+value)
				}
			}
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("update UI: %v: %s", err, strings.ReplaceAll(string(out), b.session, "fixture"))
			}
			if scenario == "live" {
				select {
				case provider := <-f.installed:
					if provider != "custom" {
						t.Fatal("handoff changed provider")
					}
				case <-time.After(2 * time.Second):
					t.Fatal("explicit installation did not reach handoff")
				}
			}
			got := [5]int32{f.checks.Load(), f.stages.Load(), f.cancels.Load(), f.discards.Load(), f.installs.Load()}
			want := map[string][5]int32{"live": {2, 3, 1, 1, 1}, "demo": {1}, "managed": {}}
			if got != want[scenario] {
				t.Fatalf("check, stage, cancel, discard, install counts %v; expected %v", got, want[scenario])
			}
		})
	}
}
