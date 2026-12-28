package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
)

// Exercise the actual local endpoint, without a model transport or tablet data.
type collectionState struct {
	Remember         bool
	Thread, Revision string
	Messages         historyMessages
}

func collectionPost(b *bridge, id, action string, fields map[string]any) *httptest.ResponseRecorder {
	body := map[string]any{"session": b.session, "id": id, "action": action, "threads": true}
	for k, v := range fields {
		body[k] = v
	}
	raw, _ := json.Marshal(body)
	w := httptest.NewRecorder()
	b.ServeHTTP(w, threadRequest(raw))
	return w
}

func collectionCall(t *testing.T, b *bridge, action string, old collectionState, fields map[string]any) collectionState {
	t.Helper()
	if fields == nil {
		fields = map[string]any{}
	}
	if action != "load" {
		fields["thread"] = old.Thread
		fields["revision"] = old.Revision
	}
	w := collectionPost(b, historyDocA, action, fields)
	var got collectionState
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" || json.Unmarshal(w.Body.Bytes(), &got) != nil || !bytes.Contains(w.Body.Bytes(), []byte(`"thread":`)) ||
		!validRequestID(got.Revision) || (got.Thread != "" && !validRequestID(got.Thread)) || (action == "load" || action == "resume") != (got.Messages != nil) || action != "load" && got.Revision == old.Revision {
		t.Fatalf("wrong %s response: %d", action, w.Code)
	}
	return got
}

