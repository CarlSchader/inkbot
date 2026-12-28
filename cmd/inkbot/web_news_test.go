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
// the actual bounded Exa MCP parser without sending a live query.
func TestOpenRouterWebNews(t *testing.T) {
	for _, mode := range []string{"json", "stream"} {
		for _, tc := range []struct {
			name, status, toolText string
			requests, searches     int
		}{
			{"prose only", "unused", "", 1, 0},
			{"rejected query", "rejected", "public search terms", 2, 0},
			{"rejected freshness", "rejected", "day, week or month", 2, 0},
			{"rate limit", "limited", "Exa rate limit reached", 2, 1},
			{"rate limit meta", "limited", "Exa rate limit reached", 2, 1},
			{"denied", "denied", "Exa access denied", 2, 1},
			{"unavailable", "unavailable", "Exa did not return a usable response", 2, 1},
			{"empty", "empty", "no results", 2, 1},
			{"results", "", `\"publishedDate\":\"2026-01-02\"`, 2, 1},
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
						strings.Contains(wire, `"name":"search_web"`) != enabled || strings.Contains(wire, `"tool_choice"`) || strings.Contains(wire, "DuckDuckGo") {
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
						call := webCallJSON
						if stream {
							call = webToolStream("openrouter")
						}
						args := `{\"query\":\"` + query + `\"}`
						switch tc.name {
						case "rejected query":
							args = `{\"query\":\"/home/root/private\"}`
						case "rejected freshness":
							args = `{\"query\":\"` + query + `\",\"freshness\":\"hour\"}`
						case "results":
							args = `{\"query\":\"` + query + `\",\"freshness\":\"day\"}`
						}
						return testPlanResponse(200, strings.Replace(call, `{\"query\":\"cloud types\"}`, args, 1)), nil
					}
					if requests != tc.requests || searches != tc.searches || !strings.Contains(wire, tc.toolText) || strings.Contains(wire, "private diagnostic") {
						t.Fatal("unexpected follow-up or raw search response")
					}
					if tc.name == "results" && !strings.Contains(wire, "example.org/space") {
						t.Fatal("missing result reference")
					}
					if stream {
						return testPlanResponse(200, responsesData(`{"choices":[{"delta":{"content":"`+prose+`"}}]}`)+completionStop+completionUsage("openrouter", "stop")+completionDone), nil
					}
					return testPlanResponse(200, strings.Replace(webDoneJSON, "Done.", prose, 1)), nil
				})
				b.completions.profile.Tools = true
				b.completions.profile.Model, b.completions.profile.APIKey = model, "synthetic-fixture"
				b.search = func(ctx context.Context, terms, start string) ([]webResult, error) {
					if tc.searches == 0 || terms != query || requests != 1 || (tc.name == "results") != (start != "") {
						t.Fatal("searched without a permitted tool call")
					}
					return searchExaWith(ctx, terms, start, webRoundTrip(func(r *http.Request) (*http.Response, error) {
						searches++
						raw, err := io.ReadAll(r.Body)
						if err != nil || r.URL.String() != exaURL || r.Header.Get("Authorization") != "" || !strings.Contains(string(raw), `"query":"`+query+`"`) ||
							(start != "" && !strings.Contains(string(raw), `"startPublishedDate":"`+start+`T00:00:00Z"`)) {
							t.Fatal("search included more than model-written terms or wrong date filter")
						}
						switch tc.name {
						case "results":
							return exaReply(`{"results":[{"title":"Launch","url":"https://example.org/space","publishedDate":"2026-01-02","highlights":["Synthetic report"]}]}`), nil
						case "empty":
							return exaReply(`{"results":[]}`), nil
						case "rate limit":
							resp := exaHTTP("application/json", "private diagnostic")
							resp.StatusCode = http.StatusTooManyRequests
							return resp, nil
						case "rate limit meta":
							return exaHTTP("application/json", `{"jsonrpc":"2.0","id":1,"result":{"_meta":{"ai.exa/rateLimited":true},"content":[{"type":"text","text":"private diagnostic"}]}}`), nil
						case "denied":
							resp := exaHTTP("application/json", "private diagnostic")
							resp.StatusCode = http.StatusForbidden
							return resp, nil
						default:
							return exaHTTP("application/json", `{"jsonrpc":"2.0","id":1,"result":{"isError":true,"content":[{"type":"text","text":"private diagnostic"}]}}`), nil
						}
					}))
				}
				if enabled {
					enableTestWeb(t, b)
				} else {
					webChange(t, b, false, 200)
				}
				payload := map[string]any{"session": b.session, "webSearch": enabled, "stream": stream,
					"messages": []message{{Role: "user", Text: "private history"}, {Role: "assistant", Text: "earlier reply"}, {Role: "user", Text: question}}}
				if enabled {
					payload["webEngine"] = "exa"
				}
				body, _ := json.Marshal(payload)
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
					sources = []string{"Web · 2026-01-02 · Launch · example.org"}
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
	b.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("unexpected search")
		return nil, nil
	}
	enableTestWeb(t, b)
	for _, versions := range [][]string{nil, {"0"}, {"1", "1"}, {"true"}} {
		if w := webStatusPost(b, webChat, versions...); w.Body.String() != webDoneReply {
			t.Fatal("old client received an unnegotiated Web status")
		}
	}
	if w := webStatusPost(b, strings.Replace(webChat, webGrantJSON, "", 1), "1"); w.Body.String() != webDoneReply {
		t.Fatal("a status header is not a grant")
	}
	if w := webStatusPost(b, webChat, "1"); w.Body.String() != `{"reply":"Done.","webStatus":"unused"}`+"\n" {
		t.Fatal("no-call answer was indistinguishable from unavailable search")
	}
	// Non-negotiated callers still receive generic unavailable, not limited/denied.
	for _, err := range []error{errExaLimited, errExaDenied} {
		calls := 0
		legacy := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) {
			calls++
			if calls == 1 {
				return testPlanResponse(200, webCallJSON), nil
			}
			return testPlanResponse(200, webDoneJSON), nil
		})
		legacy.completions.profile.Tools = true
		legacy.search = func(context.Context, string, string) ([]webResult, error) { return nil, err }
		if w := webStatusPost(legacy, webChat); w.Code != 200 || w.Body.String() != `{"reply":"Done.","webStatus":"unavailable"}`+"\n" {
			t.Fatal("unnegotiated caller received a newer Exa status", w.Body.String())
		}
	}
}

