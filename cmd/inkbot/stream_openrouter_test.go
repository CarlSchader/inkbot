package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// An answer may already have painted by the time these events arrive. A
// better explanation must not turn the preview into a reply or spend another
// request, even if a syntactically complete tool batch preceded the failure.
func TestOpenRouterStreamFailures(t *testing.T) {
	const generic = "Invalid or incomplete reply from the selected provider."
	const warning = " Not saved in InkBot. Retry may cost extra."
	const limit = `{"choices":[{"index":0,"delta":{"content":"","role":"assistant"},"finish_reason":"length"}]}`
	const reported = `{"object":"chat.completion.chunk","error":{"code":429,"message":"private","metadata":{"error_type":"private"}},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}`
	change := func(from, to string) string { return strings.Replace(limit, from, to, 1) }
	preview := responsesData(`{"choices":[{"index":0,"delta":{"content":"Interim."}}]}`)
	usage := completionUsage("openrouter", "stop")
	for _, tc := range []struct{ name, event, want string }{
		{"limit", limit, "Reply limit hit." + warning},
		{"native limit", change(`"index":`, `"native_finish_reason":"MAX_TOKENS","index":`), "Reply limit hit." + warning},
		{"native max output tokens", change(`"index":`, `"native_finish_reason":"MAX_OUTPUT_TOKENS","index":`), "Reply limit hit." + warning},
		{"limit empty reasoning_details", change(`"role":`, `"reasoning":null,"reasoning_details":[],"role":`), "Reply limit hit." + warning},
		{"limit reasoning delta", change(`"role":`, `"reasoning":"private","role":`), "Reply limit hit." + warning},
		{"limit final content", change(`"content":""`, `"content":"private"`), "Reply limit hit." + warning},
		{"limit with usage", change(`"choices":`, `"usage":{"prompt_tokens":10,"completion_tokens":1024,"total_tokens":1034},"choices":`), "Reply limit hit." + warning},
		{"filter", change(`"length"`, `"content_filter"`), "Reply filtered." + warning},
		{"filter gemini safety", strings.Replace(change(`"length"`, `"content_filter"`), `"index":`, `"native_finish_reason":"SAFETY","index":`, 1), "Reply filtered." + warning},
		{"filter anthropic refusal", strings.Replace(change(`"length"`, `"content_filter"`), `"index":`, `"native_finish_reason":"refusal","index":`, 1), "Reply filtered." + warning},
		{"provider", reported, "OpenRouter error." + warning},
		{"provider no choices", `{"error":{"code":502,"message":"private"}}`, "OpenRouter error." + warning},
		{"provider empty choices", `{"choices":[],"error":{"code":502,"message":"private"}}`, "OpenRouter error." + warning},
		{"unknown finish", change(`"length"`, `"private"`), generic},
		{"conflicting native reason", change(`"index":`, `"native_finish_reason":"stop","index":`), generic},
		{"conflicting header", change(`"choices":`, `"error":{"code":429},"choices":`), generic},
		{"conflicting choice", change(`"index":`, `"error":{"message":"private"},"index":`), generic},
		{"conflicting delta", change(`"role":`, `"refusal":"private","role":`), generic},
		{"filter plus text", strings.Replace(change(`"length"`, `"content_filter"`), `"content":""`, `"content":"private"`, 1), generic},
		{"error plus reasoning", strings.Replace(reported, `"content":""`, `"content":"","reasoning":"private"`, 1), generic},
		{"error no choices plus text", `{"error":{"code":502,"message":"private"},"content":"private"}`, generic},
		{"error no choices bad code", `{"error":{"code":"private","message":"private"}}`, generic},
		{"limit bad usage", change(`"choices":`, `"usage":[],"choices":`), generic},
		{"limit reasoning_details error", change(`"role":`, `"reasoning_details":[{"error":{}}],"role":`), generic},
		{"duplicate finish", change(`"index":`, `"finish_reason":"stop","index":`), generic},
		{"masked error", change(`"choices":`, `"error":{},"\u0065rror":null,"choices":`), generic},
		{"invalid envelope", change(`"choices":`, `"object":null,"choices":`), generic},
		{"bad error code", strings.Replace(reported, `429`, `"private"`, 1), generic},
		{"bad metadata", strings.Replace(reported, `{"error_type":"private"}`, `[]`, 1), generic},
		{"empty error message", strings.Replace(reported, `"message":"private"`, `"message":" "`, 1), generic},
		{"error plus text", strings.Replace(reported, `"content":""`, `"content":"private"`, 1), generic},
		{"duplicate code", strings.Replace(reported, `"code":429`, `"code":402,"code":429`, 1), generic},
		{"partially decoded error", strings.Replace(reported, `"index":0`, `"index":[]`, 1), generic},
		{"missing delta", change(`"delta":{"content":"","role":"assistant"},`, ``), generic},
		{"null index", change(`"index":0`, `"index":null`), generic},
		{"late tool", change(`"role":`, `"tool_calls":[{"index":0}],"role":`), generic},
	} {
		t.Run(tc.name, func(t *testing.T) {
			for _, provider := range []string{"openrouter", "openai", "custom"} {
				want := generic
				if provider == "openrouter" {
					want = tc.want
				}
				checkOpenRouterFailure(t, provider, preview+responsesData(tc.event)+completionDone, want)
			}
		})
	}
	for _, tc := range []struct{ name, tail, want string }{
		{"early eof", "", "Stream cut short." + warning},
		{"receipt without done", completionStop + usage, "Stream cut short." + warning},
		{"repeated receipt", completionStop + usage + usage + completionDone, "Invalid reply ending." + warning},
		{"competing reply", completionStop + responsesData(limit) + completionDone, "Invalid reply ending." + warning},
		{"done without finish", completionDone, generic},
	} {
		t.Run(tc.name, func(t *testing.T) { checkOpenRouterFailure(t, "openrouter", preview+tc.tail, tc.want) })
	}
	batch, _ := streamToolRound("openrouter")
	checkOpenRouterFailure(t, "openrouter", batch, "Stream cut short."+warning)
	checkOpenRouterFailure(t, "openrouter", batch+responsesData(limit)+completionDone, "Invalid reply ending."+warning)
	unfinished := strings.TrimSuffix(batch, responsesData(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`))
	checkOpenRouterFailure(t, "openrouter", unfinished+responsesData(limit)+completionDone, generic)
	checkOpenRouterFailure(t, "openrouter", unfinished+responsesData(`{"error":{"code":502,"message":"private"}}`)+completionDone, generic)

	t.Run("wrapped unexpected eof", func(t *testing.T) {
		b := streamBridge(t, "openrouter", func(*http.Request) (*http.Response, error) {
			body := io.MultiReader(
				strings.NewReader(preview),
				blockedStream(func([]byte) (int, error) {
					return 0, fmt.Errorf("http2 reset: %w", io.ErrUnexpectedEOF)
				}),
			)
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: io.NopCloser(body)}, nil
		})
		w := httptest.NewRecorder()
		turn := modelTurn{messages: toolMessages()}
		turn.serveStream(context.Background(), w, &documentTools{}, b.completions.step)
		end, _ := json.Marshal(streamEvent{Error: "Stream cut short." + warning, Status: 502})
		if w.Body.String() != `{"delta":"Interim."}`+"\n"+string(end)+"\n" {
			t.Fatalf("expected wrapped ErrUnexpectedEOF to map to Stream cut short, got %q", w.Body.String())
		}
	})
	t.Run("deadline exceeded stays 504", func(t *testing.T) {
		b := streamBridge(t, "openrouter", func(*http.Request) (*http.Response, error) {
			body := io.MultiReader(
				strings.NewReader(preview),
				blockedStream(func([]byte) (int, error) {
					return 0, fmt.Errorf("read: %w", context.DeadlineExceeded)
				}),
			)
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: io.NopCloser(body)}, nil
		})
		w := httptest.NewRecorder()
		turn := modelTurn{messages: toolMessages()}
		turn.serveStream(context.Background(), w, &documentTools{}, b.completions.step)
		end, _ := json.Marshal(streamEvent{Error: "The selected provider timed out. Try again later.", Status: 504})
		if w.Body.String() != `{"delta":"Interim."}`+"\n"+string(end)+"\n" {
			t.Fatalf("expected DeadlineExceeded to stay 504, got %q", w.Body.String())
		}
	})
}

func TestOpenRouterStreamTrailersExtended(t *testing.T) {
	const answer = "The answer is 42."
	contentChunk := responsesData(`{"id":"gen-1","provider":"Google","model":"google/gemini-2.5-flash","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":"` + answer + `"},"finish_reason":null}]}`)
	stopChunk := responsesData(`{"id":"gen-1","provider":"Google","model":"google/gemini-2.5-flash","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"stop","native_finish_reason":"STOP"}]}`)

	cases := []struct {
		name    string
		trailer string
		valid   bool
	}{
		{
			name:    "null finish_reason with usage",
			trailer: responsesData(`{"id":"gen-1","provider":"Google","model":"google/gemini-2.5-flash","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null,"native_finish_reason":null}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`),
			valid:   true,
		},
		{
			name:    "choice content_filter_results empty",
			trailer: responsesData(`{"id":"gen-1","provider":"Azure","model":"openai/gpt-4o","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"stop","content_filter_results":{}}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`),
			valid:   true,
		},
		{
			name:    "choice content_filter_results safe",
			trailer: responsesData(`{"id":"gen-1","provider":"Azure","model":"openai/gpt-4o","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"stop","content_filter_results":{"hate":{"filtered":false,"severity":"safe"}}}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`),
			valid:   true,
		},
		{
			name:    "omitted choices with usage",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`),
			valid:   true,
		},
		{
			name:    "encrypted reasoning_details signature",
			trailer: responsesData(`{"id":"gen-1","provider":"Anthropic","model":"anthropic/claude-3.7-sonnet","object":"chat.completion.chunk","created":1710000000,"choices":[{"index":0,"delta":{"role":"assistant","content":"","reasoning_details":[{"type":"reasoning.encrypted","data":"opaque-sig","index":0}]},"finish_reason":"stop","native_finish_reason":"end_turn"}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`),
			valid:   true,
		},
		{
			name:    "null finish_reason without usage rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}`),
			valid:   false,
		},
		{
			name:    "null finish_reason with native_finish_reason rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null,"native_finish_reason":"length"}],"usage":{"total_tokens":15}}`),
			valid:   false,
		},
		{
			name:    "omitted choices without usage rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk"}`),
			valid:   false,
		},
		{
			name:    "content_filter_results filtered true rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"stop","content_filter_results":{"hate":{"filtered":true}}}],"usage":{"total_tokens":15}}`),
			valid:   false,
		},
		{
			name:    "content_filter_results error rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"stop","content_filter_results":{"error":{"message":"private"}}}],"usage":{"total_tokens":15}}`),
			valid:   false,
		},
		{
			name:    "plaintext reasoning_details rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":"","reasoning_details":[{"type":"reasoning.text","text":"private"}]},"finish_reason":"stop"}],"usage":{"total_tokens":15}}`),
			valid:   false,
		},
		{
			name:    "malformed encrypted reasoning_details data rejected",
			trailer: responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":"","reasoning_details":[{"type":"reasoning.encrypted","data":{"private":true}}]},"finish_reason":"stop"}],"usage":{"total_tokens":15}}`),
			valid:   false,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			b := streamBridge(t, "openrouter", func(*http.Request) (*http.Response, error) {
				return testPlanResponse(200, contentChunk+stopChunk+tc.trailer+completionDone), nil
			})
			w := httptest.NewRecorder()
			turn := modelTurn{messages: toolMessages()}
			turn.serveStream(context.Background(), w, nil, b.completions.step)
			if tc.valid {
				want := `{"delta":"` + answer + `"}` + "\n" + `{"reply":"` + answer + `"}` + "\n"
				if w.Body.String() != want {
					t.Errorf("valid OpenRouter stream rejected:\n got: %s\nwant: %s", w.Body.String(), want)
				}
			} else {
				wantErr, _ := json.Marshal(streamEvent{Error: "Invalid reply ending. Not saved in InkBot. Retry may cost extra.", Status: 502})
				want := `{"delta":"` + answer + `"}` + "\n" + string(wantErr) + "\n"
				if w.Body.String() != want || strings.Contains(w.Body.String(), "private") {
					t.Errorf("invalid OpenRouter trailer not rejected safely:\n got: %s\nwant: %s", w.Body.String(), want)
				}
			}
		})
	}

	t.Run("multi_round_web_tool_round2_null_finish_trailer", func(t *testing.T) {
		requests := 0
		b := streamBridge(t, "openrouter", func(*http.Request) (*http.Response, error) {
			requests++
			if requests == 1 {
				round1 := responsesData(`{"choices":[{"index":0,"delta":{"role":"assistant","content":"Checking..."}}]}`) +
					responsesData(`{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"search_web","arguments":"{\"query\":\"example\"}"}}]}}]}`) +
					responsesData(`{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}`) +
					responsesData(`{"id":"gen-1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}`) +
					completionDone
				return testPlanResponse(200, round1), nil
			}
			nullTrailer := responsesData(`{"id":"gen-2","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}],"usage":{"prompt_tokens":20,"completion_tokens":8,"total_tokens":28}}`)
			return testPlanResponse(200, contentChunk+stopChunk+nullTrailer+completionDone), nil
		})
		docs := &documentTools{shared: make(map[documentSource]bool)}
		wt := &webTool{
			sources: docs,
			search: func(context.Context, string, string) ([]webResult, error) {
				return []webResult{{Title: "Example", URL: "https://example.org/a", Snippet: "Fact.", PublishedDate: "2026-12-20"}}, nil
			},
		}
		w := httptest.NewRecorder()
		turn := modelTurn{messages: toolMessages(), grant: toolGrant{web: wt.call, requireWebTools: true}}
		turn.serveStream(context.Background(), w, docs, b.completions.step)
		if requests != 2 || !strings.Contains(w.Body.String(), `"reset":true`) || !strings.Contains(w.Body.String(), `"reply":"`+answer+`"`) {
			t.Errorf("round 2 valid OpenRouter stream rejected after tool call (requests=%d):\n got: %s", requests, w.Body.String())
		}
	})
}

func checkOpenRouterFailure(t *testing.T, provider, events, want string) {
	t.Helper()
	requests := 0
	b := streamBridge(t, provider, func(*http.Request) (*http.Response, error) {
		requests++
		return testPlanResponse(200, events), nil
	})
	turn := modelTurn{messages: toolMessages(), grant: toolGrant{invoke: func(context.Context, string, json.RawMessage) []block {
		t.Fatal("unconfirmed tool call")
		return nil
	}}}
	w := httptest.NewRecorder()
	turn.serveStream(context.Background(), w, &documentTools{}, b.completions.step)
	end, _ := json.Marshal(streamEvent{Error: want, Status: 502})
	if requests != 1 || !w.Flushed || len(turn.pending.calls) != 0 ||
		w.Body.String() != `{"delta":"Interim."}`+"\n"+string(end)+"\n" {
		t.Errorf("%s: expected a preview then %q only", provider, want)
	}
}
