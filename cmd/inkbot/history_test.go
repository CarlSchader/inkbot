//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"syscall"
	"testing"
)

const (
	historyDocA = "aaaaaaaa-1111-4222-8333-aabbccddeeff"
	historyDocB = "aaaaaaaa-1111-4222-8333-aabbccddee00"
)

func threadDir(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".config", historyDirName)
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	return dir
}

func threadBridge(t *testing.T, dir string, b *bridge) *bridge {
	t.Helper()
	b.session = randomHex(16)
	b.history = newHistoryStore(dir, b)
	if b.history == nil {
		t.Fatal("synthetic history store unavailable")
	}
	return b
}

func threadProfile() providerProfile {
	return providerProfile{Provider: "custom", Endpoint: "https://PRIVATE.invalid/v1/chat/completions", Model: "PRIVATE-model", APIKey: "PRIVATE-key"}
}

func threadPair(prompt string) []message {
	return []message{{Role: "user", Text: prompt}, {Role: "assistant", Text: "**Résumé**\n\n隠れた 🌙 `code`"}}
}

func threadRequest(body []byte) *http.Request {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/history", bytes.NewReader(body))
	r.Header.Set("Content-Type", "application/json;charset=utf-8")
	r.RemoteAddr = "127.0.0.1:48765"
	return r
}

func threadPost(b *bridge, id, action, revision string, pair []message) *httptest.ResponseRecorder {
	body := map[string]any{"session": b.session, "id": id, "action": action}
	if revision != "" {
		body["revision"] = revision
	}
	if pair != nil {
		body["messages"] = pair
	}
	raw, _ := json.Marshal(body)
	w := httptest.NewRecorder()
	b.ServeHTTP(w, threadRequest(raw))
	return w
}

func threadCall(t *testing.T, b *bridge, id, action, revision string, pair []message) historyThread {
	t.Helper()
	w := threadPost(b, id, action, revision, pair)
	var got historyThread
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" || json.Unmarshal(w.Body.Bytes(), &got) != nil ||
		!validRequestID(got.Revision) || (action == "load") != (got.Messages != nil) || got.Revision == revision {
		t.Fatalf("unexpected %s response (status %d)", action, w.Code)
	}
	return got
}

func loadThread(t *testing.T, b *bridge, id string) historyThread {
	t.Helper()
	return threadCall(t, b, id, "load", "", nil)
}

func threadPath(b *bridge, id string) string {
	return filepath.Join(b.history.path, historyDigest(b.history.scope, id)+".json")
}

