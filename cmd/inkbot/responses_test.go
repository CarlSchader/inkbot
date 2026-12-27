package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"reflect"
	"strings"
	"testing"
	"testing/iotest"
	"time"
)

type responsesTransport func(*http.Request) (*http.Response, error)

func (f responsesTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	defer r.Body.Close()
	return f(r)
}

type responsesBody struct {
	io.Reader
	closed bool
}

func (b *responsesBody) Close() error {
	b.closed = true
	return nil
}

func fakeResponses(t *testing.T, status int, data io.Reader, messages []apiMessage, check func(*http.Request)) (string, *problem) {
	t.Helper()
	if messages == nil {
		messages = []apiMessage{{Role: "user", Content: []block{{Type: "text", Text: "private question"}}}}
	}
	body := &responsesBody{Reader: data}
	calls := 0
	client := &http.Client{
		Timeout:       5 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Transport: responsesTransport(func(r *http.Request) (*http.Response, error) {
			calls++
			if calls != 1 || r.Method != http.MethodPost || r.URL.String() != "https://api.openai.com/v1/responses" ||
				r.Header.Get("Authorization") != "Bearer private-test-token" || r.Header.Get("Content-Type") != "application/json" ||
				r.Header.Get("Accept") != "text/event-stream" || len(r.Header) != 3 || r.GetBody != nil {
				t.Fatal("unexpected ChatGPT destination, authentication or replay")
			}
			if check != nil {
				check(r)
			}
			h := http.Header{"Content-Type": {"text/event-stream"}}
			if status != 200 {
				h.Set("Content-Type", "application/json")
				h.Set("Location", "https://example.invalid/redirect")
			}
			return &http.Response{StatusCode: status, Header: h, Body: body}, nil
		}),
	}
	text, p := chatGPTReply(context.Background(), client, "private-test-token", "account-model", &modelTurn{messages: messages})
	if calls != 1 || !body.closed {
		t.Fatal("expected one request and a closed response body")
	}
	return text, p
}

const (
	responsesPartial = `data: {"type":"response.output_text.delta","delta":"private partial"}` + "\n\n"
	responsesDone    = `data: {"type":"response.completed","response":{"status":"completed"}}` + "\n\n"
)

func responsesData(payload string) string { return "data: " + payload + "\n\n" }

func TestResponsesConversation(t *testing.T) {
	const location = `Current notebook location (metadata only): {"title":"private notes","page":2}`
	const view = "Current page view (reference only):"
	const pen = "My handwritten input:"
	messages := []apiMessage{
		{Role: "user", Content: []block{imageBlock([]byte("old ink")), {Type: "text", Text: "first question"}}},
		{Role: "assistant", Content: []block{{Type: "text", Text: "first answer"}}},
		{Role: "user", Content: []block{
			{Type: "text", Text: location}, {Type: "text", Text: view}, imageBlock([]byte("view")),
			{Type: "text", Text: pen}, imageBlock([]byte("ink")), {Type: "text", Text: "follow-up"},
		}},
	}
	stream := ": keepalive\r\n\r\n" + responsesData(`{"type":"response.created"}`) +
		responsesData(`{"type":"response.reasoning_summary_text.delta","delta":"private"}`) +
		"event: response.output_text.delta\r\ndata: {\"type\":\"response.output_text.delta\",\r\ndata:\"delta\":\" Hello \"}\r\n\r\n" +
		responsesData(`{"type":"response.output_text.delta","delta":"世界! "}`) +
		responsesData(`{"type":"response.output_text.done","text":" Hello 世界! "}`) + responsesDone
	text, p := fakeResponses(t, 200, iotest.OneByteReader(strings.NewReader(stream)), messages, func(r *http.Request) {
		var got map[string]any
		if err := json.NewDecoder(r.Body).Decode(&got); err != nil {
			t.Fatal(err)
		}
		part := func(s string) any { return map[string]any{"type": "input_text", "text": s} }
		image := func(b64 string) any {
			return map[string]any{"type": "input_image", "image_url": "data:image/png;base64," + b64, "detail": "auto"}
		}
		want := map[string]any{
			"model": "account-model", "instructions": systemPrompt, "store": false, "stream": true,
			"input": []any{
				map[string]any{"role": "user", "content": []any{image("b2xkIGluaw=="), part("first question")}},
				map[string]any{"role": "assistant", "content": "first answer"},
				map[string]any{"role": "user", "content": []any{
					part(location), part(view), image("dmlldw=="), part(pen), image("aW5r"), part("follow-up"),
				}},
			},
		}
		if !reflect.DeepEqual(got, want) {
			t.Fatal("wrong history, image order, instructions or unexpected Responses options")
		}
	})
	if p != nil || text != "Hello 世界!" {
		t.Fatalf("reply = %q, problem = %v", text, p)
	}
}

