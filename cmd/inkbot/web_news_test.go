package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"
)

func webStatusPost(b *bridge, body string, versions ...string) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/chat", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	for _, version := range versions {
		r.Header.Add("X-InkBot-Web-Status", version)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

// Web On grants a tool, not a result. Exercise both provider encodings and
// the actual bounded DuckDuckGo HTTP parser without sending a live query.
func TestOpenRouterWebNews(t *testing.T) {
	for _, mode := range []string{"json", "stream"} {
		for _, tc := range []struct {
			name, status, toolText string
			requests, searches     int
		}{
			{"prose only", "unused", "", 1, 0},
			{"rejected query", "rejected", "public search terms", 2, 0},
			{"challenge", "unavailable", "DuckDuckGo did not return a usable response", 2, 1},
			{"challenge HTML", "unavailable", "DuckDuckGo did not return a usable response", 2, 1},
			{"empty", "empty", "no results", 2, 1},
			{"results", "", "example.org/space", 2, 1},
			{"off", "", "", 1, 0},
			{"provider denied", "", "", 1, 0},
			{"no endpoint", "", "", 1, 0},
			{"no route", "", "", 1, 0},
		} {
			t.Run(mode+"/"+tc.name, func(t *testing.T) {
				t.Setenv("HOME", t.TempDir())
				stream, enabled := mode == "stream", tc.name != "off"
				requests, searches := 0, 0
				providerError := map[string]int{"provider denied": 403, "no endpoint": 404, "no route": 503}[tc.name]
				const model = "example/space:free"
				const question = "Please search the web for today's space news."
				const query = "space headlines"
				const prose = "I cannot check live news."
				b := streamBridge(t, "openrouter", func(r *http.Request) (*http.Response, error) {
					requests++
					raw, err := io.ReadAll(r.Body)
					wire := string(raw)
					if err != nil || !strings.Contains(wire, question) || strings.Contains(wire, "webStatus") || r.Header.Get("X-InkBot-Web-Status") != "" ||
						strings.Contains(wire, `"name":"search_web"`) != enabled || strings.Contains(wire, `"tool_choice"`) {
						t.Fatal("changed the user message, forced a call, leaked local protocol or sent the wrong tools")
					}
					if strings.Contains(wire, `"provider":{"require_parameters":true}`) != enabled ||
						strings.Contains(wire, "tablet clock reports") != enabled ||
						!strings.Contains(wire, `"model":"`+model+`"`) || strings.Contains(wire, `"models":`) || strings.Contains(wire, `"plugins":`) ||
						r.Header.Get("Authorization") != "Bearer synthetic-fixture" {
						t.Error("missing Web route constraint or changed model/credentials")
					}
					if providerError != 0 {
						return testPlanResponse(providerError, "private diagnostic"), nil
					}
					if requests == 1 && tc.requests > 1 {
						call, terms := webCallJSON, query
						if stream {
							call = webToolStream("openrouter")
						}
						if tc.name == "rejected query" {
							terms = "/home/root/private"
						}
						return testPlanResponse(200, strings.Replace(call, "cloud types", terms, 1)), nil
					}
					if requests != tc.requests || searches != tc.searches || !strings.Contains(wire, tc.toolText) || strings.Contains(wire, "private diagnostic") {
						t.Fatal("unexpected follow-up or raw search response")
					}
					if stream {
						return testPlanResponse(200, responsesData(`{"choices":[{"delta":{"content":"`+prose+`"}}]}`)+completionStop+completionUsage("openrouter", "stop")+completionDone), nil
					}
					return testPlanResponse(200, strings.Replace(webDoneJSON, "Done.", prose, 1)), nil
				})
				b.completions.profile.Tools = true
				b.completions.profile.Model, b.completions.profile.APIKey = model, "synthetic-fixture"
				if !enabled && !b.web.save(false) {
					t.Fatal("failed to turn off Web")
				}
				b.search = func(ctx context.Context, terms string) ([]webResult, error) {
					if tc.searches == 0 || terms != query || requests != 1 {
						t.Fatal("searched without a permitted tool call")
					}
					return searchWebWith(ctx, terms, webRoundTrip(func(r *http.Request) (*http.Response, error) {
						searches++
						if r.ParseForm() != nil || len(r.PostForm) != 1 || !slices.Equal(r.PostForm["q"], []string{query}) || r.Header.Get("Authorization") != "" {
							t.Fatal("search included more than model-written terms")
						}
						switch tc.name {
						case "results":
							return webReply(webPage(webHit("https://example.org/space", "Launch", "Synthetic report"))), nil
						case "empty":
							return webReply(webPage(`<div class="no-results">No matches</div>`)), nil
						case "challenge HTML":
							return webReply(webPage(`<form id="challenge-form">private diagnostic</form>`)), nil
						default:
							resp := webReply("private diagnostic")
							resp.StatusCode = http.StatusAccepted
							return resp, nil
						}
					}))
				}
				body, _ := json.Marshal(map[string]any{"session": b.session, "webSearch": enabled, "stream": stream,
					"messages": []message{{Role: "user", Text: "private history"}, {Role: "assistant", Text: "earlier reply"}, {Role: "user", Text: question}}})
				w := webStatusPost(b, string(body), "1")
				lines := strings.Split(strings.TrimSpace(w.Body.String()), "\n")
				var end streamEvent
				if json.Unmarshal([]byte(lines[len(lines)-1]), &end) != nil || requests != tc.requests || searches != tc.searches || end.WebStatus != tc.status ||
					strings.Contains(w.Body.String(), "private") || strings.Contains(w.Body.String(), query) {
					t.Fatalf("wrong local outcome: %d model requests, %d searches, status %q", requests, searches, end.WebStatus)
				}
				if providerError != 0 {
					if end.Error == "" || end.Reply != "" || (stream && end.Status != providerError) || (!stream && w.Code != providerError) {
						t.Fatal("provider error misreported as Web outcome")
					}
					if route := strings.Contains(end.Error, "OpenRouter") && strings.Contains(end.Error, "tool") && strings.Contains(end.Error, "Web"); route != (providerError != 403) {
						t.Fatal("actionable tool-route error missing or incorrectly shown for authorization denial")
					}
					return
				}
				var sources []string
				if tc.name == "results" {
					sources = []string{"Web · Launch · example.org"}
				}
				if w.Code != 200 || end.Reply != prose || !slices.Equal(end.Sources, sources) {
					t.Fatal("changed model reply or invented web credits")
				}
			})
		}
	}
}