func TestHistoryHTTPBoundary(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	if localHistory(b) != nil || runHistoryPurge() {
		t.Fatal("test HOME must never enable the production history commands")
	}
	for _, enabled := range []bool{false, true} {
		store := b.history
		if !enabled {
			b.history = nil
			checkResponse(t, threadPost(b, historyDocA, "load", "", nil), 403, "unavailable")
		}
		for _, values := range [][]string{nil, {"0"}, {"1", "1"}, {"1"}} {
			r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
			for _, v := range values {
				r.Header.Add("X-InkBot-History", v)
			}
			w := httptest.NewRecorder()
			b.ServeHTTP(w, r)
			want := enabled && len(values) == 1 && values[0] == "1"
			if strings.Contains(w.Body.String(), `"history":true`) != want {
				t.Fatal("history capability not properly gated")
			}
		}
		b.history = store
	}
	load := `{"session":"` + b.session + `","id":"` + historyDocA + `","action":"load"}`
	for _, tc := range []struct {
		change func(*http.Request)
		status int
	}{
		{func(r *http.Request) { r.Host = "other.invalid" }, 403},
		{func(r *http.Request) { r.Header.Set("Origin", "null") }, 403},
		{func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "same-origin") }, 403},
		{func(r *http.Request) { r.Method = "GET" }, 405},
		{func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{func(r *http.Request) { r.RemoteAddr = "192.0.2.1:1234" }, 403},
		{func(r *http.Request) { r.URL.RawQuery = "id=PRIVATE" }, 403},
	} {
		r := threadRequest([]byte(load))
		tc.change(r)
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.status, "")
	}
	bad := func(body string, code int) {
		t.Helper()
		w := httptest.NewRecorder()
		b.ServeHTTP(w, threadRequest([]byte(body)))
		checkResponse(t, w, code, "")
		if strings.Contains(w.Body.String(), "PRIVATE") || strings.Contains(w.Body.String(), b.session) {
			t.Fatal("history error echoed the input")
		}
	}
	bad(strings.Replace(load, b.session, "stale", 1), 409)
	bad(load+strings.Repeat(" ", historyRequestBytes), 413)
	for _, id := range []string{"", "../PRIVATE", "00000000-0000-0000-0000-000000000000", historyDocA + "/child", "{" + historyDocA} {
		bad(strings.Replace(load, historyDocA, id, 1), 400)
	}
	for _, body := range []string{"", "{}", load + "{}", strings.Replace(load, "{", `{"action":"load",`, 1), strings.Replace(load, "load", "enable", 1),
		strings.Replace(load, "load", "delete_all", 1), strings.Replace(load, "{", `{"sources":[],`, 1), strings.Replace(load, "{", `{"messages":null,`, 1)} {
		bad(body, 400)
	}
	h := loadThread(t, b, historyDocA)
	valid := `{"role":"user","text":"PRIVATE"},{"role":"assistant","text":"reply"}`
	for _, pair := range []string{
		"", valid + "," + valid, `{"role":"user","text":"question"}`, strings.Replace(valid, "user", "system", 1),
		strings.Replace(valid, "assistant", "user", 1), strings.Replace(valid, "PRIVATE", "   ", 1), strings.Replace(valid, "reply", "", 1),
		strings.Replace(valid, "PRIVATE", "\xff", 1), strings.Replace(valid, "reply", strings.Repeat("x", maxReplyBytes+1), 1),
		strings.Replace(valid, "PRIVATE", strings.Repeat("x", maxUserBytes+1), 1),
		strings.Replace(valid, "{", `{"includedView":true,`, 1), strings.Replace(valid, "{", `{"pageImage":"PRIVATE",`, 1),
		strings.Replace(valid, "{", `{"context":{"title":"PRIVATE"},`, 1), strings.Replace(valid, "{", `{"documents":{"id":"PRIVATE"},`, 1),
		strings.Replace(valid, `"reply"`, `"reply","sources":["PRIVATE"]`, 1),
		strings.Replace(valid, "{", `{"ink":{"width":128,"height":40,"strokes":[[[1,2]]]},`, 1),
		strings.Replace(valid, "{", `{"ink":{"width":1440,"height":720,"strokes":[[[1441,2]]]},`, 1),
		strings.Replace(valid, `"reply"`, `"reply","ink":{"width":1440,"height":720,"strokes":[[[1,1]]]}`, 1),
	} {
		bad(strings.Replace(load, `"load"`, `"append","revision":"`+h.Revision+`","messages":[`+pair+`]`, 1), 400)
	}
	// Chat, even on a valid history-capable bridge, is never itself a save.
	checkResponse(t, post(b, withInk("[0,0]")), 200, "Offline demo")
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatal("invalid request or provider operation saved a conversation")
	}
}

func TestHistoryInterruptedReplacement(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	h := loadThread(t, b, historyDocA)
	saved := threadCall(t, b, historyDocA, "append", h.Revision, threadPair("committed"))
	name := filepath.Base(threadPath(b, historyDocA))
	pending := filepath.Join(dir, historyPending+name)
	orphan, err := encodeHistory(name, historyThread{Remember: true, Revision: randomHex(16), Messages: threadPair("uncommitted")})
	if err != nil || os.WriteFile(pending, orphan, 0600) != nil {
		t.Fatal("could not create synthetic complete stage")
	}
	if got := loadThread(t, b, historyDocA); got.Revision != saved.Revision || len(got.Messages) != 2 || got.Messages[0].Text != "committed" {
		t.Fatal("orphan stage replaced the committed record")
	}
	if _, err := os.Lstat(pending); !os.IsNotExist(err) {
		t.Fatal("verified orphan not discarded")
	}
	if os.WriteFile(pending, orphan[:32], 0600) != nil {
		t.Fatal("could not create partial stage")
	}
	checkResponse(t, threadPost(b, historyDocA, "load", "", nil), 503, "interrupted")
	h = threadCall(t, b, historyDocB, "append", loadThread(t, b, historyDocB).Revision, threadPair("other"))
	threadCall(t, b, historyDocB, "clear", h.Revision, nil)
	if purgeHistory(dir) == nil {
		t.Fatal("purged an unrecognized partial stage")
	}
	if data, err := os.ReadFile(pending); err != nil || !bytes.Equal(data, orphan[:32]) {
		t.Fatal("removed or altered a foreign or partial file")
	}
	if os.WriteFile(pending, orphan, 0600) != nil || purgeHistory(dir) != nil {
		t.Fatal("purge refused a recognized interrupted stage")
	}
}