func TestWebRoutingScope(t *testing.T) {
	plain := strings.Replace(webChat, webGrantJSON, "", 1)
	for _, tc := range []struct{ provider, kind string }{
		{"openrouter", "legacy"}, {"openrouter", "duplicate header"}, {"openrouter", "documents"}, {"openrouter", "no tools"},
		{"openrouter", "off"}, {"openrouter", "pending"}, {"openrouter", "missing engine"}, {"openrouter", "wrong engine"},
		{"openai", "web"}, {"custom", "web"},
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
			case "no tools", "off", "pending", "missing engine", "wrong engine":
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
			b.search = func(context.Context, string, string) ([]webResult, error) {
				t.Fatal("unexpected search")
				return nil, nil
			}
			b.completions.profile.Tools = tc.kind != "no tools"
			switch tc.kind {
			case "no tools", "pending":
				checkResponse(t, webStatusPost(b, webChat, "1"), 403, "Web")
			case "off":
				webChange(t, b, false, 200)
				checkResponse(t, webStatusPost(b, webChat, "1"), 403, "Web")
			case "missing engine":
				enableTestWeb(t, b)
				checkResponse(t, webStatusPost(b, strings.Replace(webChat, webGrantJSON, `"webSearch":true,`, 1), "1"), 403, "Web")
			case "wrong engine":
				enableTestWeb(t, b)
				checkResponse(t, webStatusPost(b, strings.Replace(webChat, `"exa"`, `"duckduckgo"`, 1), "1"), 403, "Web")
			case "legacy", "duplicate header", "web":
				enableTestWeb(t, b)
			}
			checkResponse(t, webStatusPost(b, body, header...), 404, "Model or endpoint")
			if calls != 1 {
				t.Fatal("replayed or billed a disallowed turn")
			}
		})
	}
}