func currentCollection(t *testing.T, b *bridge) historyCollection {
	t.Helper()
	name := filepath.Base(threadPath(b, historyDocA))
	dir, err := lockHistory(b.history.path, b.history.owner)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	c, _, err := readHistoryCollection(dir, name)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestHistoryThreadLifecycle(t *testing.T) {
	dir := threadDir(t)
	restart := func() *bridge {
		return threadBridge(t, dir, &bridge{completions: &completionsClient{profile: threadProfile()}})
	}
	b := restart()
	for _, headers := range [][2]string{{"1", ""}, {"", "1"}, {"1", "0"}, {"1", "1"}} {
		r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
		r.Header.Set("X-InkBot-History", headers[0])
		r.Header.Set("X-InkBot-Threads", headers[1])
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		if strings.Contains(w.Body.String(), `"historyThreads":true`) != (headers[0] == "1" && headers[1] == "1") {
			t.Fatal("ungated capability")
		}
	}
	load := func() collectionState { return collectionCall(t, b, "load", collectionState{}, nil) }
	h := collectionCall(t, b, "new", load(), nil)
	if !h.Remember || h.Thread != "" {
		t.Fatal("initial chat must be blank and enabled")
	}
	if files, err := os.ReadDir(dir); err != nil || len(files) != 0 {
		t.Fatal("blank chat created a record")
	}
	appendQuestion := func(h collectionState, text string, page int) collectionState {
		return collectionCall(t, b, "append", h, map[string]any{"messages": threadPair(text), "page": page, "pageId": "{" + strings.ToUpper(fixtureUUID(page)) + "}"})
	}
	h = appendQuestion(h, "A3", 3)
	a := h.Thread
	for i := range 22 {
		h = appendQuestion(h, fmt.Sprintf("A5-%d", i), 5)
	}
	c := currentCollection(t, b)
	name := filepath.Base(threadPath(b, historyDocA))
	if h.Thread != a || len(c.Threads) != 1 || len(c.Threads[0].Messages) != 40 || c.Threads[0].Messages[0].Text != "A5-2" || c.Threads[0].Updated <= 0 ||
		!reflect.DeepEqual(c.Threads[0].Pages, historyPages{{3, historyPageKey(name, fixtureUUID(3))}, {5, historyPageKey(name, fixtureUUID(5))}}) {
		t.Fatal("history window lost cumulative page tags or messages")
	}
	h = collectionCall(t, b, "new", h, nil)
	b = restart()
	if got := load(); got.Thread != "" || len(got.Messages) != 0 || got.Revision != h.Revision {
		t.Fatal("New did not remain blank on restart")
	}
	h = appendQuestion(h, "B5", 5)
	second := h.Thread
	if a == second || second == "" || len(currentCollection(t, b).Threads) != 2 {
		t.Fatal("new chat replaced another")
	}
	raw, err := os.ReadFile(threadPath(b, historyDocA))
	if err != nil {
		t.Fatal(err)
	}
	for _, marker := range []string{historyDocA, fixtureUUID(3), fixtureUUID(5), "PRIVATE", b.history.scope, b.session, "sourcePages", "pageId", "viewport"} {
		if bytes.Contains(raw, []byte(marker)) {
			t.Fatal("stored raw identifying metadata or grant")
		}
	}
	h.Thread = a
	h = collectionCall(t, b, "resume", h, nil)
	if len(h.Messages) != 40 || h.Messages[38].Text != "A5-21" {
		t.Fatal("resumed wrong chat")
	}
	h = appendQuestion(h, "A3-again", 3)
	if c := currentCollection(t, b); c.Threads[0].ID != a || len(c.Threads[0].Pages) != 2 || c.Threads[0].Pages[1].Number != 3 {
		t.Fatal("repeated page not deduplicated")
	}
	h.Thread = second
	h = collectionCall(t, b, "delete", h, nil)
	if h.Thread != a || load().Messages[38].Text != "A3-again" {
		t.Fatal("deleting archived chat changed active messages")
	}
	h = collectionCall(t, b, "new", h, nil)
	h = appendQuestion(h, "C", 3)
	h = collectionCall(t, b, "delete", h, nil)
	if h.Thread != "" || len(load().Messages) != 0 || len(currentCollection(t, b).Threads) != 1 {
		t.Fatal("active deletion selected a different chat")
	}
	h.Thread = a
	h = collectionCall(t, b, "delete", h, nil)
	if _, err := os.Lstat(threadPath(b, historyDocA)); !os.IsNotExist(err) || load().Revision != h.Revision {
		t.Fatal("last removal left a transcript or stale revision")
	}
}

func TestHistoryThreadLegacyAndOff(t *testing.T) {
	dir := threadDir(t)
	restart := func() *bridge { return threadBridge(t, dir, &bridge{demo: true}) }
	b := restart()
	pair := threadPair("legacy")
	pair[0].Ink = &ink{Width: 1440, Height: 720, Strokes: strokes{{{2, 3}, {6, 8}}}}
	older := threadCall(t, b, historyDocA, "append", loadThread(t, b, historyDocA).Revision, pair)
	path := threadPath(b, historyDocA)
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	load := func() collectionState { return collectionCall(t, b, "load", collectionState{}, nil) }
	h := load()
	b = restart()
	if h.Revision != older.Revision || !validRequestID(h.Thread) || !reflect.DeepEqual(h, load()) || !reflect.DeepEqual([]message(h.Messages), pair) || len(currentCollection(t, b).Threads[0].Pages) != 0 {
		t.Fatal("bad v1 projection")
	}
	if now, err := os.ReadFile(path); err != nil || !bytes.Equal(now, raw) {
		t.Fatal("implicit migration during load")
	}
	a := h.Thread
	h = collectionCall(t, b, "new", h, nil)
	if old := loadThread(t, b, historyDocA); len(old.Messages) != 0 || !old.Remember {
		t.Fatal("legacy read returned archived chat")
	}
	checkResponse(t, threadPost(b, historyDocA, "disable", h.Revision, nil), 403, "")
	data, err := os.ReadFile(path)
	if err != nil || !bytes.Contains(data, []byte("inkbot-history-v2")) {
		t.Fatal("missing v2 record")
	}
	if _, err := decodeHistoryFile(filepath.Base(path), data); err == nil {
		t.Fatal("old parser accepted a v2 file")
	}
	h = collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("new secret"), "page": 4})
	h.Thread = a
	h = collectionCall(t, b, "resume", h, nil)
	if !reflect.DeepEqual([]message(h.Messages), pair) {
		t.Fatal("migration lost old ink")
	}
	h = collectionCall(t, b, "disable", h, nil)
	b = restart()
	if h.Thread != "" || load().Remember || loadThread(t, b, historyDocA).Remember {
		t.Fatal("Off marker lost across versions")
	}
	if data, err := os.ReadFile(path); err != nil || !bytes.Contains(data, []byte("inkbot-history-v1")) || bytes.Contains(data, []byte("new secret")) || bytes.Contains(data, []byte("legacy")) {
		t.Fatal("disabled marker retained private messages")
	}
	checkResponse(t, collectionPost(b, historyDocA, "append", map[string]any{"messages": pair, "thread": "", "revision": h.Revision}), 403, "off")
	h = collectionCall(t, b, "enable", h, nil)
	if !h.Remember || len(load().Messages) != 0 || load().Thread != "" {
		t.Fatal("enable resurrected old chats")
	}
}

