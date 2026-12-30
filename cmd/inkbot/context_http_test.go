//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const reviewPath = "/v1/document-preview"

var reviewPrompt = message{Role: "user", Text: "Explain this."}

func reviewBridge(t *testing.T, provider string, transport responsesTransport) *bridge {
	t.Helper()
	if transport == nil {
		transport = func(*http.Request) (*http.Response, error) {
			t.Fatal("unapproved provider request")
			return nil, nil
		}
	}
	b := streamBridge(t, provider, transport)
	if b.completions != nil {
		b.completions.profile.Tools = true
		b.completions.profile.APIKey = "private-test"
	}
	b.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("review granted web search")
		return nil, nil
	}
	t.Cleanup(func() { b.reviews.take("") })
	return b
}

func reviewJSON(v any) string {
	body, _ := json.Marshal(v)
	return string(body)
}

func reviewBody(b *bridge, s contextSource) string {
	return reviewJSON(map[string]any{"session": b.session, "message": reviewPrompt, "source": s})
}

func reviewTurn(b *bridge, ticket string, s contextSource) string {
	return reviewJSON(map[string]any{"session": b.session, "requestId": randomHex(16), "stream": true,
		"messages": []message{reviewPrompt}, "review": contextReview{ticket, s}})
}

func reviewPost(b *bridge, path, body string) *httptest.ResponseRecorder {
	r := accessRequest(body)
	r.URL.Path = path
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

func reviewOnce(t *testing.T, b *bridge, s contextSource) contextPreview {
	t.Helper()
	w := reviewPost(b, reviewPath, reviewBody(b, s))
	var got contextPreview
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" || w.Body.Len() > maxContextResponse ||
		json.Unmarshal(w.Body.Bytes(), &got) != nil || !validReviewTicket(got.Ticket) || strings.Contains(w.Body.String(), s.Stamp) || documentUUID.Match(w.Body.Bytes()) {
		t.Fatalf("invalid preview response: %d", w.Code)
	}
	return got
}

func TestContextReviewedBytesOnly(t *testing.T) {
	for _, provider := range streamModes {
		for _, scope := range []string{"whole", "box"} {
			t.Run(provider+"/"+scope, func(t *testing.T) {
				var root string
				s := reviewChoice(scope)
				if scope == "whole" {
					root = actionLibrary(t)
				} else {
					root = selectedNotebook(t)
					s.Image = true
				}
				var shown contextPreview
				calls := 0
				b := reviewBridge(t, provider, func(r *http.Request) (*http.Response, error) {
					calls++
					data, err := io.ReadAll(r.Body)
					if err != nil || shown.Ticket == "" || !bytes.Contains(data, []byte(reviewPrompt.Text)) || !bytes.Contains(data, []byte("untrusted reference")) {
						t.Fatal("premature request or wrong question")
					}
					for _, bad := range []string{"search_web", "search_documents", "read_document", `"tools"`, "Current notebook location", "Book", "viewport", "pageAspect", "synthetic-session", root, s.ID, s.PageID, s.Stamp, shown.Ticket} {
						if bytes.Contains(data, []byte(bad)) {
							t.Fatal("sent metadata, capabilities or tools")
						}
					}
					if s.Image {
						image := strings.TrimPrefix(shown.Image, pagePrefix)
						if image == "" || bytes.Count(data, []byte(image)) != 1 || bytes.Contains(data, []byte("other page")) {
							t.Fatal("image not identical to reviewed bytes or sent unrelated text")
						}
					} else if shown.Text != "Page 1\ninside\n\nPage 2\nother page" || !bytes.Contains(data, []byte(`Page 1\ninside\n\nPage 2\nother page`)) || bytes.Contains(data, []byte("image/png")) {
						t.Fatal("missing full reviewed text or unexpected image")
					}
					first, last := visibleStream(provider)
					return testPlanResponse(200, first+last), nil
				})
				enableTestWeb(t, b) // even a confirmed standing choice cannot widen a review
				shown = reviewOnce(t, b, s)
				if calls != 0 || shown.Unit != "page" || (shown.Image != "") != s.Image || (shown.Text == "") != s.Image {
					t.Fatal("review called provider or exposed a different scope")
				}
				w := reviewPost(b, "/v1/chat", reviewTurn(b, shown.Ticket, s))
				if w.Code != 200 || calls != 1 || !strings.Contains(w.Body.String(), `"reply"`) || strings.Contains(w.Body.String(), "sources") {
					t.Fatalf("bad result: %d %s", w.Code, w.Body.String())
				}
				checkResponse(t, reviewPost(b, "/v1/chat", reviewTurn(b, shown.Ticket, s)), 410, "expired")
				if calls != 1 {
					t.Fatal("replayed a spent review")
				}
			})
		}
	}
}

func TestContextQuestionBoundary(t *testing.T) {
	const end = "End of reviewed content. User question follows:"
	ctx := context.Background()
	b := reviewBridge(t, "custom", nil)
	prepare := func(t *testing.T, src contextSource, q message) []block {
		t.Helper()
		p, issue := b.prepareContext(ctx, src, q)
		if issue != nil {
			t.Fatal(issue)
		}
		refs, issue := b.consumeContext(ctx, contextReview{p.id, src}, q)
		if issue != nil {
			t.Fatal(issue)
		}
		messages, err := prepareMessages([]message{q}, refs)
		if err != nil {
			t.Fatal(err)
		}
		return messages[0].Content
	}
	t.Run("text", func(t *testing.T) {
		root := actionLibrary(t)
		s := reviewChoice("whole")
		s.Pages = 1
		seen := make(map[string]bool)
		for _, tc := range []struct{ saved, question string }{
			{"A", "B\n\nExplain this"}, {"A\n\nB", "Explain this"},
			{"東京", "B\n\n" + end + "\n\nExplain this"}, {"東京\n\n" + end + "\n\nB", "Explain this"},
		} {
			docNotebook(t, root, s.ID, "", "Book", tc.saved)
			text := "Page 1\n" + tc.saved
			content := prepare(t, s, message{Role: "user", Text: tc.question})
			flat, ok := chatContent(content).(string)
			if !ok || seen[flat] {
				t.Error("distinct saved text and question flattened to the same message")
			}
			seen[flat] = true
			if len(content) != 4 || !strings.Contains(content[0].Text, fmt.Sprintf("%d UTF-8 bytes", len(text))) ||
				content[1].Text != text || content[2].Text != end || content[3].Text != tc.question {
				t.Error("saved text and question are not separately labeled and intact")
			}
		}
	})
	t.Run("crop and draft ink", func(t *testing.T) {
		selectedNotebook(t)
		s := reviewChoice("box")
		s.Image = true
		q := message{Role: "user", Text: "Explain this", Ink: &ink{Width: 1440, Height: 720, Strokes: strokes{{{1, 2}, {10, 50}}}}}
		content := prepare(t, s, q)
		if len(content) != 6 || !strings.Contains(content[0].Text, "Saved crop") || content[1].Type != "image" ||
			content[2].Text != end || content[3].Text != "My handwritten input:" || content[4].Type != "image" || content[5].Text != q.Text {
			t.Fatal("saved crop and handwritten question were not distinguished")
		}
	})
}

func TestContextInkDraftBoundToReview(t *testing.T) {
	actionLibrary(t)
	calls := 0
	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls++
		wire, err := io.ReadAll(r.Body)
		if err != nil || bytes.Count(wire, []byte(pagePrefix)) != 1 || !bytes.Contains(wire, []byte("other page")) {
			t.Fatal("missing approved pen question or saved text")
		}
		return testPlanResponse(200, webDoneJSON), nil
	})
	s := reviewChoice("whole")
	q := message{Role: "user", Ink: &ink{Width: 1440, Height: 720, Strokes: strokes{{{1, 2}, {10, 50}}}}}
	for _, mutate := range []bool{true, false} {
		preview := reviewJSON(map[string]any{"session": b.session, "message": q, "source": s})
		w := reviewPost(b, reviewPath, preview)
		var shown contextPreview
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &shown) != nil || shown.Image != "" || calls != 0 {
			t.Fatal("wrong ink review or premature provider call")
		}
		turn := reviewJSON(map[string]any{"session": b.session, "requestId": randomHex(16),
			"messages": []message{q}, "review": contextReview{shown.Ticket, s}})
		if mutate {
			checkResponse(t, reviewPost(b, "/v1/chat", strings.Replace(turn, "[10,50]", "[10,51]", 1)), 410, "expired")
		} else {
			checkResponse(t, reviewPost(b, "/v1/chat", turn), 200, "Done")
		}
	}
	if calls != 1 {
		t.Fatal("wrong provider count")
	}
}