func TestWebToolNoRetryAfterUnavailable(t *testing.T) {
	for _, tc := range []struct {
		name, initial, want, text string
		err                       error
	}{
		{"unavailable", "unused", "unavailable", "unavailable", errWebUnavailable},
		{"limited", "unused", "limited", "rate limit", errExaLimited},
		{"denied", "unused", "denied", "access denied", errExaDenied},
		{"legacy limited", "", "unavailable", "unavailable", errExaLimited},
		{"legacy denied", "", "unavailable", "unavailable", errExaDenied},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			web := webTool{sources: &documentTools{webStatus: tc.initial}, search: func(context.Context, string, string) ([]webResult, error) {
				calls++
				return nil, tc.err
			}}
			for _, terms := range []string{webArgs, `{"query":"new terms"}`} {
				if got := web.call(context.Background(), json.RawMessage(terms), time.Now()); len(got) != 1 || !strings.Contains(got[0].Text, tc.text) {
					t.Fatal("missing fixed search failure")
				}
			}
			if calls != 1 || web.sources.webStatus != tc.want {
				t.Fatal("continued searching or lost failure status after an error")
			}
		})
	}
	// A later failure keeps earlier credits without retrying after latching.
	calls := 0
	docs := &documentTools{shared: make(map[documentSource]bool), webStatus: "unused"}
	web := webTool{sources: docs, search: func(context.Context, string, string) ([]webResult, error) {
		calls++
		if calls == 1 {
			return []webResult{toolWebResult()}, nil
		}
		return nil, errExaDenied
	}}
	web.call(context.Background(), json.RawMessage(webArgs), time.Now())
	web.call(context.Background(), json.RawMessage(`{"query":"follow up"}`), time.Now())
	web.call(context.Background(), json.RawMessage(`{"query":"never sent"}`), time.Now())
	if calls != 2 || docs.webStatus != "denied" || !slices.Equal(docs.labels, []string{"Web · Clouds · example.org"}) {
		t.Fatal("lost earlier credit or retried after denied")
	}
}

func TestWebSearchOutcomeTransitions(t *testing.T) {
	for _, initial := range []string{"unused", ""} { // negotiated and legacy clients
		docs := &documentTools{shared: make(map[documentSource]bool), webStatus: initial}
		web := webTool{sources: docs, search: func(_ context.Context, query, _ string) ([]webResult, error) {
			if query == "empty" {
				return nil, nil
			}
			return []webResult{toolWebResult()}, nil
		}}
		today := time.Now()
		web.call(context.Background(), json.RawMessage(`{"query":"/home/root/private"}`), today)
		if web.calls != 0 || (initial == "unused" && docs.webStatus != "rejected") || (initial == "" && docs.webStatus != "") {
			t.Fatal("rejected query leaked or received the wrong status")
		}
		web.call(context.Background(), json.RawMessage(`{"query":"ok","freshness":"invalid"}`), today)
		if web.calls != 0 || (initial == "unused" && docs.webStatus != "rejected") || (initial == "" && docs.webStatus != "") {
			t.Fatal("rejected freshness leaked or received the wrong status")
		}
		web.call(context.Background(), json.RawMessage(`{"query":"empty"}`), today)
		if web.calls != 1 || docs.webStatus != "empty" {
			t.Fatal("no-result notice missing")
		}
		web.call(context.Background(), json.RawMessage(webArgs), today)
		if web.calls != 2 || docs.webStatus != "" || len(docs.labels) != 1 {
			t.Fatal("stale notice after a successful query")
		}
	}
}

func TestWebPromptFreshness(t *testing.T) {
	day := time.Now().Format(time.DateOnly)
	var turn modelTurn
	if strings.Contains(turn.prompt(), day) || strings.Contains(turn.prompt(), "search_web") || strings.Contains(turn.prompt(), "Exa") {
		t.Fatal("Web Off included search context")
	}
	turn.grant.web = func(context.Context, json.RawMessage, time.Time) []block { t.Fatal("speculative search"); return nil }
	first := turn.prompt()
	if !strings.Contains(first, day) && !strings.Contains(first, time.Now().Format(time.DateOnly)) {
		t.Fatal("no tablet date for today's news")
	}
	for _, term := range []string{"Exa", "search_web", "news", "Do not rely on memory", "freshness=day", "freshness=week", "publishedDate", "Respect requests not to search", "private", "never", "untrusted"} {
		if !strings.Contains(first, term) {
			t.Fatalf("missing freshness or privacy instruction: %q", term)
		}
	}
	if strings.Contains(first, "DuckDuckGo") || turn.prompt() != first {
		t.Fatal("stale provider name or date changed between tool rounds")
	}
}