func TestHistoryRestartInkAndForget(t *testing.T) {
	dir := threadDir(t)
	restart := func() *bridge {
		return threadBridge(t, dir, &bridge{completions: &completionsClient{profile: threadProfile()}})
	}
	b := restart()
	first := loadThread(t, b, "{"+strings.ToUpper(historyDocA)+"}")
	if !first.Remember || len(first.Messages) != 0 || loadThread(t, b, historyDocA).Revision != first.Revision {
		t.Fatal("new thread should be on, empty and stable")
	}
	if files, err := os.ReadDir(dir); err != nil || len(files) != 0 {
		t.Fatal("a mere load left a file")
	}
	pair := threadPair("first question")
	pair[0].Ink = &ink{Width: 1440, Height: 720, Strokes: strokes{{{0, 0}, {32, 9}, {1440, 720}}, {{16, 22}}}}
	saved := threadCall(t, b, historyDocA, "append", first.Revision, pair)
	path := threadPath(b, historyDocA)
	st, err := os.Lstat(path)
	if err != nil || !privateProfileFile(st) || !historyFilename.MatchString(filepath.Base(path)) {
		t.Fatal("not a private opaque record")
	}
	raw, err := os.ReadFile(path)
	if err != nil || !bytes.Contains(raw, []byte(`[[[0,0],[32,9],[1440,720]],[[16,22]]]`)) {
		t.Fatal("lost pen coordinates")
	}
	for _, forbidden := range []string{b.session, historyDocA, "PRIVATE", "custom", "pageImage", "viewport", "sources", "requestId"} {
		if bytes.Contains(raw, []byte(forbidden)) || strings.Contains(filepath.Base(path), forbidden) {
			t.Fatal("retained local identifier, attachment or profile data")
		}
	}
	b.history.close()
	b = restart()
	got := loadThread(t, b, historyDocA)
	if !got.Remember || got.Revision != saved.Revision || !reflect.DeepEqual([]message(got.Messages), pair) || len(loadThread(t, b, historyDocB).Messages) != 0 {
		t.Fatal("lost the exact raw reply/ink or mixed documents after restart")
	}
	checkResponse(t, threadPost(b, historyDocA, "clear", first.Revision, nil), 410, "changed")
	off := threadCall(t, b, historyDocA, "disable", got.Revision, nil)
	if off.Remember {
		t.Fatal("disable did not take effect")
	}
	if data, err := os.ReadFile(path); err != nil || bytes.Contains(data, []byte("first question")) || bytes.Contains(data, []byte("strokes")) {
		t.Fatal("disable retained chat/ink")
	}
	b = restart()
	got = loadThread(t, b, historyDocA)
	if got.Remember || len(got.Messages) != 0 || !loadThread(t, b, historyDocB).Remember {
		t.Fatal("opt-out did not persist per document")
	}
	checkResponse(t, threadPost(b, historyDocA, "append", got.Revision, pair), 403, "off")
	off = threadCall(t, b, historyDocA, "clear", got.Revision, nil)
	if off.Remember {
		t.Fatal("clearing an opted-out document re-enabled it")
	}
	on := threadCall(t, b, historyDocA, "enable", off.Revision, nil)
	if !on.Remember || len(loadThread(t, b, historyDocA).Messages) != 0 {
		t.Fatal("re-enabled history resurrected deleted content")
	}
	pair[0].Text = "" // ink-only prompt
	saved = threadCall(t, b, historyDocA, "append", on.Revision, pair)
	if got := loadThread(t, b, historyDocA); !reflect.DeepEqual([]message(got.Messages), pair) {
		t.Fatal("ink-only pair did not round trip")
	}
	empty := threadCall(t, b, historyDocA, "clear", saved.Revision, nil)
	if _, err := os.Lstat(path); !os.IsNotExist(err) || !empty.Remember || loadThread(t, b, historyDocA).Revision != empty.Revision {
		t.Fatal("clear did not remove the thread and rotate its revision")
	}
	for _, stale := range []string{first.Revision, on.Revision, saved.Revision} {
		checkResponse(t, threadPost(b, historyDocA, "append", stale, pair), 410, "changed")
	}
}

