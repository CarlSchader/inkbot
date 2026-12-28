//go:build linux && integration

package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image/png"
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

// The selected stroke runs horizontally through the middle. A taller stroke
// is on the very same visible page, but outside the user's loop.
func actionCropOK(content json.RawMessage) bool {
	var parts []struct {
		Image struct{ URL string } `json:"image_url"`
	}
	if json.Unmarshal(content, &parts) != nil || len(parts) != 2 {
		return false
	}
	data, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(parts[1].Image.URL, pagePrefix))
	if err != nil {
		return false
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return false
	}
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	left, right := false, false
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			if r, _, _, _ := img.At(x, y).RGBA(); r < 0x8000 {
				if y < h*2/5 || y > h*3/5 {
					return false
				}
				left, right = left || x < w/3, right || x > w*2/3
			}
		}
	}
	return left && right
}

// Exercise the custom provider's JSON tool call and SSE follow-up paths.
func actionCall(name, args string) *http.Response {
	return testPlanResponse(200, fmt.Sprintf(`{"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[{"type":"function","id":"probe","function":{"name":%q,"arguments":%q}}]}}]}`, name, args))
}

func actionReply(text string) *http.Response {
	chunk := fmt.Sprintf(`{"choices":[{"delta":{"content":%q}}]}`, text)
	return testPlanResponse(200, responsesData(chunk)+completionStop+completionDone)
}

func TestActionsPanel(t *testing.T) {
	t.Run("selection", func(t *testing.T) { testSelectionPanel(t, false) })
	t.Run("dock", func(t *testing.T) { testSelectionPanel(t, true) })
	t.Run("web", testWebPanel)
	t.Run("access", testAccessPanel)
}

func testSelectionPanel(t *testing.T, bottom bool) {
	dir := threadDir(t) // private HOME shared only by these test bridges
	pages := []string{fixtureUUID(2), fixtureUUID(3)}
	phase, dx := "selection", float32(0)
	if bottom {
		// Set both sizes in a different document and session. On restart
		// circle ink at the far right, normally covered by the side panel.
		demo := threadBridge(t, dir, &bridge{demo: true})
		defer demo.history.close()
		if runActionsPanel(t, demo, "setBottom", fixtureUUID(4), pages) != 0 {
			t.Fatal("changing layout sent a question")
		}
		phase, dx = "selectionBottom", 800
	}
	var calls atomic.Int32
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		data, err := io.ReadAll(r.Body)
		var request struct {
			Stream   bool
			Messages []struct {
				Role    string
				Content json.RawMessage
			}
		}
		if err != nil || json.Unmarshal(data, &request) != nil || !request.Stream || historyLeak.Match(data) ||
			bytes.Contains(data, []byte("sourcePages")) || !bytes.Contains(data, []byte("EDITED_ACTION")) {
			t.Error("expected edited prompt without local identifiers or citation metadata")
			return testPlanResponse(400, ""), nil
		}
		m, wire := request.Messages, string(data)
		images := strings.Count(wire, pagePrefix)
		switch calls.Add(1) {
		case 1:
			if len(m) != 2 || images != 0 || !strings.Contains(wire, "read_document") || strings.Contains(wire, "search_documents") {
				t.Error("expected a scoped read tool and no unsolicited attachment")
			}
			return actionCall("read_document", savedRead), nil
		case 2:
			if len(m) != 5 || m[3].Role != "tool" || m[4].Role != "user" || images != 1 || !actionCropOK(m[4].Content) {
				t.Error("tool response did not contain only the selected handwriting")
			}
		case 3:
			// Ordinary document tools are back on, but not the selected image.
			if len(m) != 4 || string(m[2].Content) != `"Selected stroke"` || !bytes.Contains(m[3].Content, []byte("FOLLOW_UP")) ||
				images != 0 || !strings.Contains(wire, "search_documents") || strings.Contains(wire, "Stencil · page") {
				t.Error("follow-up lost the conversation or reused the crop, scope or citation")
			}
		default:
			t.Error("unexpected model call")
		}
		return actionReply("Selected stroke"), nil
	})
	b.completions.profile.Tools = true
	threadBridge(t, dir, b)
	defer b.history.close()
	root, id := b.libraryRoot(), fixtureUUID(1)
	docMetadata(t, root, id, "", "Stencil", "DocumentType")
	docWrite(t, root, id+".content", []byte(fmt.Sprintf(`{"fileType":"notebook","pages":[%q,%q]}`, pages[0], pages[1])))
	docWrite(t, root, id+"/"+pages[1]+".rm", v6Join([]byte(sceneHeader),
		v6Block(13, 1, v6Sub(1, v6ID(1, 2), v6ID(2, -11)), v6Sub(5, v6Word(1404), v6Word(1872))),
		v6Node(-1, 1), v6Group(-1, -11, -13, 1),
		v6Line(2, -11, 80, 15, 0, dx-552, 280, dx-302, 280),  // view x=dx+150..400
		v6Line(2, -11, 81, 15, 0, dx-182, 180, dx-182, 380))) // view x=dx+520

	chats := runActionsPanel(t, b, phase, id, pages)
	saved := loadThread(t, b, id).Messages
	if chats != 2 || calls.Load() != 3 || len(saved) != 4 || saved[0].Ink != nil || saved[1].Text != "Selected stroke" {
		t.Fatal("expected two explicit submissions, one tool follow-up and text-only history")
	}
}