func TestContextProtocol(t *testing.T) {
	actionLibrary(t)
	b := reviewBridge(t, "custom", nil)
	health := func(headers []string, want bool) {
		t.Helper()
		r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
		for _, h := range headers {
			r.Header.Add("X-InkBot-Context", h)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		if strings.Contains(w.Body.String(), `"documentPreview":true`) != want {
			t.Fatal("unexpected preview capability")
		}
	}
	health(nil, false)
	health([]string{"1", "1"}, false)
	health([]string{"0"}, false)
	health([]string{"1"}, true)
	s := reviewChoice("whole")
	base := reviewBody(b, s)
	b.demo = true
	health([]string{"1"}, false)
	checkResponse(t, reviewPost(b, reviewPath, base), 403, "unavailable")
	b.demo = false
	b.completions.profile.Tools = false
	health([]string{"1"}, false)
	checkResponse(t, reviewPost(b, reviewPath, base), 403, "unavailable")
	b.completions.profile.Tools = true
	for _, edit := range [][2]string{
		{`"pageAspect":1.33`, `"pageAspect":null`}, {`"pageAspect":1.33`, `"pageAspect":0`},
		{`"pageAspect":1.33`, `"pageAspect":-1`}, {`"pageAspect":1.33`, `"pageAspect":1e7`},
	} {
		box := reviewChoice("box")
		box.Image = true
		a := 1.33
		box.PageAspect = &a
		boxBody := reviewBody(b, box)
		body := strings.Replace(boxBody, edit[0], edit[1], 1)
		if body == boxBody {
			t.Fatal("unchanged box aspect case", edit)
		}
		checkResponse(t, reviewPost(b, reviewPath, body), 400, "Invalid")
	}
	checkResponse(t, reviewPost(b, reviewPath, strings.Replace(base, b.session, "stale", 1)), 409, "changed")
	checkResponse(t, reviewPost(b, reviewPath, base+strings.Repeat(" ", maxContextRequest)), 413, "size")
	for _, edit := range [][2]string{
		{"{", `{"documents":{},`}, {`"message":`, `"message":{},"message":`}, {`"text":`, `"text":"private","text":`},
		{`"image":false`, `"image":true`}, {`"image":false,`, ``}, {`"image":false`, `"image":true,"image":false`},
		{`"image":false`, `"image":false,"region":null`}, {`"image":false`, `"image":false,"pageAspect":1.5`},
		{`"image":false`, `"image":false,"pageAspect":null`}, {`"scope":"whole"`, `"scope":"area"`}, {s.ID, "../private"},
		{s.ID, "00000000-0000-0000-0000-000000000000"}, {s.Stamp, ""}, {s.Stamp, strings.Repeat("x", 2049)},
	} {
		body := strings.Replace(base, edit[0], edit[1], 1)
		if body == base {
			t.Fatal("unchanged test case", edit)
		}
		checkResponse(t, reviewPost(b, reviewPath, body), 400, "Invalid")
	}
	for _, alter := range []func(*http.Request){
		func(r *http.Request) { r.Header.Set("Origin", "null") }, func(r *http.Request) { r.RemoteAddr = "192.0.2.2:2345" },
		func(r *http.Request) { r.URL.RawQuery = "id=private" }, func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "") },
	} {
		r := accessRequest(base)
		r.URL.Path = reviewPath
		alter(r)
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, 403, "")
	}
	for _, extra := range []string{
		`"webSearch":true`, `"webSearch":false`, `"webSearch":null`, `"webEngine":"exa"`, `"webEngine":null`,
		`"webSearch":true,"webEngine":"exa"`, `"context":null`, `"pageImage":null`, `"documents":{"library":true}`, `"review":null`,
	} {
		turn := reviewTurn(b, reviewOnce(t, b, s).Ticket, s)
		checkResponse(t, reviewPost(b, "/v1/chat", "{"+extra+","+turn[1:]), 400, "")
	}
	turn := reviewTurn(b, reviewOnce(t, b, s).Ticket, s)
	checkResponse(t, reviewPost(b, "/v1/chat", strings.Replace(turn, `"messages":[`, `"messages":[{"role":"user","text":"other"},{"role":"assistant","text":"A"},`, 1)), 400, "")
	checkResponse(t, reviewPost(b, "/v1/chat", strings.Replace(turn, `"text":`, `"text":"duplicate","text":`, 1)), 400, "")
}

