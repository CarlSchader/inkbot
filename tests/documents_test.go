//go:build linux && integration

// Run with port 47831 free: go test -tags=integration -count=1 ./tests
// Exercise the production binary and HTTP serialization. All books and the
// chat-completions server are synthetic; the child receives no host settings.
package tests

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const (
	local   = "http://127.0.0.1:47831"
	folder  = "11111111-1111-4111-8111-111111111111"
	active  = "22222222-2222-4222-8222-222222222222"
	other   = "33333333-3333-4333-8333-333333333333"
	trashed = "44444444-4444-4444-8444-444444444444"
	pageID  = "55555555-5555-4555-8555-555555555555"
)

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func fixtureLibrary(t *testing.T, home string) {
	dir := filepath.Join(home, ".local/share/remarkable/xochitl")
	must(t, os.MkdirAll(dir, 0700))
	write := func(name, s string) { must(t, os.WriteFile(filepath.Join(dir, name), []byte(s), 0600)) }
	write(folder+".metadata", `{"type":"CollectionType","visibleName":"Projects"}`)
	book := func(id, title, parent, text string) {
		write(id+".metadata", fmt.Sprintf(`{"type":"DocumentType","visibleName":%q,"parent":%q}`, title, parent))
		write(id+".content", `{"fileType":"epub","pageCount":1,"pages":["`+pageID+`"]}`)
		f, err := os.Create(filepath.Join(dir, id+".epub"))
		must(t, err)
		z := zip.NewWriter(f)
		for name, contents := range map[string]string{
			"META-INF/container.xml": `<container><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`,
			"book.opf":               `<package><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>`,
			"a.xhtml":                `<html><body><p>` + text + `</p><script>NEVER_SCRIPT</script></body></html>`,
			"b.xhtml":                `<html><body>NEVER_OTHER_CHAPTER</body></html>`,
		} {
			w, err := z.Create(name)
			must(t, err)
			_, err = io.WriteString(w, contents)
			must(t, err)
		}
		must(t, z.Close())
		must(t, f.Close())
	}
	book(active, "Atlas", folder, "CURRENT_MARKER")
	book(other, "Ocean", folder, "Pelican HIT_MARKER "+strings.Repeat("water ", 70)+"END_MARKER")
	book(trashed, "NEVER_TRASH", "trash", "Pelican NEVER_DELETED")
}

type action struct{ name, args string }

var refPattern = regexp.MustCompile(`doc_[a-f0-9]{16}`)