func TestHistoryThreadLegacyPanel(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	h := collectionCall(t, b, "load", collectionState{}, nil)
	h = collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("first"), "page": 3})
	a := currentCollection(t, b).Threads[0]
	h = collectionCall(t, b, "new", h, nil)
	older := loadThread(t, b, historyDocA)
	older = threadCall(t, b, historyDocA, "clear", older.Revision, nil) // blank active
	older = threadCall(t, b, historyDocA, "append", older.Revision, threadPair("second"))
	c := currentCollection(t, b)
	if len(c.Threads) != 2 || !reflect.DeepEqual(c.Threads[1], a) || len(c.Threads[0].Pages) != 0 || c.Active == a.ID {
		t.Fatal("legacy append flattened or tagged a sibling")
	}
	checkResponse(t, threadPost(b, historyDocA, "disable", older.Revision, nil), 403, "")
	checkResponse(t, threadPost(b, historyDocA, "clear", h.Revision, nil), 410, "")
	older = threadCall(t, b, historyDocA, "clear", older.Revision, nil)
	c = currentCollection(t, b)
	if c.Active != "" || len(c.Threads) != 1 || !reflect.DeepEqual(c.Threads[0], a) {
		t.Fatal("legacy clear deleted or selected an archived chat")
	}
	h = collectionCall(t, b, "resume", collectionState{Thread: a.ID, Revision: older.Revision}, nil)
	older = threadCall(t, b, historyDocA, "append", h.Revision, threadPair("more"))
	c = currentCollection(t, b)
	if c.Active != a.ID || !reflect.DeepEqual(c.Threads[0].Pages, a.Pages) || len(c.activeMessages()) != 4 {
		t.Fatal("legacy extension lost thread identity or pages")
	}
	threadCall(t, b, historyDocA, "disable", older.Revision, nil)
	if loadThread(t, b, historyDocA).Remember {
		t.Fatal("legacy disable of the only chat failed")
	}
}

func TestHistoryThreadRefusalsAndCAS(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	h := collectionCall(t, b, "load", collectionState{}, nil)
	h = collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("present")})
	path := threadPath(b, historyDocA)
	original, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, edit := range []map[string]any{
		{"threads": false}, {"thread": nil}, {"thread": "invalid"}, {"revision": nil}, {"page": 0}, {"page": -1}, {"page": 1.5}, {"page": "3"}, {"page": historyLastPage + 1}, {"pageId": fixtureUUID(3)},
		{"page": 3, "pageId": "00000000-0000-0000-0000-000000000000"}, {"page": 4, "pageId": "../PRIVATE"}, {"document": historyDocB}, {"sources": []int{1}}, {"title": "PRIVATE"}, {"updated": 1}, {"messages": nil},
	} {
		fields := map[string]any{"thread": h.Thread, "revision": h.Revision, "messages": threadPair("reject")}
		for k, v := range edit {
			fields[k] = v
		}
		checkResponse(t, collectionPost(b, historyDocA, "append", fields), 400, "")
	}
	for _, op := range []string{"new", "delete", "resume", "disable"} {
		checkResponse(t, collectionPost(b, historyDocA, op, map[string]any{"thread": randomHex(16), "revision": h.Revision}), 410, "")
		checkResponse(t, collectionPost(b, historyDocA, op, map[string]any{"thread": h.Thread, "revision": randomHex(16)}), 410, "")
		checkResponse(t, collectionPost(b, historyDocB, op, map[string]any{"thread": h.Thread, "revision": h.Revision}), 410, "")
	}
	checkResponse(t, collectionPost(b, historyDocA, "clear", map[string]any{"thread": h.Thread, "revision": h.Revision}), 400, "")
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(original, data) {
		t.Fatal("stale or invalid action mutated a chat")
	}
	var wg sync.WaitGroup
	codes := make(chan int, 12)
	for i := range 12 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			op := []string{"append", "new", "delete"}[i%3]
			fields := map[string]any{"revision": h.Revision, "thread": h.Thread}
			if op == "append" {
				fields["messages"] = threadPair("concurrent")
			}
			codes <- collectionPost(b, historyDocA, op, fields).Code
		}()
	}
	wg.Wait()
	close(codes)
	counts := map[int]int{}
	for code := range codes {
		counts[code]++
	}
	if counts[200] != 1 || counts[410] != 11 {
		t.Fatal("concurrent CAS lost its single winner", counts)
	}
}