func TestHistoryScope(t *testing.T) {
	dir := threadDir(t)
	custom := func(p providerProfile) *bridge {
		return threadBridge(t, dir, &bridge{completions: &completionsClient{profile: p}})
	}
	base := threadProfile()
	b := custom(base)
	first := loadThread(t, b, historyDocA)
	threadCall(t, b, historyDocA, "append", first.Revision, threadPair("custom thread"))
	for _, modify := range []func(*providerProfile){
		func(p *providerProfile) { p.Provider = "openai" }, func(p *providerProfile) { p.Provider = "openrouter" },
		func(p *providerProfile) { p.APIKey += "2" }, func(p *providerProfile) { p.APIKey = "" },
		func(p *providerProfile) { p.Endpoint += "/other" }, func(p *providerProfile) { p.Model += "2" },
		func(p *providerProfile) { p.DisableStreaming = true }, func(p *providerProfile) { p.Tools = true },
	} {
		p := base
		modify(&p)
		other := custom(p)
		if len(loadThread(t, other, historyDocA).Messages) != 0 {
			t.Fatal("cross-profile disclosure")
		}
	}
	for _, provider := range []*bridge{{demo: true}, {api: newClaudeClient("PRIVATE-a", "model")}, {api: newClaudeClient("PRIVATE-b", "model")}} {
		b := threadBridge(t, dir, provider)
		thread := loadThread(t, b, historyDocA)
		if len(thread.Messages) != 0 || !thread.Remember {
			t.Fatal("another provider inherited a saved conversation or its opt-out")
		}
		threadCall(t, b, historyDocA, "disable", thread.Revision, nil)
	}
	if got := loadThread(t, custom(base), historyDocA); !got.Remember || len(got.Messages) != 2 {
		t.Fatal("lost original scope")
	}
	b.completions.profile.APIKey = "changed"
	checkResponse(t, threadPost(b, historyDocA, "load", "", nil), 409, "changed")
}

func TestHistoryPlanIdentityAndBusy(t *testing.T) {
	dir := threadDir(t)
	planPath := filepath.Join(t.TempDir(), "authorization")
	configure := func(registrationID, generation, token string) {
		s, err := openPlanStore(planPath, true)
		if err != nil {
			t.Fatal(err)
		}
		defer s.dir.Close()
		s.Accounts = []registration{{ClientID: registrationID, Subject: "PRIVATE-user", Email: "PRIVATE@example.invalid"}}
		s.Active, s.Generation, s.Model = registrationID, generation, "PRIVATE-model"
		s.Tokens = &planTokens{Access: token, Refresh: "PRIVATE-refresh", Scope: planScope, Expires: 1}
		if s.save() != nil {
			t.Fatal("could not prepare mock plan")
		}
	}
	start := func() *bridge {
		plan, err := newChatGPTClient(planPath)
		if err != nil {
			t.Fatal(err)
		}
		plan.client.Transport = responsesTransport(func(*http.Request) (*http.Response, error) {
			t.Fatal("history must never refresh or contact the provider")
			return nil, nil
		})
		return threadBridge(t, dir, &bridge{plan: plan})
	}
	configure("PRIVATE-client", "PRIVATE-gen", "PRIVATE-token")
	b := start()
	old := loadThread(t, b, historyDocA)
	locked, err := openPlanStore(planPath, false)
	if err != nil {
		t.Fatal(err)
	}
	checkResponse(t, threadPost(b, historyDocA, "append", old.Revision, threadPair("not saved")), 503, "Retry")
	locked.dir.Close()
	if got := loadThread(t, b, historyDocA); len(got.Messages) != 0 || got.Revision != old.Revision {
		t.Fatal("busy plan changed history state")
	}
	threadCall(t, b, historyDocA, "append", old.Revision, threadPair("plan chat"))
	data, err := os.ReadFile(threadPath(b, historyDocA))
	if err != nil || bytes.Contains(data, []byte("PRIVATE")) {
		t.Fatal("retained plan data")
	}
	configure("PRIVATE-client", "PRIVATE-gen", "PRIVATE-rotated")
	if got := loadThread(t, start(), historyDocA); len(got.Messages) != 2 {
		t.Fatal("access token rotation lost the thread")
	}
	configure("PRIVATE-other", "PRIVATE-gen", "PRIVATE-token")
	checkResponse(t, threadPost(b, historyDocA, "load", "", nil), 409, "changed")
	if len(loadThread(t, start(), historyDocA).Messages) != 0 {
		t.Fatal("mixed registration histories")
	}
	configure("PRIVATE-client", "PRIVATE-newgen", "PRIVATE-token")
	checkResponse(t, threadPost(b, historyDocA, "load", "", nil), 409, "changed")
	if len(loadThread(t, start(), historyDocA).Messages) != 0 {
		t.Fatal("mixed authorization generations")
	}
}