func TestDocumentConversation(t *testing.T) {
	home := t.TempDir()
	fixtureLibrary(t, home)
	bin := filepath.Join(home, "inkbot")
	build := exec.Command("go", "build", "-buildvcs=false", "-o", bin, "../cmd/inkbot")
	build.Env = []string{"HOME=" + home, "PATH=" + os.Getenv("PATH"), "GOTOOLCHAIN=local", "GOPROXY=off", "CGO_ENABLED=0"}
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build: %v: %s", err, output)
	}

	// Only scripted requests are permitted. In particular, profile validation,
	// health checks, and demo mode must not contact even the local model.
	steps := make(chan action, 8)
	wire := make(chan string, 8)
	var seq atomic.Int64
	streams := &streamFixture{resume: make(chan struct{}), canceled: make(chan struct{}, 2)}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/chat/completions" || r.Method != "POST" || r.Header.Get("Authorization") != "" {
			t.Error("unexpected provider endpoint, method, or credentials")
		}
		raw, err := io.ReadAll(r.Body)
		if err != nil {
			t.Error(err)
			return
		}
		if streams.respond(t, w, r, raw) {
			return
		}
		var step action
		select {
		case step = <-steps:
		default:
			t.Error("unsolicited provider request")
			w.WriteHeader(500)
			return
		}
		wire <- string(raw)
		message := map[string]any{"role": "assistant", "content": "mock reply"}
		finish := "stop"
		if step.name != "" {
			finish = "tool_calls"
			args := strings.ReplaceAll(step.args, "$hit", refPattern.FindString(string(raw)))
			message["content"] = nil
			message["tool_calls"] = []any{map[string]any{
				"type": "function", "id": fmt.Sprintf("call_%d", seq.Add(1)),
				"function": map[string]string{"name": step.name, "arguments": args},
			}}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"choices": []any{map[string]any{"finish_reason": finish, "message": message}}})
	}))
	defer server.Close()
	profile := filepath.Join(home, ".config/inkbot-providers")
	must(t, os.MkdirAll(profile, 0700))
	client := &http.Client{
		Timeout:       8 * time.Second,
		Transport:     &http.Transport{DisableKeepAlives: true},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	command := func(args ...string) *exec.Cmd {
		c := exec.Command(bin, args...)
		c.Env = []string{"HOME=" + home}
		return c
	}
	for _, mode := range []string{"demo", "plain", "tools"} {
		t.Run(mode, func(t *testing.T) {
			config := fmt.Sprintf(`{"model":"fixture-model","base_url":%q,"allow_http":true,"tools":%t}`, server.URL+"/v1", mode != "plain")
			must(t, os.WriteFile(filepath.Join(profile, "custom.json"), []byte(config), 0600))
			must(t, command("-provider", "custom", "-check-profile").Run())
			listener, err := net.Listen("tcp4", "127.0.0.1:47831")
			must(t, err)
			must(t, listener.Close())
			cmd := command("-provider", "custom")
			if mode == "demo" {
				cmd = command("-demo")
			}
			var logs bytes.Buffer
			cmd.Stdout, cmd.Stderr = &logs, &logs
			must(t, cmd.Start())
			defer func() {
				_ = cmd.Process.Kill()
				_ = cmd.Wait()
				if strings.Contains(logs.String(), "MARKER") || strings.Contains(logs.String(), active) {
					t.Error("document data in logs")
				}
			}()
			var health struct {
				Provider, Session               string
				Documents, Streaming            bool
				DocumentAccess, OpenRouterModel json.RawMessage
			}
			deadline := time.Now().Add(5 * time.Second)
			for {
				res, err := client.Get(local + "/health")
				if err == nil {
					err = json.NewDecoder(res.Body).Decode(&health)
					res.Body.Close()
					must(t, err)
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("bridge did not start")
				}
				time.Sleep(25 * time.Millisecond)
			}
			expected := "custom"
			if mode == "demo" {
				expected = "demo"
			}
			if health.Provider != expected || health.Session == "" || health.Documents != (mode == "tools") || health.Streaming != (mode != "demo") {
				t.Fatal("unexpected provider or capability")
			}
			if health.DocumentAccess != nil || health.OpenRouterModel != nil {
				t.Fatal("unnegotiated access or model metadata in legacy health response")
			}
			current := map[string]any{"id": active, "pageId": pageID}
			library := map[string]any{"id": active, "pageId": pageID, "library": true}
			ask := func(scope map[string]any, plan ...action) ([]string, string) {
				t.Helper()
				for _, s := range plan {
					steps <- s
				}
				question := map[string]any{
					"session":  health.Session,
					"messages": []any{map[string]string{"role": "user", "text": "Test prompt"}},
					"context": map[string]any{"title": "Atlas", "page": 1, "pages": 1,
						"viewport": map[string]int{"x": 0, "y": 0, "width": 521, "height": 805}},
				}
				if scope != nil {
					question["documents"] = scope
				}
				body, err := json.Marshal(question)
				must(t, err)
				res, err := client.Post(local+"/v1/chat", "application/json", bytes.NewReader(body))
				must(t, err)
				defer res.Body.Close()
				var result struct {
					Reply   string
					Sources []string
				}
				must(t, json.NewDecoder(res.Body).Decode(&result))
				if res.StatusCode != 200 || len(wire) != len(plan) || len(steps) != 0 {
					t.Fatalf("status %d, got %d provider calls, want %d", res.StatusCode, len(wire), len(plan))
				}
				if mode == "demo" {
					if !strings.HasPrefix(result.Reply, "Offline demo:") {
						t.Fatal("not demo")
					}
					return nil, ""
				}
				if result.Reply != "mock reply" {
					t.Fatal("unexpected final reply")
				}
				var calls []string
				for range plan {
					calls = append(calls, <-wire)
				}
				sources := strings.Join(result.Sources, " ")
				all := strings.Join(calls, "") + sources
				for _, localOnly := range []string{active, folder, other, trashed, pageID, home, ".local/share", "NEVER_", "data:image/", health.Session} {
					if strings.Contains(all, localOnly) {
						t.Fatal("local identifiers, hidden material or unrequested image escaped")
					}
				}
				if strings.Contains(calls[0], "MARKER") || strings.Contains(calls[0], "Ocean") || !strings.Contains(calls[0], "521") {
					t.Fatal("first request was not position-only")
				}
				return calls, sources
			}
			if mode == "demo" {
				ask(library)
				return
			}
			answer := action{}
			if mode == "plain" {
				calls, _ := ask(library, answer)
				if strings.Contains(calls[0], `"tools"`) {
					t.Fatal("tools advertised to plain server")
				}
				return
			}
			read := action{"read_document", `{"ref":"current","page":1}`}
			search := action{"search_documents", `{"query":"pelican"}`}
			calls, sources := ask(nil, answer)
			if sources != "" || strings.Contains(calls[0], `"tools"`) || strings.Contains(calls[0], "Projects/Atlas") {
				t.Fatal("saved-document opt-out did not suppress access")
			}
			calls, sources = ask(current, read, answer)
			if !strings.Contains(calls[0], "Projects/Atlas") || !strings.Contains(calls[1], "CURRENT_MARKER") || !strings.Contains(sources, "Atlas") {
				t.Fatal("missing current path, requested chapter or citation")
			}
			calls, sources = ask(current, action{"read_document", `{"ref":"current","page":1,"image":true}`}, answer)
			if sources != "" || strings.Contains(calls[1], "MARKER") || !strings.Contains(calls[1], "not permitted") {
				t.Fatal("ungranted image request was not denied")
			}
			calls, sources = ask(current, search, answer)
			if sources != "" || strings.Contains(calls[1], "Ocean") || strings.Contains(calls[1], "HIT_MARKER") {
				t.Fatal("search escaped current document")
			}
			calls, sources = ask(library, search, action{"read_document", `{"ref":"$hit","page":1}`}, answer)
			hit := refPattern.FindString(calls[1])
			if hit == "" || !strings.Contains(calls[1], "HIT_MARKER") || strings.Contains(calls[1], "END_MARKER") || !strings.Contains(calls[2], "END_MARKER") || !strings.Contains(sources, "Ocean") {
				t.Fatal("search snippet, scoped read or source missing")
			}
			// Even another library-enabled question cannot reuse a prior opaque ref.
			calls, sources = ask(library, action{"read_document", `{"ref":"` + hit + `","page":1}`}, answer)
			if sources != "" || strings.Contains(calls[1], "MARKER") {
				t.Fatal("reused a previous question's reference")
			}
			streams.verify(t, client, health.Session)
		})
	}
}
