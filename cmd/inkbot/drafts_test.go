//go:build linux

package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func draftBridgeFixture(t *testing.T, b *bridge) (*bridge, string) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), draftsDirName)
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if b.session == "" {
		b.session = randomHex(16)
	}
	b.drafts = newDraftStore(dir, b)
	if b.drafts == nil {
		t.Fatal("draft store unavailable")
	}
	t.Cleanup(b.drafts.close)
	return b, dir
}

func draftPost(t *testing.T, b *bridge, body string, want int) map[string]any {
	t.Helper()
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/drafts", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:41234"
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("X-InkBot-Drafts", "1")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var out map[string]any
	if w.Code != want || w.Header().Get("Cache-Control") != "no-store" || json.Unmarshal(w.Body.Bytes(), &out) != nil {
		t.Fatalf("POST /v1/drafts got %d (%s), want %d", w.Code, w.Body.String(), want)
	}
	return out
}

func TestDraftsHealthAndGuards(t *testing.T) {
	b, _ := draftBridgeFixture(t, &bridge{demo: true})

	// Health capability negotiation: strictly opt-in via single X-InkBot-Drafts: 1.
	for _, vals := range [][]string{nil, {"0"}, {"1", "1"}, {"1"}} {
		r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
		r.RemoteAddr = "127.0.0.1:41234"
		for _, v := range vals {
			r.Header.Add("X-InkBot-Drafts", v)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		var out map[string]any
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &out) != nil {
			t.Fatalf("health failed: %d", w.Code)
		}
		want := len(vals) == 1 && vals[0] == "1"
		if (out["drafts"] == true) != want {
			t.Fatalf("vals=%v drafts=%v want %v", vals, out["drafts"], want)
		}
	}

	validBody := `{"session":"` + b.session + `","id":"` + historyDocA + `","action":"list"}`
	// Method check
	r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/v1/drafts", nil)
	r.RemoteAddr = "127.0.0.1:41234"
	r.Header.Set("X-InkBot-Drafts", "1")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	if w.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET got %d want 405", w.Code)
	}

	// Strict header & origin rejections
	for _, bad := range []string{"Origin", "Sec-Fetch-Site", "Authorization", "Proxy-Authorization", "Cookie", "Content-Encoding"} {
		req := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/drafts", strings.NewReader(validBody))
		req.RemoteAddr = "127.0.0.1:41234"
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-InkBot-Drafts", "1")
		req.Header.Set(bad, "x")
		rec := httptest.NewRecorder()
		b.ServeHTTP(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("header %s got %d want 403", bad, rec.Code)
		}
	}
	// Missing opt-in header, query string, remote addr, wrong Content-Type
	for name, mutate := range map[string]func(*http.Request){
		"missing-header": func(r *http.Request) { r.Header.Del("X-InkBot-Drafts") },
		"query":          func(r *http.Request) { r.URL.RawQuery = "a=1" },
		"remote":         func(r *http.Request) { r.RemoteAddr = "192.0.2.5:1234" },
		"host":           func(r *http.Request) { r.Host = "evil.invalid" },
	} {
		req := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/drafts", strings.NewReader(validBody))
		req.RemoteAddr = "127.0.0.1:41234"
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-InkBot-Drafts", "1")
		mutate(req)
		rec := httptest.NewRecorder()
		b.ServeHTTP(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("%s got %d want 403", name, rec.Code)
		}
	}

	// Stale session and invalid payloads
	draftPost(t, b, `{"session":"`+randomHex(16)+`","id":"`+historyDocA+`","action":"list"}`, 409)
	for _, bad := range []string{
		`{}`,
		`{"session":"` + b.session + `","id":"00000000-0000-0000-0000-000000000000","action":"list"}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"list","extra":1}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"save","text":"   ","mode":"type"}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"save","text":"hi","mode":"read"}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"save","text":"` + strings.Repeat("a", maxUserBytes+1) + `","mode":"type"}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"save","text":"","mode":"ink","ink":{"width":800,"height":600,"strokes":[[[1,2],[3,4]]]}}`,
		`{"session":"` + b.session + `","id":"` + historyDocA + `","action":"load","draftId":"not-hex"}`,
	} {
		draftPost(t, b, bad, 400)
	}
}