func TestHistoryCASAndConcurrentClear(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	old := loadThread(t, b, historyDocA)
	var wg sync.WaitGroup
	results := make(chan int, 12)
	for range cap(results) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results <- threadPost(b, historyDocA, "append", old.Revision, threadPair("concurrent")).Code
		}()
	}
	wg.Wait()
	close(results)
	counts := make(map[int]int)
	for status := range results {
		counts[status]++
	}
	if counts[200] != 1 || counts[410] != 11 || len(loadThread(t, b, historyDocA).Messages) != 2 {
		t.Fatal("stale writes accepted")
	}
	saved := loadThread(t, b, historyDocA)
	for _, action := range []string{"disable", "clear", "enable"} {
		checkResponse(t, threadPost(b, historyDocA, action, old.Revision, nil), 410, "changed")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, issue := b.history.apply(ctx, historyRequest{id: historyDocA, action: "clear", revision: saved.Revision}); issue == nil {
		t.Fatal("canceled mutation accepted")
	}
	locked, err := lockHistory(dir, nil)
	if err != nil {
		t.Fatal(err)
	}
	checkResponse(t, threadPost(b, historyDocA, "clear", saved.Revision, nil), 503, "storage")
	locked.Close()
	if loadThread(t, b, historyDocA).Revision != saved.Revision {
		t.Fatal("failed mutation lost a thread")
	}
}

func TestHistoryWindowAndQuota(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	h := loadThread(t, b, historyDocA)
	for i := 1; i <= 22; i++ {
		h = threadCall(t, b, historyDocA, "append", h.Revision, threadPair(fmt.Sprint(i)))
	}
	h = loadThread(t, b, historyDocA)
	if len(h.Messages) != 40 || h.Messages[0].Text != "3" || h.Messages[38].Text != "22" {
		t.Fatal("did not preserve the most recent twenty complete pairs")
	}
	if validate(append(h.Messages, message{Role: "user", Text: "next"})) == nil || validate(append(h.Messages[30:], message{Role: "user", Text: "next"})) != nil {
		t.Fatal("history expanded the five-pair model request limit")
	}
	// '<' expands sixfold in canonical JSON. One more permitted reply will
	// exceed 2 MiB, even though the user and assistant byte limits both fit.
	big := threadPair("first")
	big[1].Text = strings.Repeat("<", maxReplyBytes)
	h.Messages = nil
	for i := range 10 {
		big[0].Text = fmt.Sprint(i)
		h.Messages = append(h.Messages, big...)
	}
	path := threadPath(b, historyDocA)
	data, err := encodeHistory(filepath.Base(path), h)
	if err != nil || len(data) >= historyThreadBytes || os.WriteFile(path, data, 0600) != nil {
		t.Fatal("could not create bounded large fixture")
	}
	big[0].Text = "newest"
	threadCall(t, b, historyDocA, "append", h.Revision, big)
	if got := loadThread(t, b, historyDocA); len(got.Messages) != 20 || got.Messages[0].Text != "1" || got.Messages[18].Text != "newest" {
		t.Fatal("byte cap did not remove the oldest pair")
	}
	for _, limit := range []int{historyMaxFiles, historyTotalBytes / historyThreadBytes} {
		dir := threadDir(t)
		b := threadBridge(t, dir, &bridge{demo: true})
		h := loadThread(t, b, historyDocA)
		for i := range limit {
			path := filepath.Join(dir, historyDigest(fmt.Sprint(i))+".json")
			if os.WriteFile(path, []byte{1}, 0600) != nil || (limit != historyMaxFiles && os.Truncate(path, historyThreadBytes) != nil) {
				t.Fatal("could not create quota fixtures")
			}
		}
		checkResponse(t, threadPost(b, historyDocA, "append", h.Revision, threadPair("no room")), 507, "full")
		if entries, err := os.ReadDir(dir); err != nil || len(entries) != limit {
			t.Fatal("quota silently evicted another conversation")
		}
	}
}

