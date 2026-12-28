package main

import (
	"context"
	"encoding/json"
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
		{"filter", change(`"length"`, `"content_filter"`), "Reply filtered." + warning},
		{"provider", reported, "OpenRouter error." + warning},
		{"unknown finish", change(`"length"`, `"private"`), generic},
		{"conflicting native reason", change(`"index":`, `"native_finish_reason":"stop","index":`), generic},
		{"conflicting header", change(`"choices":`, `"error":{"code":429},"choices":`), generic},
		{"conflicting choice", change(`"index":`, `"error":{"message":"private"},"index":`), generic},
		{"conflicting delta", change(`"role":`, `"refusal":"private","role":`), generic},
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
