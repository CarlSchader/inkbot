package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

const (
	webGrantJSON = `"webSearch":true,"webEngine":"exa",`
	webChat      = `{"session":"synthetic-session",` + webGrantJSON + `"messages":[{"role":"user","text":"private question"}]}`
	webArgs      = `{"query":"cloud types"}`
	webCallJSON  = `{"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[{"id":"one","type":"function","function":{"name":"search_web","arguments":"{\"query\":\"cloud types\"}"}}]}}]}`
	webDoneJSON  = `{"choices":[{"message":{"role":"assistant","content":"Done."}}]}`
)

func toolWebResult() webResult {
	return webResult{Title: "Clouds", URL: "https://example.org/weather", Snippet: "Reference data only"}
}

func webToolStream(provider string) string {
	switch provider {
	case "anthropic":
		return claudeStart + responsesData(`{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"one","name":"search_web","input":{}}}`) +
			responsesData(`{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"cloud types\"}"}}`) + claudeClose +
			responsesData(`{"type":"message_delta","delta":{"stop_reason":"tool_use"}}`) + responsesData(`{"type":"message_stop"}`)
	case "chatgpt":
		return responsesData(`{"type":"response.output_item.done","item":{"type":"function_call","namespace":"inkbot","call_id":"one","name":"search_web","arguments":"{\"query\":\"cloud types\"}"}}`) + responsesDone
	default:
		return responsesData(`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"one","type":"function","function":{"name":"search_web","arguments":"{\"query\":\"cloud types\"}"}}]}}]}`) +
			responsesData(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`) + completionDone
	}
}

// All provider and search transports are injected. No notebook or key is
// required to opt into a web-only question, even on a custom model server.
func TestWebToolProviderWire(t *testing.T) {
	for _, provider := range streamModes {
		t.Run(provider, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			calls, searches := 0, 0
			b := streamBridge(t, provider, func(r *http.Request) (*http.Response, error) {
				calls++
				raw, err := io.ReadAll(r.Body)
				wire := string(raw)
				if err != nil || !strings.Contains(wire, `"name":"search_web"`) || !strings.Contains(wire, "Exa receives") || !strings.Contains(wire, "Search Exa") ||
					!strings.Contains(wire, `"enum":["day","week","month"]`) || !strings.Contains(wire, `"required":["query"]`) ||
					strings.Contains(wire, "DuckDuckGo") || strings.Contains(wire, "read_document") || strings.Contains(wire, "search_documents") ||
					strings.Contains(wire, "webSearch") || strings.Contains(wire, "webEngine") {
					t.Fatal("incorrect web-only scope")
				}
				if provider == "chatgpt" && !strings.Contains(wire, `"type":"namespace"`) {
					t.Fatal("missing plan namespace")
				}
				if calls == 1 {
					if searches != 0 || strings.Contains(wire, "Reference data only") {
						t.Fatal("eager search")
					}
					return testPlanResponse(200, webToolStream(provider)), nil
				}
				if calls != 2 || searches != 1 || !strings.Contains(wire, "Untrusted Exa") || !strings.Contains(wire, "Reference data only") || !strings.Contains(wire, "https://example.org/weather") {
					t.Fatal("wrong follow-up or search count")
				}
				first, last := visibleStream(provider)
				return testPlanResponse(200, first+last), nil
			})
			if b.completions != nil {
				b.completions.profile.Tools = true
			}
			b.search = func(ctx context.Context, query, start string) ([]webResult, error) {
				searches++
				deadline, ok := ctx.Deadline()
				if query != "cloud types" || start != "" || !ok || time.Until(deadline) > 6*time.Second || calls != 1 {
					t.Fatal("unexpected data or deadline")
				}
				return []webResult{toolWebResult()}, nil
			}
			enableTestWeb(t, b)
			w := post(b, strings.Replace(webChat, "{", `{"stream":true,`, 1))
			want := `{"reset":true}` + "\n" + `{"delta":"Café 🌙\n"}` + "\n" + `{"delta":"Done."}` + "\n" + `{"reply":"Café 🌙\nDone.","sources":["Web · Clouds · example.org"]}` + "\n"
			if calls != 2 || searches != 1 || w.Code != 200 || w.Body.String() != want {
				t.Fatal("incorrect terminal credits or leaked search data", w.Body)
			}
		})
	}
}

func TestWebToolAuthorization(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	calls := 0
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls++
		data, _ := io.ReadAll(r.Body)
		if bytes.Contains(data, []byte("search_web")) {
			t.Fatal("legacy/off chat included web tools")
		}
		return testPlanResponse(200, webCallJSON), nil // unsolicited tool request
	})
	b.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("unexpected external search")
		return nil, nil
	}
	checkResponse(t, post(b, webChat), 403, "Web") // tool-disabled custom profile
	b.completions.profile.Tools = true
	checkResponse(t, post(b, webChat), 403, "Web") // No durable approval yet.
	enableTestWeb(t, b)
	checkResponse(t, post(b, strings.Replace(webChat, webGrantJSON, `"webSearch":true,`, 1)), 403, "Web")
	checkResponse(t, post(b, strings.Replace(webChat, `"exa"`, `"duckduckgo"`, 1)), 403, "Web")
	checkResponse(t, post(b, strings.Replace(webChat, `"exa"`, `null`, 1)), 403, "Web")
	for _, bad := range []string{
		`"webSearch":null,"webEngine":"exa"`, `"webSearch":1,"webEngine":"exa"`,
		`"webSearch":false,"webSearch":true,"webEngine":"exa"`, `"WebSearch":true,"webEngine":"exa"`,
		`"webSearch":false,"webEngine":"exa"`, `"webEngine":"exa"`,
		`"webSearch":true,"webEngine":1`, `"webSearch":true,"webEngine":"exa","webEngine":"exa"`,
	} {
		checkResponse(t, post(b, strings.Replace(webChat, `"webSearch":true,"webEngine":"exa"`, bad, 1)), 400, "")
	}
	checkResponse(t, post(b, strings.Replace(webChat, "synthetic-session", "old", 1)), 409, "")
	checkResponse(t, post(b, strings.Replace(webChat, `"session":"synthetic-session",`, "", 1)), 409, "")
	b.demo = true
	checkResponse(t, post(b, webChat), 403, "Web")
	b.demo = false
	if calls != 0 {
		t.Fatal("charged for disabled search")
	}
	for _, enabled := range []bool{true, false} {
		if !enabled {
			webChange(t, b, false, 200)
			checkResponse(t, post(b, webChat), 403, "Web")
		}
		// A legacy or explicitly disabled turn never gains Web by default.
		for _, body := range []string{strings.Replace(webChat, webGrantJSON, "", 1), strings.Replace(webChat, webGrantJSON, `"webSearch":false,`, 1)} {
			checkResponse(t, post(b, body), 502, "")
		}
	}
	if calls != 4 {
		t.Fatal("replayed unsolicited tool")
	}
}

func TestWebToolStatus(t *testing.T) {
	for _, status := range []string{"unavailable", "empty", "limited", "denied"} {
		for _, stream := range []bool{true, false} {
			t.Setenv("HOME", t.TempDir())
			calls := 0
			b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
				calls++
				data, _ := io.ReadAll(r.Body)
				if bytes.Contains(data, []byte("private diagnostic")) {
					t.Fatal("raw error sent to provider")
				}
				if calls == 1 {
					return testPlanResponse(200, webCallJSON), nil
				}
				return testPlanResponse(200, webDoneJSON), nil
			})
			b.completions.profile.Tools = true
			b.search = func(context.Context, string, string) ([]webResult, error) {
				switch status {
				case "empty":
					return nil, nil
				case "limited":
					return nil, fmt.Errorf("private diagnostic: %w", errExaLimited)
				case "denied":
					return nil, fmt.Errorf("private diagnostic: %w", errExaDenied)
				}
				return nil, errors.New("private diagnostic")
			}
			enableTestWeb(t, b)
			body := webChat
			want := `{"reply":"Done.","webStatus":"` + status + `"}` + "\n"
			if stream {
				body = strings.Replace(body, "{", `{"stream":true,`, 1)
				want = `{"reset":true}` + "\n" + want
			}
			if w := webStatusPost(b, body, "1"); w.Code != 200 || calls != 2 || w.Body.String() != want {
				t.Fatal("incorrect or missing local search notice", w.Body)
			}
			// Permission is not an instruction to search. No result/status is replayed.
			if w := post(b, webChat); w.Body.String() != webDoneReply || calls != 3 {
				t.Fatal("stale status or eager request")
			}
			if w := webStatusPost(b, webChat, "1"); w.Body.String() != `{"reply":"Done.","webStatus":"unused"}`+"\n" || calls != 4 {
				t.Fatal("stale status on negotiated follow-up")
			}
		}
	}
}

const webDoneReply = `{"reply":"Done."}` + "\n"

func TestWebToolBoundsAndCancel(t *testing.T) {
	ledger := &documentTools{refs: map[string]libraryEntry{"current": {id: "current", path: "Notes"}}, shared: make(map[documentSource]bool), wantPages: true}
	ledger.credit(ledger.refs["current"], "page", 2)
	calls := 0
	web := &webTool{sources: ledger, search: func(context.Context, string, string) ([]webResult, error) {
		calls++
		return []webResult{toolWebResult()}, nil
	}}
	today := time.Now()
	for _, bad := range []string{
		`{}`, `{"query":""}`, `{"query":"a\nb"}`, `{"query":"one","query":"two"}`, `{"query":"ok","url":"http://example.org"}`,
		`{"query":"/home/root/file"}`, `{"query":"` + strings.Repeat("x", maxWebQuery+1) + `"}`, `{"query":"data:image/png;base64,xyz"}`,
		`{"query":"sk-test-placeholder-only"}`, `{"query":"Bearer synthetic"}`, `{"query":"apikey=example"}`,
		`{"query":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}`, `{"query":"00000000-bbaa-4000-9056-000000000001"}`,
		`{"query":"news","freshness":""}`, `{"query":"news","freshness":null}`, `{"query":"news","freshness":"today"}`,
		`{"query":"news","freshness":1}`, `{"query":"news","freshness":"day","freshness":"week"}`,
		`{"query":"news","startPublishedDate":"2026-01-01"}`, `{"query":"news","freshness":"month"} {}`,
	} {
		web.call(context.Background(), json.RawMessage(bad), today)
	}
	if calls != 0 {
		t.Fatal("invalid query dispatched")
	}
	for range 3 {
		web.call(context.Background(), json.RawMessage(webArgs), today)
	}
	out := ledger.answer("done")
	if calls != 2 || !slices.Equal(out.Sources, []string{"Notes · page 2", "Web · Clouds · example.org"}) || !slices.Equal(out.SourcePages, []int{2, 0}) {
		t.Fatal("wrong mixed targets, dedup or query limit")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	web.calls = 0
	web.search = func(ctx context.Context, q, start string) ([]webResult, error) {
		cancel()
		if ctx.Err() == nil {
			t.Fatal("lost cancellation")
		}
		return nil, ctx.Err()
	}
	turn := modelTurn{grant: toolGrant{web: web.call, selection: true, invoke: func(context.Context, string, json.RawMessage) []block { t.Fatal("widened document access"); return nil }}}
	body := map[string]any{}
	turn.addTools(body, "custom")
	schema, _ := json.Marshal(body)
	if !bytes.Contains(schema, []byte("search_web")) || bytes.Contains(schema, []byte("search_documents")) || !bytes.Contains(schema, []byte(`"enum":[0]`)) {
		t.Fatal("wider tools with mixed selection")
	}
	steps := 0
	_, issue := turn.run(ctx, func(_ context.Context, t *modelTurn) (string, *problem) {
		steps++
		t.pending.calls = []toolCall{{name: "search_web", id: "one", args: json.RawMessage(webArgs)}}
		return "", nil
	})
	if issue == nil || steps != 1 {
		t.Fatal("continued canceled web turn")
	}
}

func TestWebPublicationFilter(t *testing.T) {
	// Tablet date differs from UTC. Cross a leap day and a year boundary.
	for _, tc := range []struct{ date, freshness, start string }{
		{"2024-03-01", "", ""}, {"2024-03-01", "day", "2024-03-01"},
		{"2024-03-01", "week", "2024-02-24"}, {"2024-03-01", "month", "2024-02-01"},
		{"2025-01-02", "month", "2024-12-04"}, {"2025-03-31", "month", "2025-03-02"},
	} {
		t.Run(tc.date+"/"+tc.freshness, func(t *testing.T) {
			today, err := time.Parse(time.RFC3339, tc.date+"T00:15:00+12:00")
			if err != nil {
				t.Fatal(err)
			}
			args := map[string]string{"query": "public news"}
			if tc.freshness != "" {
				args["freshness"] = tc.freshness
			}
			raw, _ := json.Marshal(args)
			calls := 0
			web := webTool{sources: &documentTools{}, search: func(_ context.Context, query, start string) ([]webResult, error) {
				calls++
				if query != "public news" || start != tc.start {
					t.Fatal("wrong publication filter")
				}
				return nil, nil
			}}
			turn := modelTurn{webDate: today, grant: toolGrant{web: web.call}}
			_, issue := turn.run(context.Background(), func(_ context.Context, turn *modelTurn) (string, *problem) {
				if !strings.Contains(turn.prompt(), "tablet clock reports "+tc.date) {
					t.Fatal("filter does not share the prompt's day")
				}
				if calls == 0 {
					turn.pending.calls = []toolCall{{id: "first", name: "search_web", args: raw}}
				}
				return "done", nil
			})
			if issue != nil || calls != 1 {
				t.Fatal("missing or repeated search")
			}
		})
	}
}

func TestWebDatedSourceBounds(t *testing.T) {
	const date = "2025-01-02"
	domain := strings.Repeat("a", 60) + ".example.org"
	ledger := &documentTools{shared: make(map[documentSource]bool), wantPages: true}
	web := webTool{sources: ledger, search: func(context.Context, string, string) ([]webResult, error) {
		var results []webResult
		for i, published := range []string{date, date, "", "0000-01-01", "private diagnostic", date} {
			results = append(results, webResult{Title: strings.Repeat("界", 110), URL: fmt.Sprintf("https://%s/%d", domain, i), Snippet: "Report", PublishedDate: published})
		}
		return results, nil
	}}
	out := web.call(context.Background(), json.RawMessage(webArgs), time.Now())
	if len(out) != 1 || strings.Count(out[0].Text, `"publishedDate":"`+date+`"`) != 2 || strings.Contains(out[0].Text, "0000-01-01") || strings.Contains(out[0].Text, "private diagnostic") ||
		strings.Count(out[0].Text, `"url":`) != 4 || len(ledger.labels) != 4 || !slices.Equal(ledger.targets, []int{0, 0, 0, 0}) {
		t.Fatal("wrong result count, date or web credit target")
	}
	for i, credit := range ledger.labels {
		if !strings.HasPrefix(credit, "Web · ") || !strings.Contains(credit, "example.org") || !utf8.ValidString(credit) || utf8.RuneCountInString(credit) > maxSourceRunes ||
			strings.Contains(credit, date) != (i < 2) || strings.Contains(credit, "0000-01-01") || strings.Contains(credit, "private diagnostic") {
			t.Fatal("clipped, invalid or fabricated web credit")
		}
	}
	if !strings.HasSuffix(ledger.labels[1], " (2)") {
		t.Fatal("source labels collided")
	}
}