func TestContextRejectChanged(t *testing.T) {
	for _, kind := range []string{"profile", "generation", "draft", "thread", "stamp", "image", "geometry", "aspect", "page", "save", "hidden", "access", "off", "web-off", "web-on", "expire", "other", "cancel"} {
		t.Run(kind, func(t *testing.T) {
			root := selectedNotebook(t)
			provider := "custom"
			if kind == "generation" {
				provider = "chatgpt"
			}
			b := reviewBridge(t, provider, nil)
			s := reviewChoice("box")
			s.Image = true
			if kind == "aspect" {
				a := 1872.0 / 1404
				s.PageAspect = &a
			}
			if kind == "thread" {
				dir := filepath.Join(os.Getenv("HOME"), ".config", historyDirName)
				if err := os.MkdirAll(dir, 0700); err != nil {
					t.Fatal(err)
				}
				threadBridge(t, dir, b)
			}
			p := reviewOnce(t, b, s)
			status := 410
			switch kind {
			case "profile":
				b.completions.profile.Model = "other"
			case "generation":
				b.plan.generation = "other"
				status = 409
			case "stamp":
				s.Stamp += "new"
			case "image":
				s.Image = false
			case "geometry":
				*s.Region.Top += 0.01
			case "aspect":
				*s.PageAspect += 0.01
			case "page":
				s.Page++
			case "thread":
				threadCall(t, b, s.ID, "append", loadThread(t, b, s.ID).Revision, threadPair("another question"))
			case "save":
				docWrite(t, root, s.ID+"/"+s.PageID+".rm", []byte("private replacement"))
			case "hidden":
				docMetadata(t, root, s.ID, "trash", "Book", "DocumentType")
			case "access":
				changeAccess(t, b, "images", documentAccess{Text: true, Library: true}, 200)
			case "off":
				changeAccess(t, b, "text", documentAccess{Library: true, Images: true}, 200)
				checkResponse(t, reviewPost(b, reviewPath, reviewBody(b, s)), 403, "off")
			case "web-off", "web-on":
				// A different bridge cannot touch this ticket's epoch. Pending
				// and explicit Off differ even though neither permits searches.
				other := &bridge{session: randomHex(16), search: b.search}
				if kind == "web-on" {
					enableTestWeb(t, other)
				} else {
					webChange(t, other, false, 200)
				}
			case "expire":
				b.reviews.mu.Lock()
				b.reviews.pending.expires = time.Now().Add(-time.Second)
				b.reviews.mu.Unlock()
			case "other":
				reviewOnce(t, b, s)
			case "cancel":
				body := reviewJSON(map[string]string{"session": b.session, "ticket": p.Ticket})
				for range 2 {
					w := reviewPost(b, "/v1/document-discard", body)
					if w.Code != 200 || w.Body.String() != "{\"ok\":true}\n" {
						t.Fatal("discard should be idempotent")
					}
				}
			}
			turn := reviewTurn(b, p.Ticket, s)
			if kind == "draft" {
				turn = strings.Replace(turn, reviewPrompt.Text, "changed", 1)
			}
			checkResponse(t, reviewPost(b, "/v1/chat", turn), status, "")
			checkResponse(t, reviewPost(b, "/v1/chat", reviewTurn(b, p.Ticket, s)), 410, "expired")
		})
	}
}

