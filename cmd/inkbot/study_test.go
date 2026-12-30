//go:build linux

package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"unicode/utf8"
)

func TestParseStudyCardsDeterministicAndFallback(t *testing.T) {
	// 1. Clean JSON object
	cards, ok := parseStudyCards(`{"cards":[{"front":"What is ATP?","back":"Adenosine triphosphate, the primary energy carrier in cells."},{"front":"Where does glycolysis happen?","back":"In the cytoplasm."}]}`, 5)
	if !ok || len(cards) != 2 || cards[0].Front != "What is ATP?" {
		t.Fatalf("clean JSON failed: ok=%v cards=%+v", ok, cards)
	}

	// 2. Reasoning <think> block + markdown fenced JSON with alternate keys
	raw := "<think>Let me carefully review the excerpt and pick 2 cards.</think>\nHere are your cards:\n```json\n{\"quiz\":[{\"question\":\"Define osmosis\",\"answer\":\"Net diffusion of water across a semipermeable membrane.\"},{\"q\":\"What is turgor?\",\"a\":\"Internal pressure against the cell wall.\"}]}\n```"
	cards, ok = parseStudyCards(raw, 5)
	if !ok || len(cards) != 2 || cards[0].Front != "Define osmosis" || cards[1].Front != "What is turgor?" {
		t.Fatalf("fenced+think JSON failed: ok=%v cards=%+v", ok, cards)
	}

	// 3. Malformed JSON -> fallback to Q:/A: text parsing
	malformed := "Sure! Here are quiz items:\n1. **Q:** What drives photosynthesis?\n**A:** Light energy absorbed by chlorophyll.\n\n2. Question: What gas is released?\nAnswer: Oxygen (O2).\n"
	cards, ok = parseStudyCards(malformed, 5)
	if !ok || len(cards) != 2 || !strings.Contains(cards[0].Front, "photosynthesis") || !strings.Contains(cards[1].Back, "Oxygen") {
		t.Fatalf("Q/A fallback failed: ok=%v cards=%+v", ok, cards)
	}

	// 4. Front/Back + inline fallback
	fb := "Card 1:\nFront: Mitosis\nBack: Cell division yielding two identical diploid cells.\n\nFront: Meiosis | Back: Division yielding four haploid gametes.\n"
	cards, ok = parseStudyCards(fb, 5)
	if !ok || len(cards) != 2 || cards[0].Front != "Mitosis" || cards[1].Front != "Meiosis" {
		t.Fatalf("Front/Back fallback failed: ok=%v cards=%+v", ok, cards)
	}

	// 5. Deduplication, bounds, multi-byte UTF-8 truncation, max card cap
	var many []studyCard
	longFront := strings.Repeat("東", 300) // 900 bytes > 512
	longBack := strings.Repeat("京", 500)  // 1500 bytes > 1024
	many = append(many, studyCard{Front: longFront, Back: longBack})
	many = append(many, studyCard{Front: "dup", Back: "first"}, studyCard{Front: "DUP", Back: "second"})
	for i := 0; i < 20; i++ {
		many = append(many, studyCard{Front: "Q" + strings.Repeat("x", i+1), Back: "A"})
	}
	encoded, _ := json.Marshal(many)
	cards, ok = parseStudyCards(string(encoded), 12)
	if !ok || len(cards) != 12 {
		t.Fatalf("expected capped 12 cards, got ok=%v len=%d", ok, len(cards))
	}
	if len(cards[0].Front) > studyMaxFrontBytes || !utf8.ValidString(cards[0].Front) || len(cards[0].Back) > studyMaxBackBytes || !utf8.ValidString(cards[0].Back) {
		t.Fatalf("UTF-8 truncation violated bounds: front=%d back=%d", len(cards[0].Front), len(cards[0].Back))
	}

	// 6. Completely unparseable output returns ok=false
	for _, junk := range []string{"", "   ", "<think>only thinking</think>", "Sorry, I cannot help with that.", `{"cards":[]}`} {
		if got, ok := parseStudyCards(junk, 5); ok || len(got) != 0 {
			t.Fatalf("junk %q parsed into %+v", junk, got)
		}
	}
}

