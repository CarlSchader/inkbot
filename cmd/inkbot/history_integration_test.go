//go:build linux && integration

package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Each phase starts a new bridge, session and Qt process. Only the protected
// history directory survives. No real provider client or updater is attached.
const historyReply = "## Alpha\n\n**Stored** \\(x^2\\)"

type historyExchange struct {
	prompt, reply string
	images        int
}

type historyPanelFixture struct {
	steps            []historyExchange
	calls, chats     atomic.Int32
	started, release chan struct{}
	finished         chan struct{}
}

var historyLeak = regexp.MustCompile(`(?i)[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}|PRIVATE_CREDENTIAL|UNSENT_DRAFT|"(pageImage|includedView|documents|sources|library|images|requestId|session)"\s*:`)

func (f *historyPanelFixture) model(t *testing.T, r *http.Request) (*http.Response, error) {
	index := int(f.calls.Add(1)) - 1
	if index >= len(f.steps) {
		t.Error("unexpected provider call")
		return nil, errors.New("unexpected call")
	}
	step := f.steps[index]
	body, err := io.ReadAll(r.Body)
	var chat struct {
		Messages []struct {
			Role    string
			Content json.RawMessage
		}
	}
	if err != nil || historyLeak.Match(body) || json.Unmarshal(body, &chat) != nil || len(chat.Messages) < 2 {
		t.Error("invalid payload or local-only data in provider request")
		return nil, errors.New("invalid request")
	}
	last := chat.Messages[len(chat.Messages)-1]
	if last.Role != "user" || !bytes.Contains(last.Content, []byte(step.prompt)) ||
		bytes.Count(body, []byte(pagePrefix)) != step.images || bytes.Count(body, []byte("SAME_TITLE")) != 1 {
		t.Error("wrong prompt, stale location, missing ink, or page view replayed")
	}
	if step.images > 0 {
		drawing := ink{Width: 1440, Height: 720, Strokes: strokes{{{360, 180}, {720, 360}}}}
		data, err := drawing.pngBytes()
		if err != nil || !bytes.Contains(body, []byte(pagePrefix+base64.StdEncoding.EncodeToString(data))) {
			t.Error("the transmitted drawing did not match the original pen input")
		}
	}
	switch {
	case strings.HasPrefix(step.prompt, "ROW_"):
		// Five raw pairs at most, including after restoring a longer thread.
		row, err := strconv.Atoi(strings.TrimPrefix(step.prompt, "ROW_"))
		n := min(5, row-100)
		if err != nil || len(chat.Messages) != 2+n*2 {
			t.Error("unexpected number of prior turns")
			break
		}
		for i := 0; i < n; i++ {
			previous := historyRow(row - n + i)
			question, answer := chat.Messages[1+2*i], chat.Messages[2+2*i]
			var q, a string
			if question.Role != "user" || answer.Role != "assistant" ||
				json.Unmarshal(question.Content, &q) != nil || json.Unmarshal(answer.Content, &a) != nil ||
				q != previous.prompt || a != previous.reply {
				t.Error("prior turns were out of order or formatted instead of raw")
			}
		}
	case step.prompt == "HOLD_ALPHA" || step.prompt == "FOLLOW_ALPHA":
		// Only the user's drawing is sent a second time. The reviewed page
		// image and its metadata were scoped to the original question.
		var raw string
		if len(chat.Messages) != 4 || !bytes.Contains(chat.Messages[1].Content, []byte("FIRST_ALPHA")) ||
			json.Unmarshal(chat.Messages[2].Content, &raw) != nil || raw != historyReply {
			t.Error("restored context did not contain the original prompt and raw Markdown")
		}
	case step.prompt == "FUTURE_BETA":
		// An unsaved turn can still be visible in this same panel.
		if bytes.Contains(body, []byte("ALPHA")) || bytes.Contains(body, []byte("FIRST_BETA")) {
			t.Error("previously deleted thread reappeared")
		}
	default:
		if len(chat.Messages) != 2 {
			t.Error("another document's history was sent")
		}
	}
	if step.prompt == "HOLD_ALPHA" {
		close(f.started)
		select {
		case <-r.Context().Done():
			return nil, r.Context().Err()
		case <-f.release:
		}
	}
	// A custom server can answer a streaming request with one final JSON object.
	text, _ := json.Marshal(step.reply)
	reply := `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":` + string(text) + `}}]}`
	return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(reply))}, nil
}