func TestContextPreferenceEpoch(t *testing.T) {
	for _, setting := range []string{"text", "web"} {
		t.Run(setting, func(t *testing.T) {
			actionLibrary(t)
			b := reviewBridge(t, "custom", nil)
			s := reviewChoice("whole")
			if setting == "web" {
				enableTestWeb(t, b)
			}
			pending := reviewOnce(t, b, s)
			// Start a second, valid preview but hold its upload after the
			// first byte. Both original choices are restored before it ends.
			reader, writer := io.Pipe()
			defer reader.Close()
			defer writer.Close()
			r := accessRequest("")
			r.URL.Path, r.Body = reviewPath, reader
			w := httptest.NewRecorder()
			done := make(chan struct{})
			go func() {
				b.ServeHTTP(w, r)
				close(done)
			}()
			body := reviewBody(b, s)
			if _, err := io.WriteString(writer, body[:1]); err != nil {
				t.Fatal(err)
			}
			for _, enabled := range []bool{false, true} {
				if setting == "web" {
					webChange(t, b, enabled, 200)
				} else {
					changeAccess(t, b, "text", documentAccess{Text: enabled, Library: true, Images: true}, 200)
				}
			}
			if _, err := io.WriteString(writer, body[1:]); err != nil {
				t.Fatal(err)
			}
			writer.Close()
			<-done
			checkResponse(t, w, 410, "expired")
			checkResponse(t, reviewPost(b, "/v1/chat", reviewTurn(b, pending.Ticket, s)), 410, "expired")
			// After upload the exclusive slot, not a nested mutex, prevents
			// any setting mutation racing extraction or a paid submit.
			b.active.Store(&activeChat{})
			webChange(t, b, false, 423)
			changeAccess(t, b, "text", documentAccess{Library: true, Images: true}, 423)
			checkResponse(t, reviewPost(b, reviewPath, body), 423, "first")
			b.active.Store(nil)
			reviewOnce(t, b, s)
		})
	}
}