func TestHistoryRejectsMalformedOrUnsafeFiles(t *testing.T) {
	for _, kind := range []string{"edited", "oversized", "wrong thread", "extra field", "public", "symlink", "hardlink", "fifo", "replaced dir"} {
		t.Run(kind, func(t *testing.T) {
			dir := threadDir(t)
			b := threadBridge(t, dir, &bridge{demo: true})
			for _, id := range []string{historyDocA, historyDocB} {
				threadCall(t, b, id, "append", loadThread(t, b, id).Revision, threadPair(id[len(id)-2:]+" PRIVATE"))
			}
			path := threadPath(b, historyDocA)
			other := threadPath(b, historyDocB)
			original, err := os.ReadFile(other)
			if err != nil {
				t.Fatal(err)
			}
			current, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			switch kind {
			case "edited":
				err = os.WriteFile(path, bytes.ReplaceAll(current, []byte("PRIVATE"), []byte("CHANGED")), 0600)
			case "oversized":
				err = os.Truncate(path, historyThreadBytes+1)
			case "wrong thread":
				err = os.WriteFile(path, original, 0600)
			case "extra field":
				err = os.WriteFile(path, bytes.Replace(current, []byte("{"), []byte(`{"other":"PRIVATE",`), 1), 0600)
			case "public":
				err = os.Chmod(path, 0644)
			case "symlink", "hardlink", "fifo":
				if os.Remove(path) != nil {
					t.Fatal("could not prepare fixture")
				}
				switch kind {
				case "symlink":
					err = os.Symlink(other, path)
				case "hardlink":
					err = os.Link(other, path)
				case "fifo":
					err = syscall.Mkfifo(path, 0600)
				}
			case "replaced dir":
				if os.Rename(dir, dir+".old") != nil {
					t.Fatal("could not prepare fixture")
				}
				err = os.Symlink(dir+".old", dir)
			}
			if err != nil {
				t.Fatal(err)
			}
			w := threadPost(b, historyDocA, "load", "", nil)
			if w.Code != 503 || strings.Contains(w.Body.String(), "PRIVATE") || purgeHistory(dir) == nil {
				t.Fatal("loaded or purged unsafe state")
			}
			if after, err := os.ReadFile(other); err != nil || !bytes.Equal(after, original) {
				t.Fatal("failed purge changed a neighboring file")
			}
		})
	}
}

func TestHistoryPurgeRecognizedOnly(t *testing.T) {
	dir := threadDir(t)
	for _, b := range []*bridge{{demo: true}, {completions: &completionsClient{profile: threadProfile()}}} {
		threadBridge(t, dir, b)
		threadCall(t, b, historyDocA, "append", loadThread(t, b, historyDocA).Revision, threadPair("user"))
		threadCall(t, b, historyDocB, "disable", loadThread(t, b, historyDocB).Revision, nil)
	}
	if err := os.WriteFile(filepath.Join(dir, "foreign"), []byte("untouched"), 0600); err != nil {
		t.Fatal(err)
	}
	b := threadBridge(t, dir, &bridge{demo: true})
	checkResponse(t, threadPost(b, historyDocA, "append", loadThread(t, b, historyDocA).Revision, threadPair("more")), 503, "storage")
	if purgeHistory(dir) == nil {
		t.Fatal("purged a directory with an unknown entry")
	}
	if names, err := os.ReadDir(dir); err != nil || len(names) != 5 {
		t.Fatal("partial purge")
	}
	if os.Remove(filepath.Join(dir, "foreign")) != nil || os.Chmod(dir, 0755) != nil || purgeHistory(dir) == nil || os.Chmod(dir, 0700) != nil {
		t.Fatal("unsafe directory accepted")
	}
	if purgeHistory(dir) != nil || purgeHistory(dir) != nil {
		t.Fatal("safe/empty purge failed")
	}
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatal("recognized store retained after purge")
	}
}