func TestResponsesRejectInvalidInputLocally(t *testing.T) {
	client := &http.Client{Transport: responsesTransport(func(*http.Request) (*http.Response, error) {
		t.Fatal("sent an invalid turn")
		return nil, nil
	})}
	user := apiMessage{Role: "user", Content: []block{{Type: "text", Text: "private"}}}
	for _, tc := range []struct {
		token, model string
		messages     []apiMessage
	}{
		{"", "model", []apiMessage{user}},
		{"private", "", []apiMessage{user}},
		{"private", "model", nil},
		{"private", "model", []apiMessage{user, user, user}},
		{"private", "model", []apiMessage{{Role: "system", Content: user.Content}}},
		{"private", "model", []apiMessage{{Role: "user", Content: []block{{Type: "image"}}}}},
		{"private", "model", []apiMessage{{Role: "user", Content: []block{{Type: "tool"}}}}},
	} {
		text, p := chatGPTReply(context.Background(), client, tc.token, tc.model, &modelTurn{messages: tc.messages})
		if text != "" || p == nil || strings.Contains(p.message, "private") {
			t.Fatal("expected local validation error")
		}
	}
}

func TestResponsesVisibleOutput(t *testing.T) {
	for _, tc := range []struct{ name, stream, want string }{
		{"refusal", responsesData(`{"type":"response.refusal.delta","delta":"I can't "}`) +
			responsesData(`{"type":"response.refusal.delta","delta":"help."}`) +
			responsesData(`{"type":"response.refusal.done","refusal":"I can't help."}`) + responsesDone, "I can't help."},
		{"refusal done", responsesData(`{"type":"response.refusal.done","refusal":"Declined."}`) + responsesDone, "Declined."},
		{"refusal snapshot", responsesData(`{"type":"response.completed","response":{"output":[` +
			`{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"No."}]}]}}`), "No."},
		{"snapshot", responsesData(`{"type":"response.completed","response":{"output":[` +
			`{"type":"reasoning","content":[{"type":"output_text","text":"private"}]},` +
			`{"type":"message","role":"user","content":[{"type":"output_text","text":"private"}]},` +
			`{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Answer"}]}]}}`), "Answer"},
		{"exact bound", responsesData(`{"type":"response.output_text.delta","delta":"`+strings.Repeat("a", maxReplyBytes)+`"}`) + responsesDone, strings.Repeat("a", maxReplyBytes)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			text, p := fakeResponses(t, 200, strings.NewReader(tc.stream), nil, nil)
			if p != nil || text != tc.want {
				t.Fatalf("unexpected visible output (%d bytes), problem = %v", len(text), p)
			}
		})
	}
}