func TestDraftsLifecycleBoundsIsolationAndPurge(t *testing.T) {
	b, dir := draftBridgeFixture(t, &bridge{demo: true})

	// List on absent doc creates NO file on disk.
	out := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"list"}`, 200)
	if out["count"].(float64) != 0 || out["limit"].(float64) != draftsMaxPerDoc || len(out["items"].([]any)) != 0 {
		t.Fatalf("unexpected empty list: %v", out)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatalf("list created file on disk: %v %v", entries, err)
	}

	// Save text draft and ink+text draft.
	save1 := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"save","text":"Check proof on page 3 (`+historyDocA+`)","mode":"type","page":3}`, 200)
	d1 := save1["draft"].(map[string]any)
	id1 := d1["draftId"].(string)
	if strings.Contains(d1["preview"].(string), historyDocA) || save1["count"].(float64) != 1 {
		t.Fatalf("UUID leaked in preview or bad count: %v", save1)
	}

	save2 := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"save","text":"","mode":"ink","page":5,"ink":{"width":1440,"height":720,"strokes":[[[10,20],[30,40]]]}}`, 200)
	d2 := save2["draft"].(map[string]any)
	id2 := d2["draftId"].(string)
	if d2["preview"].(string) != "Ink draft" || d2["hasInk"] != true || d2["hasText"] != false || save2["count"].(float64) != 2 {
		t.Fatalf("unexpected ink draft summary: %v", save2)
	}

	// Verify 0600 file permissions and no leftover pending files.
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 1 {
		t.Fatalf("expected 1 draft file, got %d (%v)", len(entries), err)
	}
	st, err := entries[0].Info()
	if err != nil || st.Mode() != 0600 {
		t.Fatalf("expected 0600 file mode, got %v", st.Mode())
	}

	// Load is read-only and returns full ink + text without removing the draft.
	loaded := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"load","draftId":"`+id2+`"}`, 200)
	detail := loaded["draft"].(map[string]any)
	if detail["draftId"] != id2 || detail["mode"] != "ink" || detail["ink"] == nil {
		t.Fatalf("bad loaded draft: %v", loaded)
	}
	// Still 2 items after load (newest first: id2 then id1).
	listed := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"list"}`, 200)
	items := listed["items"].([]any)
	if len(items) != 2 || items[0].(map[string]any)["draftId"] != id2 || items[1].(map[string]any)["draftId"] != id1 {
		t.Fatalf("wrong order or load deleted item: %v", listed)
	}

	// Per-document isolation: Doc B sees 0 drafts.
	docB := draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocB+`","action":"list"}`, 200)
	if docB["count"].(float64) != 0 {
		t.Fatalf("doc A drafts leaked into doc B: %v", docB)
	}

	// Per-profile isolation: another profile sharing the same dir sees 0 drafts.
	other := &bridge{
		session:     randomHex(16),
		completions: newCompletionsClient(providerProfile{Provider: "custom", CustomName: "spark", Model: "qwen3", Endpoint: "http://127.0.0.1:11434/v1/chat/completions"}),
	}
	other.drafts = newDraftStore(dir, other)
	defer other.drafts.close()
	otherList := draftPost(t, other, `{"session":"`+other.session+`","id":"`+historyDocA+`","action":"list"}`, 200)
	if otherList["count"].(float64) != 0 {
		t.Fatalf("profile drafts leaked across profiles: %v", otherList)
	}

	// Fill up to max 8 per doc; 9th must return 507.
	for i := 3; i <= draftsMaxPerDoc; i++ {
		draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"save","text":"Draft number","mode":"type"}`, 200)
	}
	draftPost(t, b, `{"session":"`+b.session+`","id":"`+historyDocA+`","action":"save","text":"Overflow","mode":"type"}`, 507)

	// Survives bridge restart (new bridge instance with same demo scope).
	restarted := &bridge{demo: true, session: randomHex(16)}
	restarted.drafts = newDraftStore(dir, restarted)
	defer restarted.drafts.close()
	afterRestart := draftPost(t, restarted, `{"session":"`+restarted.session+`","id":"`+historyDocA+`","action":"list"}`, 200)
	if afterRestart["count"].(float64) != draftsMaxPerDoc {
		t.Fatalf("drafts did not survive restart: %v", afterRestart)
	}

	// Delete one draft, verify 404 on repeat, then clear removes file completely.
	del := draftPost(t, restarted, `{"session":"`+restarted.session+`","id":"`+historyDocA+`","action":"delete","draftId":"`+id1+`"}`, 200)
	if del["count"].(float64) != draftsMaxPerDoc-1 {
		t.Fatalf("unexpected count after delete: %v", del)
	}
	draftPost(t, restarted, `{"session":"`+restarted.session+`","id":"`+historyDocA+`","action":"delete","draftId":"`+id1+`"}`, 404)
	draftPost(t, restarted, `{"session":"`+restarted.session+`","id":"`+historyDocA+`","action":"clear"}`, 200)
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatalf("clear left file on disk: %v", entries)
	}

	// Purge validates and removes valid directory, refuses tampered file.
	draftPost(t, restarted, `{"session":"`+restarted.session+`","id":"`+historyDocA+`","action":"save","text":"For purge","mode":"type"}`, 200)
	badFile := filepath.Join(dir, "foreign.txt")
	if err := os.WriteFile(badFile, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := purgeDrafts(dir); err == nil {
		t.Fatal("purgeDrafts removed directory with foreign file")
	}
	if err := os.Remove(badFile); err != nil {
		t.Fatal(err)
	}
	if err := purgeDrafts(dir); err != nil {
		t.Fatalf("purgeDrafts failed on valid dir: %v", err)
	}
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatal("purgeDrafts did not remove dir")
	}

	// Tampered checksum is rejected (503) and never silently overwritten.
	b3, dir3 := draftBridgeFixture(t, &bridge{demo: true})
	draftPost(t, b3, `{"session":"`+b3.session+`","id":"`+historyDocA+`","action":"save","text":"Original","mode":"type"}`, 200)
	files, err := os.ReadDir(dir3)
	if err != nil || len(files) != 1 {
		t.Fatal("missing draft file")
	}
	target := filepath.Join(dir3, files[0].Name())
	raw, err := os.ReadFile(target)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(target, []byte(strings.Replace(string(raw), "Original", "Tampered", 1)), 0600); err != nil {
		t.Fatal(err)
	}
	draftPost(t, b3, `{"session":"`+b3.session+`","id":"`+historyDocA+`","action":"list"}`, 503)
	draftPost(t, b3, `{"session":"`+b3.session+`","id":"`+historyDocA+`","action":"save","text":"New","mode":"type"}`, 503)
}