func studyPost(t *testing.T, b *bridge, body string, want int) map[string]any {
	t.Helper()
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/study", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:41235"
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("X-InkBot-Study", "1")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var out map[string]any
	if w.Code != want || w.Header().Get("Cache-Control") != "no-store" || json.Unmarshal(w.Body.Bytes(), &out) != nil {
		t.Fatalf("POST /v1/study got %d (%s), want %d", w.Code, w.Body.String(), want)
	}
	return out
}

func TestStudyPermissionsGenerationClearAndPurge(t *testing.T) {
	root := selectedNotebook(t)
	docID := fixtureUUID(1)
	page1 := fixtureUUID(10000)
	// Add readable saved text to page 1 of the synthetic notebook.
	name := docID + "/" + page1 + ".rm"
	raw, err := os.ReadFile(filepath.Join(root, name))
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, name, v6Join(raw, v6Text(v6Item(16, 0, 0, 0, "Chloroplasts convert sunlight into chemical energy during photosynthesis."))))

	var modelCalls atomic.Int32
	var nextReply atomic.Value
	nextReply.Store(`{"cards":[{"front":"What organelle drives photosynthesis?","back":"Chloroplasts."},{"front":"What energy conversion occurs?","back":"Sunlight to chemical energy."}]}`)

	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		modelCalls.Add(1)
		body, _ := io.ReadAll(r.Body)
		wire := string(body)
		// Study must NEVER attach tools, web search, images, or prior chat history.
		for _, forbidden := range []string{`"tools"`, `search_web`, `search_documents`, `read_document`, pagePrefix} {
			if strings.Contains(wire, forbidden) {
				t.Errorf("study request leaked forbidden field %q", forbidden)
			}
		}
		reply := nextReply.Load().(string)
		text, _ := json.Marshal(reply)
		resp := `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":` + string(text) + `}}]}`
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(resp)),
		}, nil
	})
	studyDir := filepath.Join(t.TempDir(), studyDirName)
	if err := os.Mkdir(studyDir, 0700); err != nil {
		t.Fatal(err)
	}
	b.study = newStudyStore(studyDir, b)
	defer b.study.close()

	// Health advertises study ONLY with X-InkBot-Study: 1.
	hReq := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	hReq.RemoteAddr = "127.0.0.1:41235"
	hReq.Header.Set("X-InkBot-Study", "1")
	hw := httptest.NewRecorder()
	b.ServeHTTP(hw, hReq)
	var hOut map[string]any
	if hw.Code != 200 || json.Unmarshal(hw.Body.Bytes(), &hOut) != nil || hOut["study"] != true {
		t.Fatalf("expected study:true in health, got %d %v", hw.Code, hOut)
	}

	// Empty load returns deck: null and creates NO file on disk.
	empty := studyPost(t, b, `{"session":"`+b.session+`","id":"`+docID+`","action":"load"}`, 200)
	if empty["deck"] != nil {
		t.Fatalf("expected null deck, got %v", empty)
	}
	if entries, err := os.ReadDir(studyDir); err != nil || len(entries) != 0 {
		t.Fatalf("load created file on disk: %v", entries)
	}

	// Turn OFF Saved text -> generate MUST be rejected with 403 and ZERO model calls!
	if issue := b.access.save("text", documentAccess{Text: false, Library: true, Images: true}); issue != nil {
		t.Fatal(issue)
	}
	genBody := `{"session":"` + b.session + `","id":"` + docID + `","action":"generate","mode":"flashcards","scope":"page","page":1,"pages":2,"pageId":"` + page1 + `","count":4}`
	studyPost(t, b, genBody, 403)
	if modelCalls.Load() != 0 {
		t.Fatal("model called despite Saved text being OFF")
	}

	// Demo mode MUST be rejected with 403 and ZERO model calls!
	demoBridge := &bridge{demo: true, session: randomHex(16)}
	demoBridge.study = newStudyStore(studyDir, demoBridge)
	defer demoBridge.study.close()
	studyPost(t, demoBridge, strings.Replace(genBody, b.session, demoBridge.session, 1), 403)

	// Tools-disabled profile MUST be rejected with 403 and ZERO model calls!
	noTools := &bridge{
		session:     randomHex(16),
		completions: newCompletionsClient(providerProfile{Provider: "custom", Model: "qwen3", Endpoint: "http://127.0.0.1:11434/v1/chat/completions", Tools: false}),
	}
	noTools.study = newStudyStore(studyDir, noTools)
	defer noTools.study.close()
	studyPost(t, noTools, strings.Replace(genBody, b.session, noTools.session, 1), 403)

	// Re-enable Saved text (with Library OFF and Images OFF!) -> generate SUCCEEDS!
	if issue := b.access.save("text", documentAccess{Text: true, Library: true, Images: true}); issue != nil {
		t.Fatal(issue)
	}
	if issue := b.access.save("library", documentAccess{Text: true, Library: false, Images: true}); issue != nil {
		t.Fatal(issue)
	}
	if issue := b.access.save("images", documentAccess{Text: true, Library: false, Images: false}); issue != nil {
		t.Fatal(issue)
	}
	gen := studyPost(t, b, genBody, 200)
	deck := gen["deck"].(map[string]any)
	cards := deck["cards"].([]any)
	if deck["mode"] != "flashcards" || deck["scope"] != "page" || deck["sourceLabel"] != "Page 1" || len(cards) != 2 || modelCalls.Load() != 1 {
		t.Fatalf("unexpected generated deck: %v (calls=%d)", gen, modelCalls.Load())
	}

	// Verify 0600 permissions on disk.
	entries, err := os.ReadDir(studyDir)
	if err != nil || len(entries) != 1 {
		t.Fatalf("expected 1 study file, got %d", len(entries))
	}
	st, err := entries[0].Info()
	if err != nil || st.Mode() != 0600 {
		t.Fatalf("expected 0600 mode, got %v", st.Mode())
	}

	// Unparseable model output returns 502 and leaves the existing saved deck intact!
	nextReply.Store("Not valid cards at all.")
	studyPost(t, b, genBody, 502)
	loaded := studyPost(t, b, `{"session":"`+b.session+`","id":"`+docID+`","action":"load"}`, 200)
	if len(loaded["deck"].(map[string]any)["cards"].([]any)) != 2 {
		t.Fatalf("failed generate clobbered existing deck: %v", loaded)
	}

	// Turn Saved text OFF again -> load and clear STILL work locally!
	if issue := b.access.save("text", documentAccess{Text: false, Library: false, Images: false}); issue != nil {
		t.Fatal(issue)
	}
	loadedWhileOff := studyPost(t, b, `{"session":"`+b.session+`","id":"`+docID+`","action":"load"}`, 200)
	if loadedWhileOff["deck"] == nil {
		t.Fatal("load failed when Saved text was off")
	}
	studyPost(t, b, `{"session":"`+b.session+`","id":"`+docID+`","action":"clear"}`, 200)
	if entries, err := os.ReadDir(studyDir); err != nil || len(entries) != 0 {
		t.Fatalf("clear left study file on disk: %v", entries)
	}

	// Regenerate with Q/A fallback output and test purgeStudy.
	if issue := b.access.save("text", documentAccess{Text: true, Library: false, Images: false}); issue != nil {
		t.Fatal(issue)
	}
	nextReply.Store("1. Q: What converts light?\nA: Chloroplasts.")
	quizBody := strings.Replace(genBody, `"flashcards"`, `"quiz"`, 1)
	quiz := studyPost(t, b, quizBody, 200)
	if quiz["deck"].(map[string]any)["mode"] != "quiz" || len(quiz["deck"].(map[string]any)["cards"].([]any)) != 1 {
		t.Fatalf("fallback quiz generate failed: %v", quiz)
	}
	if err := purgeStudy(studyDir); err != nil {
		t.Fatalf("purgeStudy failed: %v", err)
	}
	if _, err := os.Lstat(studyDir); !os.IsNotExist(err) {
		t.Fatal("purgeStudy did not remove study dir")
	}
}