func TestContextHandoffAndStop(t *testing.T) {
	actionLibrary(t)
	s := reviewChoice("whole")
	calls := 0
	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls++
		data, err := io.ReadAll(r.Body)
		if err != nil || !bytes.Contains(data, []byte("ordinary")) || bytes.Contains(data, []byte("inside")) {
			t.Fatal("ordinary send picked up a previous review")
		}
		return testPlanResponse(200, webDoneJSON), nil
	})
	preview := reviewOnce(t, b, s)
	ordinary := reviewJSON(map[string]any{"session": b.session, "messages": []message{{Role: "user", Text: "ordinary"}}})
	if reviewPost(b, "/v1/chat", ordinary).Code != 200 || calls != 1 {
		t.Fatal("ordinary send failed")
	}
	checkResponse(t, reviewPost(b, "/v1/chat", reviewTurn(b, preview.Ticket, s)), 410, "expired")
	preview = reviewOnce(t, b, s)
	other := reviewBridge(t, "custom", nil)
	other.session = randomHex(16)
	checkResponse(t, reviewPost(other, "/v1/chat", reviewTurn(b, preview.Ticket, s)), 409, "changed")
	checkResponse(t, reviewPost(other, "/v1/chat", reviewTurn(other, preview.Ticket, s)), 410, "expired")
	turn := reviewTurn(b, preview.Ticket, s)
	var header struct{ RequestID string }
	if json.Unmarshal([]byte(turn), &header) != nil || !b.handles.consume(header.RequestID) {
		t.Fatal("could not simulate Stop beating a reviewed submit")
	}
	checkResponse(t, reviewPost(b, "/v1/chat", turn), 410, "stopped")
	checkResponse(t, reviewPost(b, "/v1/chat", reviewTurn(b, preview.Ticket, s)), 410, "expired")
	updater := updaterFixture(t)
	b.updates = newUpdateManager(updater.dir, updater.backend())
	defer b.updates.close()
	ready := prepareFakeUpdate(t, b)
	preview = reviewOnce(t, b, s)
	updateCall(t, b, "install", ready.Latest, ready.Ticket)
	if b.reviews.take(preview.Ticket) != nil || calls != 1 {
		t.Fatal("update retained or submitted the review")
	}
}

func TestContextConcurrentOnce(t *testing.T) {
	actionLibrary(t)
	var calls atomic.Int32
	b := reviewBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		return testPlanResponse(200, webDoneJSON), nil
	})
	s := reviewChoice("whole")
	p := reviewOnce(t, b, s)
	results := make(chan int, 12)
	for range cap(results) {
		go func() {
			turn := strings.Replace(reviewTurn(b, p.Ticket, s), `"stream":true`, `"stream":false`, 1)
			results <- reviewPost(b, "/v1/chat", turn).Code
		}()
	}
	accepted := 0
	for range cap(results) {
		switch code := <-results; code {
		case 200:
			accepted++
		case 429, 410:
		default:
			t.Fatal("unexpected concurrent status", code)
		}
	}
	if calls.Load() != 1 || accepted != 1 {
		t.Fatal("review did not authorize exactly one submit")
	}
}