func TestResponsesFailuresArePrivate(t *testing.T) {
	const detail = `{"detail":"private-test-token private question subscription_sharing_usage_limit_exceeded"}`
	const limit = `{"code":"subscription_sharing_usage_limit_exceeded","message":"private"}`
	for _, tc := range []struct {
		name   string
		status int
		body   string
		want   int
		clue   string
	}{
		{"redirect", 302, detail, 502, "ChatGPT"},
		{"rejected", 400, detail, 400, "rejected"},
		{"identity", 401, detail, 401, "sign-in"},
		{"policy", 403, detail, 403, "restricted"},
		{"rate not plan", 429, detail, 429, "rate limit"},
		{"routing", 503, detail, 503, "later"},
		{"plan", 429, `{"error":` + limit + `}`, 429, "Manage usage: https://chatgpt.com/settings/usage"},
		{"eligibility", 403, `{"error":{"code":"subscription_sharing_user_not_eligible"}}`, 403, "workspace"},
		{"consent", 403, `{"error":{"code":"chatpass_v2_scope_not_authorized"}}`, 403, "permissions"},
		{"route", 403, `{"error":{"code":"subscription_sharing_route_not_supported"}}`, 403, "route"},
		{"unavailable", 503, `{"error":{"code":"subscription_sharing_user_unavailable"}}`, 503, "workspace"},
		{"invalid account", 401, `{"error":{"code":"subscription_sharing_invalid_user"}}`, 401, "account"},
		{"unknown model", 404, `{"error":{"code":"model_not_found"}}`, 404, "another model"},
		{"large history", 400, `{"error":{"code":"context_length_exceeded"}}`, 413, "new chat"},
		{"capability", 400, `{"error":{"code":"subscription_sharing_unsupported_capability","param":"input[0]"}}`, 400, "text only"},
		{"model", 400, `{"error":{"code":"subscription_sharing_unsupported_capability","param":"model"}}`, 400, "another model"},
		{"late plan", 200, responsesPartial + responsesData(`{"type":"response.failed","response":{"error":`+limit+`}}`), 429, "Manage usage"},
		{"usage check", 200, responsesPartial + responsesData(`{"type":"error","code":"subscription_sharing_usage_unavailable","message":"private"}`), 503, "later"},
		{"nested error", 200, responsesPartial + responsesData(`{"type":"error","error":`+limit+`}`), 429, "Manage usage"},
		{"rate", 200, responsesPartial + responsesData(`{"type":"error","code":"rate_limit_exceeded"}`), 429, "rate limit"},
		{"no type", 200, responsesPartial + responsesData(`{}`), 502, "Invalid"},
		{"failed", 200, responsesPartial + responsesData(`{"type":"response.failed","response":{"error":{"code":"private","message":"private"}}}`), 502, "ChatGPT"},
		{"incomplete", 200, responsesPartial + responsesData(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"private"}}}`), 502, "finish"},
		{"bad status", 200, responsesPartial + responsesData(`{"type":"response.completed","response":{"status":"failed"}}`), 502, "Invalid"},
		{"missing delta", 200, responsesPartial + responsesData(`{"type":"response.output_text.delta"}`), 502, "Invalid"},
		{"malformed", 200, responsesPartial + responsesData(`private`), 502, "Invalid"},
		{"done marker", 200, responsesPartial + responsesData("[DONE]"), 502, "completion"},
		{"empty reply", 200, responsesData(`{"type":"response.output_text.delta","delta":"  "}`), 502, "text reply"},
		{"long reply", 200, responsesPartial + responsesData(`{"type":"response.output_text.delta","delta":"`+strings.Repeat("é", maxReplyBytes/2)+`"}`), 502, "long"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// An erroneous stream must stay failed even if followed by completion.
			body := tc.body
			if tc.status == 200 {
				body += responsesDone
			}
			text, p := fakeResponses(t, tc.status, strings.NewReader(body), nil, nil)
			if text != "" || p == nil || p.status != tc.want || !strings.Contains(p.message, tc.clue) {
				t.Fatalf("expected only a sanitized %d problem containing %q, got %v", tc.want, tc.clue, p)
			}
			for _, forbidden := range []string{"private", "credits", "API key", "billing"} {
				if strings.Contains(p.message, forbidden) {
					t.Fatal("leaked provider details or suggested another billing path")
				}
			}
		})
	}
}

func TestResponsesInterruptedAndBounded(t *testing.T) {
	for _, tc := range []struct {
		name   string
		status int
		body   string
		limit  int
	}{
		{"no completion", 200, responsesPartial, len(responsesPartial)},
		{"part done only", 200, responsesData(`{"type":"response.output_text.done","text":"private"}`), 1024},
		{"HTTP error", 429, strings.Repeat(" ", 64<<10), 32<<10 + 1},
		{"line", 200, strings.Repeat(" ", 300<<10) + "\n\n" + responsesPartial + responsesDone, 256 << 10},
		{"event", 200, strings.Repeat("data:"+strings.Repeat(" ", 1024)+"\n", 300) + "\n" + responsesPartial + responsesDone, 280 << 10},
		{"tiny lines", 200, strings.Repeat("\n", 100000) + responsesPartial + responsesDone, 70 << 10},
		{"stream", 200, strings.Repeat(":"+strings.Repeat(" ", 4094)+"\n", 1025) + responsesPartial + responsesDone, 4 << 20},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := strings.NewReader(tc.body)
			text, p := fakeResponses(t, tc.status, r, nil, nil)
			if text != "" || p == nil || len(tc.body)-r.Len() > tc.limit {
				t.Fatalf("accepted incomplete output or exceeded read budget (%d bytes)", len(tc.body)-r.Len())
			}
		})
	}
}

func TestResponsesNetworkErrors(t *testing.T) {
	client := &http.Client{Transport: responsesTransport(func(*http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("private transport details: %w", context.DeadlineExceeded)
	})}
	messages := []apiMessage{{Role: "user", Content: []block{{Type: "text", Text: "private"}}}}
	text, p := chatGPTReply(context.Background(), client, "private", "model", &modelTurn{messages: messages})
	if text != "" || p == nil || p.status != 504 || strings.Contains(p.message, "private") {
		t.Fatal("expected sanitized timeout")
	}
	broken := io.MultiReader(strings.NewReader(responsesPartial), iotest.ErrReader(errors.New("private read error")))
	text, p = fakeResponses(t, 200, broken, nil, nil)
	if text != "" || p == nil || p.status != 502 || strings.Contains(p.message, "private") {
		t.Fatal("expected sanitized stream error, not partial output")
	}
}
