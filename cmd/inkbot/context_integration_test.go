//go:build linux && integration

package main

import (
	"bytes"
	"context"
	"encoding/base64"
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

// The real Qt panel and Go bridge share only their production loopback API.
// A nonce gates the fixture before any question can be submitted; the model
// and saved files are synthetic. No request can leave the test transport.
func TestContextPanel(t *testing.T) {
	for _, web := range []string{"pending", "legacy", "on", "off"} {
		t.Run(web, func(t *testing.T) { testContextPanel(t, web) })
	}
}

func testContextPanel(t *testing.T, web string) {
	root := selectedNotebook(t)
	id := fixtureUUID(1)
	name := id + "/" + fixtureUUID(10000) + ".rm"
	raw, err := os.ReadFile(filepath.Join(root, name))
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, name, v6Join(raw, v6Text(v6Item(16, 0, 0, 0, "**SAVED** <i>東京</i>"))))
	var calls, chats, previews, discards atomic.Int32
	questionPNG := make(chan string, 1)
	started, release := make(chan struct{}), make(chan struct{})
	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		data, err := io.ReadAll(r.Body)
		if err != nil || r.Header.Get("Authorization") != "" || historyLeak.Match(data) || threadWireLeak.Match(data) {
			t.Error("local fields exposed")
			return nil, errors.New("invalid payload")
		}
		wire := string(data)
		for _, forbidden := range []string{"PRIVATE", "OLD_PAIR", "Book", "Current notebook location", `"tools"`, `"ticket"`, "stamp", "viewport", "pageAspect", "webSearch", "webEngine", "search_web"} {
			if strings.Contains(wire, forbidden) {
				t.Error("widened review grant or leaked history")
			}
		}
		switch calls.Add(1) {
		case 1:
			if !strings.Contains(wire, "TEXT_Q") || !strings.Contains(wire, "**SAVED**") || !strings.Contains(wire, "other page") || strings.Count(wire, pagePrefix) != 1 {
				t.Error("incomplete whole review or unexpected attachment")
			}
			_, rest, _ := strings.Cut(wire, pagePrefix)
			image, _, _ := strings.Cut(rest, `"`)
			questionPNG <- image
			return actionReply("TEXT_REPLY"), nil
		case 2:
			if !strings.Contains(wire, "BOX_Q") || strings.Count(wire, pagePrefix) != 1 || strings.Contains(wire, "SAVED") ||
				strings.Contains(wire, "other page") || strings.Contains(wire, "TEXT_") {
				t.Error("wrong saved crop or replay")
			}
			close(started)
			select {
			case <-release:
				return actionReply("BOX_REPLY"), nil
			case <-r.Context().Done():
				return nil, r.Context().Err()
			}
		}
		t.Error("unapproved provider call")
		return nil, errors.New("extra call")
	})
	b.completions.profile.APIKey = "" // the custom fixture must also work without a key
	switch web {
	case "legacy":
		path, err := settingPath(webSettingsDir, true)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(webLegacyOn+"\n"), 0600); err != nil {
			t.Fatal(err)
		}
	case "on":
		enableTestWeb(t, b)
	case "off":
		webChange(t, b, false, 200)
	}
	threadBridge(t, actionHome(t), b)
	defer b.history.close()
	revision := loadThread(t, b, id).Revision
	for range 9 {
		revision = threadCall(t, b, id, "append", revision, threadPair("OLD_PAIR")).Revision
	}
	checkLayoutPost(t, b, `{"dock":"bottom","side":0,"bottom":0}`, 200)
	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "context-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, 200, map[string]any{"token": nonce, "id": id, "pages": []string{fixtureUUID(10000), fixtureUUID(10001)},
				"chats": chats.Load(), "web": web})
			return
		case "/fixture/started":
			select {
			case <-started:
				w.WriteHeader(204)
			case <-r.Context().Done():
			}
			return
		case "/fixture/release":
			close(release)
			w.WriteHeader(204)
			return
		case "/v1/chat":
			if len(r.Header.Values("X-InkBot-Web-Status")) != 0 {
				t.Error("review negotiated Web")
			}
			chats.Add(1)
		case reviewPath:
			previews.Add(1)
		case "/v1/document-discard":
			discards.Add(1)
		case "/health", "/v1/history":
			if h := r.Header.Values("X-InkBot-Web"); r.URL.Path == "/health" && (len(h) != 1 || h[0] != "2") {
				t.Error("missing named Web preference negotiation")
			}
		default:
			t.Error("unexpected local operation")
			w.WriteHeader(404)
			return
		}
		b.ServeHTTP(w, r)
	})}
	go srv.Serve(ln)
	defer srv.Close()
	runner := os.Getenv("QMLTESTRUNNER")
	if runner == "" {
		runner = "qmltestrunner"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_context.qml", "-file-selector", nonce)
	home := actionHome(t)
	cmd.Env = []string{"HOME=" + home, "TMPDIR=" + home, "XDG_RUNTIME_DIR=" + home,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP", "QT_FATAL_WARNINGS"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("context UI: %v: %s", err, strings.ReplaceAll(string(out), b.session, "fixture"))
	}
	if calls.Load() != 2 || chats.Load() != 2 || previews.Load() != 5 || discards.Load() != 2 {
		t.Fatalf("unexpected counts: provider %d chat %d preview %d discard %d", calls.Load(), chats.Load(), previews.Load(), discards.Load())
	}
	data, err := readSetting(webSettingsDir)
	switch web {
	case "pending":
		if !errors.Is(err, errProfileMissing) {
			t.Fatalf("review created Web settings: %v", err)
		}
	case "legacy":
		if err != nil || string(data) != webLegacyOn+"\n" {
			t.Fatal("review modified legacy Web settings")
		}
	case "on":
		if err != nil || string(data) != webSettingOn {
			t.Fatal("review modified Exa Web settings")
		}
	case "off":
		if err != nil || string(data) != webSettingOff+"\n" {
			t.Fatal("review modified Web opt-out")
		}
	}
	path := threadPath(b, id)
	saved, err := os.ReadFile(path)
	if err != nil || bytes.Contains(saved, []byte("SAVED")) || bytes.Contains(saved, []byte("other page")) || bytes.Contains(saved, []byte("ticket")) || bytes.Contains(saved, []byte("image/png")) {
		t.Fatal("raw context in history")
	}
	collection, err := decodeCollection(filepath.Base(path), saved, 0)
	if err != nil || len(collection.Threads) != 1 || len(collection.activeMessages()) != 22 || collection.activeMessages()[0].Text != "OLD_PAIR" {
		t.Fatal("review replaced the active conversation")
	}
	drawing := collection.activeMessages()[18].Ink
	if drawing == nil || drawing.Width != 1440 || drawing.Height != 720 || collection.activeMessages()[20].Ink != nil {
		t.Fatal("lost expanded drawing or replayed the saved image")
	}
	image, err := drawing.pngBytes()
	if err != nil || base64.StdEncoding.EncodeToString(image) != <-questionPNG {
		t.Fatal("approved sketch differed from the only transmitted image")
	}
	pages := collection.Threads[0].Pages
	if len(pages) != 2 || pages[0].Number != 2 || pages[1].Number != 1 || pages[1].Key != historyPageKey(filepath.Base(path), fixtureUUID(10000)) {
		t.Fatal("wrong submitted-page provenance")
	}
}