func actionHome(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	if err := os.Chmod(home, 0700); err != nil {
		t.Fatal(err)
	}
	return home
}

// No saved library or credentials. A legacy opt-in and a fresh install both
// require explicit Exa choice without touching history; explicit Off persists.
func testWebPanel(t *testing.T) {
	id := fixtureUUID(30)
	var calls, searches atomic.Int32
	model := func(r *http.Request) (*http.Response, error) {
		data, err := io.ReadAll(r.Body)
		wire := string(data)
		n := calls.Add(1)
		if err != nil || r.Header.Get("Authorization") != "" || historyLeak.Match(data) || strings.Contains(wire, `"name":"read_document"`) ||
			strings.Contains(wire, `"name":"search_web"`) != (n == 3 || n == 4) ||
			!strings.Contains(wire, "OLD_HISTORY") ||
			strings.Contains(wire, "WEB_REQUEST") != (n >= 3) ||
			strings.Contains(wire, "CANOPY_RESULT") != (n == 4) || strings.Contains(wire, "forest canopy") != (n == 4) ||
			strings.Contains(wire, "canopy.example.org") != (n == 4) || strings.Contains(wire, "2026-01-02") != (n == 4) {
			t.Errorf("call %d: unexpected tools, missing context or replayed search data", n)
		}
		switch n {
		case 1:
			if !strings.Contains(wire, "LEGACY_OFF") {
				t.Error("missing first question after declining legacy web")
			}
		case 2:
			if !strings.Contains(wire, "KEPT_OFF") {
				t.Error("expected persisted opt-out after restart")
			}
		case 3:
			return actionCall("search_web", `{"query":"forest canopy"}`), nil
		case 5:
			if !strings.Contains(wire, "AFTER_TOGGLE") {
				t.Error("missing follow-up after turning web search off")
			}
		case 6:
			if !strings.Contains(wire, "NEW_BRIDGE") {
				t.Error("expected a new session after restart")
			}
		}
		return actionReply("Forest answer"), nil
	}
	newWebBridge := func(dir string) *bridge {
		b := streamBridge(t, "custom", model)
		b.completions.profile.Tools = true
		b.search = func(_ context.Context, query, startDate string) ([]webResult, error) {
			if searches.Add(1) != 1 || calls.Load() != 3 || query != "forest canopy" || startDate != "" {
				t.Error("unexpected search or extra context in query")
			}
			return []webResult{{Title: "Leaves", URL: "https://canopy.example.org/", Snippet: "CANOPY_RESULT", PublishedDate: "2026-01-02"}}, nil
		}
		return threadBridge(t, dir, b)
	}
	seedHome := func() string {
		dir := threadDir(t)
		b := newWebBridge(dir)
		rev := loadThread(t, b, id).Revision
		threadCall(t, b, id, "append", rev, threadPair("OLD_HISTORY"))
		b.history.close()
		return dir
	}

	dir := seedHome()
	path, err := settingPath(webSettingsDir, true)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(webLegacyOn+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, step := range []struct {
		phase         string
		chats, length int
	}{
		{"decline", 1, 4},
		{"keptOff", 1, 6},
		{"on", 2, 6},
		{"off", 1, 8},
	} {
		if step.phase == "on" {
			dir = seedHome() // fresh install, no persisted Web preference
		}
		b := newWebBridge(dir)
		chats := runActionsPanel(t, b, step.phase, id, nil)
		if int(chats) != step.chats {
			t.Fatalf("unexpected number of prompts with web %s: %d", step.phase, chats)
		}
		if data, err := readSetting(webSettingsDir); err != nil || string(data) != webSettingOff+"\n" {
			t.Fatalf("unexpected persisted Web preference after %s: %v", step.phase, err)
		}
		saved, err := os.ReadFile(threadPath(b, id))
		if err != nil || bytes.Contains(saved, []byte("CANOPY_RESULT")) || bytes.Contains(saved, []byte("canopy.example.org")) ||
			bytes.Contains(saved, []byte("forest canopy")) || bytes.Contains(saved, []byte("2026-01-02")) {
			t.Fatalf("raw search data entered history in %s", step.phase)
		}
		if msgs := loadThread(t, b, id).Messages; len(msgs) != step.length || msgs[0].Text != "OLD_HISTORY" {
			t.Fatalf("unexpected history length after %s: %d", step.phase, len(msgs))
		}
		b.history.close()
	}
	if calls.Load() != 6 || searches.Load() != 1 {
		t.Fatal("expected one authorized search across five questions")
	}
}

// Each phase starts a fresh Qt process and bridge with the same private HOME.
// A real document search distinguishes a library grant from current-file-only:
// both advertise search_documents, but only one can find the other notebook.
func testAccessPanel(t *testing.T) {
	home := actionHome(t)
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	for _, id := range []string{fixtureUUID(10), fixtureUUID(11)} {
		docNotebook(t, root, id, "", "Stencil", "", "Current")
	}
	docNotebook(t, root, fixtureUUID(12), "", "Forest", "Acorn OTHER_NOTE")
	pages := []string{fixtureUUID(10000), fixtureUUID(10001)} // docNotebook page keys
	const active, next = "vendor/long-running-model-id:free", "openrouter/auto"
	save := func(model string) {
		t.Helper()
		if err := saveProviderProfile("openrouter", providerSettings{Model: model, APIKey: "PRIVATE_CREDENTIAL", Tools: true}); err != nil {
			t.Fatal(err)
		}
	}
	save(active)
	for _, step := range []struct {
		phase, provider, model string
		text, library, images  bool
	}{
		{"recorder", "custom", "test", true, false, false},
		{"defaults", "openrouter", active, true, true, true},
		{"noImages", "custom", "test", true, true, false},
		{"noText", "openrouter", next, false, false, false},
		{"noLibrary", "custom", "test", true, false, true},
		{"plain", "openrouter", next, false, false, false},
	} {
		t.Log("Qt access phase:", step.phase)
		var calls atomic.Int32
		b := streamBridge(t, step.provider, func(r *http.Request) (*http.Response, error) {
			data, err := io.ReadAll(r.Body)
			wire, n := string(data), calls.Add(1)
			if err != nil || r.Method != "POST" || !strings.HasSuffix(r.URL.Path, "/chat/completions") ||
				!strings.Contains(wire, `"model":"`+step.model+`"`) || historyLeak.Match(data) || strings.Contains(wire, pagePrefix) ||
				strings.Contains(wire, `"name":"search_documents"`) != step.text || strings.Contains(wire, `"image":{`) != step.images ||
				strings.Contains(wire, "OTHER_NOTE") != (step.library && n == 2) {
				t.Errorf("%s call %d: wrong model, permissions or notebook disclosure", step.phase, n)
			}
			if n == 1 && step.text {
				call := `{"choices":[{"finish_reason":"tool_calls","delta":{"tool_calls":[{"index":0,"type":"function","id":"probe","function":{"name":"search_documents","arguments":"{\"query\":\"acorn\"}"}}]}}]}`
				return testPlanResponse(200, responsesData(call)+completionDone), nil
			}
			return actionReply("Done"), nil
		})
		b.session = randomHex(16)
		id := fixtureUUID(10)
		if step.provider == "openrouter" {
			id = fixtureUUID(11)
			profile, err := loadProviderProfile("openrouter")
			if err != nil {
				t.Fatal(err)
			}
			b.completions.profile = profile
			if step.phase == "defaults" {
				save(next) // the running model must not follow a later save
			}
		}
		b.completions.profile.Tools = step.phase != "plain"
		chats := runActionsPanel(t, b, step.phase, id, pages)
		want := int32(1)
		if step.text {
			want++ // the requested search returned to the model
		}
		if chats != 1 || calls.Load() != want {
			t.Fatal("unexpected submission or tool request count")
		}
	}
}

// Bind before opening Qt. The per-process nonce is checked before the
// overlay sends anything, even if this file is accidentally run standalone.
func runActionsPanel(t *testing.T, b *bridge, phase, id string, pages []string) int32 {
	t.Helper()
	var chats, layouts, checks, webChanges atomic.Int32
	var model string
	if b.completions != nil {
		model = b.completions.profile.Model
	}
	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "actions-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, 200, map[string]any{"token": nonce, "phase": phase, "id": id, "pages": pages,
				"chats": chats.Load(), "model": model, "layouts": layouts.Load(), "layout": readLayout(),
				"checks": checks.Load(), "webChanges": webChanges.Load()})
			return
		case "/health":
			checks.Add(1)
			if h := r.Header.Values("X-InkBot-Web"); len(h) != 1 || h[0] != "2" {
				t.Error("panel did not negotiate named Web preferences")
			}
			if phase == "recorder" {
				// The recorder probes only for cancellation, not broad grants.
				r.Header.Del("X-InkBot-Access")
				r.Header.Del("X-InkBot-Actions")
				r.Header.Del("X-InkBot-Layout")
			}
		case "/v1/layout":
			layouts.Add(1)
		case "/v1/document-access", "/v1/web":
			if phase == "setBottom" || phase == "selectionBottom" {
				t.Error("layout actions modified a privacy preference")
			}
			if r.URL.Path == "/v1/web" {
				webChanges.Add(1)
			}
		case "/v1/chat":
			n := chats.Add(1)
			h := r.Header.Values("X-InkBot-Web-Status")
			if phase == "on" && n == 1 {
				if len(h) != 1 || h[0] != "1" {
					t.Error("missing Web status negotiation")
				}
			} else if len(h) != 0 {
				t.Error("unrequested Web status negotiation")
			}
		}
		b.ServeHTTP(w, r)
	})}
	go srv.Serve(ln)
	defer srv.Close()
	runner := os.Getenv("QMLTESTRUNNER")
	if runner == "" {
		runner = "qmltestrunner"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_actions.qml", "-file-selector", nonce)
	home := actionHome(t)
	cmd.Env = []string{"HOME=" + home, "TMPDIR=" + home, "XDG_RUNTIME_DIR=" + home,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("actions UI: %v: %s", err, strings.ReplaceAll(string(out), b.session, "fixture"))
	}
	return chats.Load()
}
