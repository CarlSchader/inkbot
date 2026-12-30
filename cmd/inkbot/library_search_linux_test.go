//go:build linux

package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func librarySearchPost(b *bridge, body string, mutate func(*http.Request)) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/library-search", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:41235"
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.Header.Set("X-InkBot-LibrarySearch", "1")
	if mutate != nil {
		mutate(r)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

func TestLibrarySearchHTTPAndOfflineIndependence(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	folder := fixtureUUID(10)
	docA := fixtureUUID(1)
	docB := fixtureUUID(2)
	docC := fixtureUUID(3)
	docCloud := fixtureUUID(4)
	docTrashed := fixtureUUID(5)

	docMetadata(t, root, folder, "", "Physics", "CollectionType")
	docNotebook(t, root, docA, folder, "Thermodynamics",
		"Introduction to entropy and heat engines.",
		"Carnot efficiency depends on absolute temperature and reversible cycles.")
	docNotebook(t, root, docB, "", "Quantum Notes",
		"Wave function collapse and quantum entanglement.",
		"Reversible unitary evolution preserves probability amplitude.")
	// Handwriting-only notebook with matching title (no text on page 1).
	docNotebook(t, root, docC, "", "Carnot Efficiency", "placeholder")
	docWrite(t, root, docC+"/"+fixtureUUID(10000)+".rm", v6Join([]byte(sceneHeader), v6Group(-1, -11, -13, 1), v6Line(2, -11, 10, 15, 0, 0, 0, 35, 12)))
	// Cloud placeholder & trashed doc must never appear.
	docMetadata(t, root, docCloud, "", "Carnot Cloud Placeholder", "DocumentType")
	docNotebook(t, root, docTrashed, "trash", "Carnot Trashed", "Carnot efficiency secret trashed.")

	var llmCalls atomic.Int32
	b := &bridge{
		session: randomHex(16),
		completions: &completionsClient{
			profile: providerProfile{Provider: "custom", Model: "local-test", Endpoint: "http://127.0.0.1:1/v1/chat/completions", Tools: true},
			http: &http.Client{Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
				llmCalls.Add(1)
				return nil, errors.New("unexpected network call during local search")
			})},
		},
	}

	// /health advertises librarySearch:true when X-InkBot-LibrarySearch: 1 is sent.
	hr := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
	hr.Header.Set("X-InkBot-LibrarySearch", "1")
	hw := httptest.NewRecorder()
	b.ServeHTTP(hw, hr)
	var health map[string]any
	if hw.Code != 200 || json.Unmarshal(hw.Body.Bytes(), &health) != nil || health["librarySearch"] != true {
		t.Fatalf("expected librarySearch:true, got %d %s", hw.Code, hw.Body)
	}

	// Turn Sharing -> Document access -> Search library OFF (and Saved text OFF!).
	// Local offline search MUST STILL work with zero LLM calls, while AI model
	// library access remains strictly blocked!
	if issue := b.access.save("off", documentAccess{}); issue != nil {
		t.Fatalf("failed saving document access off: %+v", issue)
	}
	chatReq := `{"session":"` + b.session + `","messages":[{"role":"user","text":"search my library"}],"documents":{"library":true}}`
	if cw := post(b, chatReq); cw.Code != 403 {
		t.Fatalf("AI chat with library:true must stay blocked when Sharing->Document access is off, got %d %s", cw.Code, cw.Body)
	}

	// 1. Local search finds both exact title (docC, page 0) and content hit (docA, page 2), skipping cloud & trashed.
	w := librarySearchPost(b, `{"session":"`+b.session+`","query":"Carnot efficiency","limit":10}`, nil)
	if w.Code != 200 {
		t.Fatalf("local search failed: %d %s", w.Code, w.Body)
	}
	var resp librarySearchResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Query != "Carnot efficiency" || resp.TotalMatches != 2 || len(resp.Results) != 2 || resp.Truncated {
		t.Fatalf("unexpected search response: %+v", resp)
	}
	var sawDocA, sawDocC bool
	for _, hit := range resp.Results {
		if hit.DocID == docCloud || hit.DocID == docTrashed {
			t.Fatalf("cloud or trashed doc leaked: %+v", hit)
		}
		if hit.Score <= 0 {
			t.Fatalf("non-positive BM25 score: %+v", hit)
		}
		if hit.DocID == docA {
			sawDocA = true
			if hit.Title != "Physics/Thermodynamics" || hit.Page != 2 || hit.Unit != "page" || !strings.Contains(hit.Snippet, "Carnot efficiency") {
				t.Fatalf("unexpected docA hit: %+v", hit)
			}
		}
		if hit.DocID == docC {
			sawDocC = true
			if hit.Title != "Carnot Efficiency" || hit.Page != 0 || hit.Snippet != "" {
				t.Fatalf("unexpected docC title-only hit: %+v", hit)
			}
		}
	}
	if !sawDocA || !sawDocC {
		t.Fatalf("missing expected hits docA=%v docC=%v results=%+v", sawDocA, sawDocC, resp.Results)
	}

	// 2. Quoted exact phrase matches ONLY docA page 2 (not docB which only has "Reversible").
	w = librarySearchPost(b, `{"session":"`+b.session+`","query":"\"reversible cycles\""}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &resp) != nil {
		t.Fatalf("phrase search failed: %d %s", w.Code, w.Body)
	}
	if len(resp.Results) != 1 || resp.Results[0].DocID != docA || resp.Results[0].Page != 2 {
		t.Fatalf("quoted phrase search returned wrong hits: %+v", resp.Results)
	}

	// 3. Zero matches returns empty JSON array [], never null.
	w = librarySearchPost(b, `{"session":"`+b.session+`","query":"nonexistenttermxyz"}`, nil)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"results":[]`) {
		t.Fatalf("expected empty results array, got %d %s", w.Code, w.Body)
	}

	// 4. Demo mode also supports local library search with zero network.
	demo := &bridge{demo: true, session: randomHex(16)}
	w = librarySearchPost(demo, `{"session":"`+demo.session+`","query":"entanglement","limit":5}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &resp) != nil || len(resp.Results) != 1 || resp.Results[0].DocID != docB {
		t.Fatalf("demo local search failed: %d %s", w.Code, w.Body)
	}

	// Zero LLM calls across all local searches!
	if llmCalls.Load() != 0 {
		t.Fatalf("local library search triggered %d LLM calls", llmCalls.Load())
	}

	// 5. Strict guards reject invalid methods, headers, limits, queries, sessions.
	valid := `{"session":"` + b.session + `","query":"entropy"}`
	for _, tc := range []struct {
		name   string
		body   string
		mutate func(*http.Request)
		code   int
	}{
		{"get", valid, func(r *http.Request) { r.Method = "GET" }, 405},
		{"no-header", valid, func(r *http.Request) { r.Header.Del("X-InkBot-LibrarySearch") }, 403},
		{"origin", valid, func(r *http.Request) { r.Header.Set("Origin", "http://127.0.0.1") }, 403},
		{"cookie", valid, func(r *http.Request) { r.Header.Set("Cookie", "a=1") }, 403},
		{"bad-ct", valid, func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{"wrong-session", `{"session":"other","query":"entropy"}`, nil, 409},
		{"empty-query", `{"session":"` + b.session + `","query":"   "}`, nil, 400},
		{"long-query", `{"session":"` + b.session + `","query":"` + strings.Repeat("a", 129) + `"}`, nil, 400},
		{"bad-limit-0", `{"session":"` + b.session + `","query":"entropy","limit":0}`, nil, 400},
		{"bad-limit-99", `{"session":"` + b.session + `","query":"entropy","limit":99}`, nil, 400},
		{"unknown-key", `{"session":"` + b.session + `","query":"entropy","foo":1}`, nil, 400},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if w := librarySearchPost(b, tc.body, tc.mutate); w.Code != tc.code {
				t.Fatalf("got %d (%s), want %d", w.Code, w.Body, tc.code)
			}
		})
	}
	b.updates = &updateManager{state: "installing"}
	if w := librarySearchPost(b, valid, nil); w.Code != 423 {
		t.Fatalf("expected 423 during update install, got %d %s", w.Code, w.Body)
	}
}

func TestLibrarySearchTruncationAndModelToolBM25(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)

	// Create enough pages (> librarySearchMaxPages=256) to trigger bounded truncation.
	pages := make([]string, 70)
	for i := range pages {
		pages[i] = fmt.Sprintf("Page %d notes on thermodynamic entropy.", i+1)
	}
	for d := 1; d <= 5; d++ {
		docNotebook(t, root, fixtureUUID(d), "", fmt.Sprintf("Volume %d", d), pages...)
	}
	resp, issue := runLocalLibrarySearch(context.Background(), root, "entropy", 5)
	if issue != nil {
		t.Fatalf("bounded search failed: %+v", issue)
	}
	if !resp.Truncated || len(resp.Results) != 5 {
		t.Fatalf("expected truncated=true and 5 results, got truncated=%v len=%d", resp.Truncated, len(resp.Results))
	}

	// Many documents (> librarySearchMaxPages=256): verify early break stops
	// opening unrelated books once page budget is exhausted while still
	// preserving title-matched books.
	rootMany := t.TempDir()
	for d := 1; d <= librarySearchMaxPages+20; d++ {
		title := fmt.Sprintf("Doc %03d", d)
		if d == librarySearchMaxPages+15 {
			title = "Unique Target Title"
		}
		docNotebook(t, rootMany, fixtureUUID(1000+d), "", title, "Unrelated page content.")
	}
	respMany, issue := runLocalLibrarySearch(context.Background(), rootMany, "Unique Target Title", 5)
	if issue != nil {
		t.Fatalf("many-docs search failed: %+v", issue)
	}
	if !respMany.Truncated || len(respMany.Results) != 1 || respMany.Results[0].Title != "Unique Target Title" || respMany.Results[0].Page != 0 {
		t.Fatalf("unexpected many-docs result: %+v", respMany)
	}

	// Verify AI model search_documents tool supports quoted exact phrases AND
	// never leaks UUIDs, while still enforcing single-document scope when Library:false.
	root2 := t.TempDir()
	doc1, doc2 := fixtureUUID(101), fixtureUUID(102)
	docNotebook(t, root2, doc1, "", "Lab Notes", "Reversible cycles yield ideal efficiency.", "Only reversible steps.")
	docNotebook(t, root2, doc2, "", "Other Lab", "Reversible cycles in secret second book.")

	scoped := documentTurn(t, root2, documentRequest{ID: doc1, Library: false}, 1)
	out := docCall(t, scoped, "search_documents", `{"query":"\"reversible cycles\""}`)[0].Text
	if !strings.Contains(out, `"page":1`) || strings.Contains(out, `"page":2`) || strings.Contains(out, "secret second book") {
		t.Fatalf("scoped model phrase search misbehaved: %s", out)
	}

	wide := documentTurn(t, root2, documentRequest{ID: doc1, Library: true}, 1)
	outWide := docCall(t, wide, "search_documents", `{"query":"\"reversible cycles\""}`)[0].Text
	if !strings.Contains(outWide, "Other Lab") || !strings.Contains(outWide, "Lab Notes") {
		t.Fatalf("library model phrase search missed expected book: %s", outWide)
	}
}