func TestWebOutcomeNeedsNegotiation(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := streamBridge(t, "openrouter", func(*http.Request) (*http.Response, error) { return testPlanResponse(200, webDoneJSON), nil })
	b.completions.profile.Tools = true
	b.search = func(context.Context, string) ([]webResult, error) { t.Fatal("unexpected search"); return nil, nil }
	for _, versions := range [][]string{nil, {"0"}, {"1", "1"}, {"true"}} {
		if w := webStatusPost(b, webChat, versions...); w.Body.String() != webDoneReply {
			t.Fatal("old client received an unnegotiated Web status")
		}
	}
	if w := webStatusPost(b, strings.Replace(webChat, `"webSearch":true,`, "", 1), "1"); w.Body.String() != webDoneReply {
		t.Fatal("a status header is not a grant")
	}
	if w := webStatusPost(b, webChat, "1"); w.Body.String() != `{"reply":"Done.","webStatus":"unused"}`+"\n" {
		t.Fatal("no-call answer was indistinguishable from unavailable search")
	}
}

func TestWebRoutingScope(t *testing.T) {
	plain := strings.Replace(webChat, `"webSearch":true,`, "", 1)
	for _, tc := range []struct{ provider, kind string }{
		{"openrouter", "legacy"}, {"openrouter", "duplicate header"}, {"openrouter", "documents"}, {"openrouter", "no tools"},
		{"openrouter", "off"}, {"openai", "web"}, {"custom", "web"},
	} {
		t.Run(tc.provider+"/"+tc.kind, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			body, header := webChat, []string{"1"}
			switch tc.kind {
			case "legacy":
				header = nil
			case "duplicate header":
				header = []string{"1", "1"}
			case "no tools", "off":
				body = plain
			case "documents":
				if runtime.GOOS != "linux" {
					t.Skip("document access is Linux only")
				}
				if err := os.MkdirAll(filepath.Join(home, defaultLibraryRoot), 0700); err != nil {
					t.Fatal(err)
				}
				body = strings.Replace(plain, "{", `{"documents":{"library":true},`, 1)
			}
			calls := 0
			b := streamBridge(t, tc.provider, func(r *http.Request) (*http.Response, error) {
				calls++
				raw, err := io.ReadAll(r.Body)
				wire := string(raw)
				web := body == webChat
				if err != nil || strings.Contains(wire, `"provider":`) || strings.Contains(wire, `"search_web"`) != web ||
					strings.Contains(wire, `"read_document"`) != (tc.kind == "documents") || strings.Contains(wire, "tablet clock reports") != web {
					t.Fatal("Web-only routing, date or tool options leaked between profiles or ordinary requests")
				}
				return testPlanResponse(404, "private diagnostic"), nil
			})
			b.search = func(context.Context, string) ([]webResult, error) { t.Fatal("unexpected search"); return nil, nil }
			b.completions.profile.Tools = tc.kind != "no tools"
			if tc.kind == "no tools" {
				checkResponse(t, webStatusPost(b, webChat, "1"), 403, "Web")
			}
			checkResponse(t, webStatusPost(b, body, header...), 404, "Model or endpoint")
			if calls != 1 {
				t.Fatal("replayed or billed a disallowed turn")
			}
		})
	}
}