func TestStudyEPUBChapterAndSelectionBounds(t *testing.T) {
	// Test EPUB chapter extraction succeeds while EPUB scope="page" is rejected (422).
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	epubID := fixtureUUID(42)
	docMetadata(t, root, epubID, "", "Biology Book", "DocumentType")
	docWrite(t, root, epubID+".content", []byte(`{"fileType":"epub"}`))
	f := epubTestFile(t, `<html><body><h1>Cells</h1><p>Mitochondria generate ATP via oxidative phosphorylation.</p></body></html>`)
	epubBytes, err := os.ReadFile(f.Name())
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, root, epubID+".epub", epubBytes)

	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		resp := `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{\"cards\":[{\"front\":\"Where is ATP generated?\",\"back\":\"Mitochondria.\"}]}"}}]}`
		return &http.Response{
			StatusCode: 200,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(resp)),
		}, nil
	})
	studyDir := filepath.Join(t.TempDir(), studyDirName)
	if err := os.Mkdir(studyDir, 0700); err != nil {
		t.Fatal(err)
	}
	b.study = newStudyStore(studyDir, b)
	defer b.study.close()

	// Unpaginated EPUB cannot use scope="page".
	studyPost(t, b, `{"session":"`+b.session+`","id":"`+epubID+`","action":"generate","mode":"quiz","scope":"page","page":1,"pages":1}`, 422)

	// Chapter mode succeeds cleanly.
	out := studyPost(t, b, `{"session":"`+b.session+`","id":"`+epubID+`","action":"generate","mode":"quiz","scope":"chapter","page":1,"count":3}`, 200)
	deck := out["deck"].(map[string]any)
	if deck["scope"] != "chapter" || deck["sourceLabel"] != "Chapter 1" || len(deck["cards"].([]any)) != 1 {
		t.Fatalf("unexpected epub chapter deck: %v", out)
	}

	// Reject malformed requests: region on non-selection, count out of range, missing region on selection.
	for _, bad := range []string{
		`{"session":"` + b.session + `","id":"` + epubID + `","action":"generate","mode":"quiz","scope":"page","page":1,"pages":1,"region":{"left":0,"top":0,"right":1,"bottom":1}}`,
		`{"session":"` + b.session + `","id":"` + epubID + `","action":"generate","mode":"quiz","scope":"chapter","page":1,"count":2}`,
		`{"session":"` + b.session + `","id":"` + epubID + `","action":"generate","mode":"quiz","scope":"chapter","page":1,"count":13}`,
		`{"session":"` + b.session + `","id":"` + epubID + `","action":"generate","mode":"quiz","scope":"selection","page":1,"pages":1}`,
	} {
		studyPost(t, b, bad, 400)
	}

	// Text-only selection on a notebook must NEVER fall back to whole-page text or images (422).
	nbRoot := selectedNotebook(t)
	nbID := fixtureUUID(1)
	nbPage1 := fixtureUUID(10000)
	nbName := nbID + "/" + nbPage1 + ".rm"
	nbRaw, err := os.ReadFile(filepath.Join(nbRoot, nbName))
	if err != nil {
		t.Fatal(err)
	}
	docWrite(t, nbRoot, nbName, v6Join(nbRaw, v6Text(v6Item(1, 0, 0, 0, "Whole-page secret text"))))
	b2 := reviewBridge(t, "custom", func(*http.Request) (*http.Response, error) {
		t.Error("model must not be called when selection has no readable saved text")
		return nil, io.EOF
	})
	studyDir2 := filepath.Join(t.TempDir(), studyDirName)
	if err := os.Mkdir(studyDir2, 0700); err != nil {
		t.Fatal(err)
	}
	b2.study = newStudyStore(studyDir2, b2)
	defer b2.study.close()
	studyPost(t, b2, `{"session":"`+b2.session+`","id":"`+nbID+`","action":"generate","mode":"quiz","scope":"selection","page":1,"pages":2,"pageId":"`+nbPage1+`","region":{"left":0.1,"top":0.1,"right":0.5,"bottom":0.5},"viewport":{"x":0,"y":0,"width":351,"height":468}}`, 422)
}