func (f *historyPanelFixture) run(t *testing.T, dir, phase string) {
	t.Helper()
	f.started, f.release, f.finished = make(chan struct{}), make(chan struct{}), make(chan struct{})
	b := &bridge{session: randomHex(16), demo: phase == "other"}
	if !b.demo {
		b.completions = &completionsClient{
			profile: providerProfile{Provider: "custom", Model: "FIXTURE_MODEL", Endpoint: "https://history.invalid/v1/chat/completions", APIKey: "PRIVATE_CREDENTIAL"},
			http:    &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) { return f.model(t, r) })},
		}
		if phase == "rekey" {
			b.completions.profile.APIKey = "PRIVATE_CREDENTIAL_ROTATED"
		}
	}
	b.history = newHistoryStore(dir, b)
	if b.history == nil {
		t.Fatal("test history unavailable")
	}
	defer b.history.close()
	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "thread-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]string{"token": nonce, "phase": phase})
		case "/fixture/started", "/fixture/release":
			wait := f.started
			if r.URL.Path == "/fixture/release" {
				close(f.release)
				wait = f.finished
			}
			select {
			case <-wait:
				w.WriteHeader(http.StatusNoContent)
			case <-r.Context().Done():
			}
		case "/v1/chat":
			if f.chats.Add(1) == 2 && phase == "seed" {
				defer close(f.finished)
			}
			b.ServeHTTP(w, r)
		case "/health", "/v1/history", "/v1/chat/cancel":
			b.ServeHTTP(w, r)
		default:
			t.Error("unexpected route in history fixture")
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
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_history.qml", "-file-selector", nonce)
	cmd.Env = []string{"HOME=" + t.TempDir(), "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
	for _, name := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE"} {
		if value, ok := os.LookupEnv(name); ok {
			cmd.Env = append(cmd.Env, name+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("history UI: %v: %s", err, strings.ReplaceAll(string(out), b.session, "fixture"))
	}
	if int(f.calls.Load()) != len(f.steps) || f.chats.Load() != f.calls.Load() {
		t.Fatal("missing or unsolicited chat request")
	}
}

func historyRow(n int) historyExchange {
	return historyExchange{"ROW_" + strconv.Itoa(n), "**Reply " + strconv.Itoa(n) + "**", 0}
}

type panelHistoryPhase struct {
	name    string
	steps   []historyExchange
	persist string
}

func runHistoryPhases(t *testing.T, phases []panelHistoryPhase) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".config", "inkbot-history")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for _, phase := range phases {
		t.Log("Qt phase:", phase.name)
		f := &historyPanelFixture{steps: phase.steps}
		f.run(t, dir, phase.name)
		checkPanelHistory(t, dir, phase.persist)
	}
}

func TestHistoryPanel(t *testing.T) {
	t.Run("privacy", func(t *testing.T) {
		runHistoryPhases(t, []panelHistoryPhase{
			{"seed", []historyExchange{{"FIRST_ALPHA", historyReply, 2}, {"HOLD_ALPHA", "STALE_ANSWER", 1}, {"FIRST_BETA", "Beta answer", 0}}, "FIRST_ALPHA FIRST_BETA"},
			{"other", nil, "FIRST_ALPHA FIRST_BETA"},
			{"rekey", nil, "FIRST_ALPHA FIRST_BETA"},
			{"restore", []historyExchange{{"FOLLOW_ALPHA", "Follow-up", 1}}, ""},
			{"optout", []historyExchange{{"OFF_BETA", "Temporary reply", 0}, {"FUTURE_BETA", "New answer", 0}}, "FUTURE_BETA"},
			{"verify", nil, "FUTURE_BETA"},
		})
	})
	t.Run("window", func(t *testing.T) {
		var fill []historyExchange
		for i := 100; i < 120; i++ {
			fill = append(fill, historyRow(i))
		}
		runHistoryPhases(t, []panelHistoryPhase{
			{"fill", fill, "ROW_100 ROW_101 ROW_119"},
			{"window", []historyExchange{historyRow(120), historyRow(121)}, "ROW_119 ROW_121"},
		})
	})
}

func checkPanelHistory(t *testing.T, dir, want string) {
	t.Helper()
	files, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var saved bytes.Buffer
	opaque := regexp.MustCompile(`^[0-9a-f]{64}\.json$`)
	for _, entry := range files {
		st, err := entry.Info()
		if err != nil || !privateProfileFile(st) || !opaque.MatchString(entry.Name()) {
			t.Fatal("unexpected history file, name or mode")
		}
		data, err := os.ReadFile(filepath.Join(dir, entry.Name()))
		if err != nil || historyLeak.Match(data) {
			t.Fatal("could not read history or found forbidden metadata")
		}
		saved.Write(data)
	}
	for _, marker := range []string{"FIRST_ALPHA", "FIRST_BETA", "FOLLOW_ALPHA", "HOLD_ALPHA", "STALE_ANSWER", "OFF_BETA", "FUTURE_BETA", "SAME_TITLE", "FIXTURE_MODEL", "history.invalid", pagePrefix, "ROW_100", "ROW_101", "ROW_119", "ROW_121"} {
		if bytes.Contains(saved.Bytes(), []byte(marker)) != strings.Contains(want, marker) {
			t.Fatalf("unexpected retention of %s or missing expected pair", marker)
		}
	}
}