func TestWebToolNoRetryAfterUnavailable(t *testing.T) {
	calls := 0
	web := webTool{sources: &documentTools{}, search: func(context.Context, string) ([]webResult, error) { calls++; return nil, errWebUnavailable }}
	for _, terms := range []string{webArgs, `{"query":"new terms"}`} {
		if got := web.call(context.Background(), json.RawMessage(terms)); len(got) != 1 || !strings.Contains(got[0].Text, "unavailable") {
			t.Fatal("missing fixed search failure")
		}
	}
	if calls != 1 || web.sources.webStatus != "unavailable" {
		t.Fatal("continued searching after an unavailable response")
	}
}

func TestWebSearchOutcomeTransitions(t *testing.T) {
	for _, initial := range []string{"unused", ""} { // negotiated and legacy clients
		docs := &documentTools{shared: make(map[documentSource]bool), webStatus: initial}
		web := webTool{sources: docs, search: func(_ context.Context, query string) ([]webResult, error) {
			if query == "empty" {
				return nil, nil
			}
			return []webResult{toolWebResult()}, nil
		}}
		web.call(context.Background(), json.RawMessage(`{"query":"/home/root/private"}`))
		if web.calls != 0 || (initial == "unused" && docs.webStatus != "rejected") || (initial == "" && docs.webStatus != "") {
			t.Fatal("rejected query leaked or received the wrong status")
		}
		web.call(context.Background(), json.RawMessage(`{"query":"empty"}`))
		if web.calls != 1 || docs.webStatus != "empty" {
			t.Fatal("no-result notice missing")
		}
		web.call(context.Background(), json.RawMessage(webArgs))
		if web.calls != 2 || docs.webStatus != "" || len(docs.labels) != 1 {
			t.Fatal("stale notice after a successful query")
		}
	}
}

func TestWebPromptFreshness(t *testing.T) {
	day := time.Now().Format(time.DateOnly)
	var turn modelTurn
	if strings.Contains(turn.prompt(), day) || strings.Contains(turn.prompt(), "search_web") {
		t.Fatal("Web Off included search context")
	}
	turn.grant.web = func(context.Context, json.RawMessage) []block { t.Fatal("speculative search"); return nil }
	first := turn.prompt()
	if !strings.Contains(first, day) && !strings.Contains(first, time.Now().Format(time.DateOnly)) {
		t.Fatal("no tablet date for today's news")
	}
	for _, term := range []string{"search_web", "news", "private", "never", "untrusted", "date"} {
		if !strings.Contains(first, term) {
			t.Fatalf("missing freshness or privacy instruction: %q", term)
		}
	}
	if turn.prompt() != first {
		t.Fatal("date changed between tool rounds")
	}
}
