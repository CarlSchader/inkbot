package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/iotest"
	"time"
)

const streamChatBody = `{"session":"synthetic-session","stream":true,"messages":[{"role":"user","text":"private question"}]}`

var streamModes = []string{"anthropic", "chatgpt", "openai", "openrouter", "custom"}

// Only synthetic settings and injected transports, including for plan mode.
func streamBridge(t *testing.T, provider string, transport responsesTransport) *bridge {
	t.Helper()
	b := &bridge{session: "synthetic-session"}
	switch provider {
	case "anthropic":
		b.api = newClaudeClient("private-fixture", "test")
		b.api.http.Transport = transport
	case "chatgpt":
		dir := filepath.Join(t.TempDir(), "plan")
		s, err := openPlanStore(dir, true)
		if err != nil {
			t.Fatal(err)
		}
		s.Active, s.Generation, s.Model = "fixture", "generation", "test"
		s.Accounts = []registration{{ClientID: s.Active, Subject: "test"}}
		s.Tokens = &planTokens{Scope: planScope, Access: "private-test", Refresh: "private-refresh", Expires: time.Now().Unix() + 3600}
		err = s.save()
		s.dir.Close()
		if err != nil {
			t.Fatal(err)
		}
		b.plan, err = newChatGPTClient(dir)
		if err != nil {
			t.Fatal(err)
		}
		b.plan.client.Transport = transport
	default:
		b.completions = newCompletionsClient(providerProfile{Provider: provider, Model: "test", Endpoint: "https://example.invalid/v1/chat/completions"})
		b.completions.http.Transport = transport
	}
	return b
}

const (
	claudeStart    = "event: message_start\r\ndata: {\"type\":\"message_start\",\"message\":{\"role\":\"assistant\"}}\r\n\r\n"
	claudeOpenText = `data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}` + "\n\n"
	claudeClose    = `data: {"type":"content_block_stop","index":0}` + "\n\n"
	claudeEnd      = `data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}` + "\n\n" + `data: {"type":"message_stop"}` + "\n\n"
	completionStop = `data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}` + "\n\n"
	completionDone = "data: [DONE]\n\n"
)

// OpenRouter can repeat the finished choice in its final usage report.
func completionUsage(provider, finish string) string {
	if provider == "openrouter" {
		return responsesData(`{"object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"` + finish + `"}],"usage":{"total_tokens":12}}`)
	}
	return responsesData(`{"choices":[],"usage":{}}`)
}

func visibleStream(provider string) (string, string) {
	switch provider {
	case "anthropic":
		return claudeStart + responsesData(`{"type":"ping"}`) +
				responsesData(`{"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}`) +
				responsesData(`{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"private"}}`) + claudeClose +
				responsesData(`{"type":"content_block_start","index":1,"content_block":{"type":"text"}}`) +
				responsesData(`{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Café 🌙\n"}}`),
			responsesData(`{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Done."}}`) +
				responsesData(`{"type":"content_block_stop","index":1}`) + claudeEnd
	case "chatgpt":
		return responsesData(`{"type":"response.reasoning_summary_text.delta","delta":"private"}`) +
				responsesData(`{"type":"response.function_call_arguments.delta","delta":"private"}`) +
				responsesData(`{"type":"response.output_text.delta","delta":"Café 🌙\n"}`),
			responsesData(`{"type":"response.output_text.delta","delta":"Done."}`) +
				responsesData(`{"type":"response.output_text.done","text":"Café 🌙\nDone."}`) + responsesDone
	default:
		return ": processing\r\n\r\n" + responsesData(`{"choices":[{"delta":{"role":"assistant","reasoning":"private","reasoning_content":"private","content":null}}]}`) +
				responsesData(`{"choices":[{"index":0,"delta":{"content":"Café 🌙\n"}}]}`),
			responsesData(`{"choices":[{"delta":{"content":"Done."}}]}`) + completionStop + completionUsage(provider, "stop") + completionDone
	}
}

type blockedStream func([]byte) (int, error)

func (r blockedStream) Read(p []byte) (int, error) { return r(p) }

// Exercise the actual HTTP/chunking path on an ephemeral loopback port. The
// upstream cannot provide its second fragment until the client has read the
// first. Cancellation must interrupt the blocked read without a second POST.
func TestStreamBeforeCompletionAndStop(t *testing.T) {
	for _, provider := range streamModes {
		for _, action := range []string{"complete", "cancel"} {
			t.Run(provider+"/"+action, func(t *testing.T) {
				first, last := visibleStream(provider)
				release, canceled := make(chan struct{}), make(chan struct{})
				unblock := sync.OnceFunc(func() { close(release) })
				var requests atomic.Int32
				b := streamBridge(t, provider, func(r *http.Request) (*http.Response, error) {
					var payload struct{ Stream bool }
					if requests.Add(1) != 1 || r.GetBody != nil || r.Header.Get("Accept") != "text/event-stream" || json.NewDecoder(r.Body).Decode(&payload) != nil || !payload.Stream {
						t.Error("request not streamed or was replayed")
						return nil, errors.New("private provider details")
					}
					tail := strings.NewReader(last)
					gate := blockedStream(func(p []byte) (int, error) {
						select {
						case <-release:
							return tail.Read(p)
						case <-r.Context().Done():
							close(canceled)
							return 0, r.Context().Err()
						}
					})
					body := io.MultiReader(iotest.OneByteReader(strings.NewReader(first)), gate)
					return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: io.NopCloser(body)}, nil
				})
				srv := httptest.NewServer(b)
				defer srv.Close()
				defer unblock()
				r, err := http.NewRequest("POST", srv.URL+"/v1/chat", strings.NewReader(streamChatBody))
				if err != nil {
					t.Fatal(err)
				}
				r.Host = listenAddr
				r.Header.Set("Content-Type", "application/json")
				client := srv.Client()
				client.Timeout = 6 * time.Second
				res, err := client.Do(r)
				if err != nil {
					t.Fatal(err)
				}
				defer res.Body.Close()
				if res.StatusCode != 200 || res.Header.Get("Content-Type") != "application/x-ndjson; charset=utf-8" || res.Header.Get("Cache-Control") != "no-store" {
					t.Fatal("wrong stream headers")
				}
				br := bufio.NewReader(res.Body)
				line, err := br.ReadString('\n')
				if err != nil || line != `{"delta":"Café 🌙\n"}`+"\n" {
					t.Fatalf("missing or unsafe first fragment: %q %v", line, err)
				}
				if action == "cancel" {
					res.Body.Close()
					select {
					case <-canceled:
					case <-time.After(3 * time.Second):
						t.Fatal("Stop did not cancel the provider")
					}
				} else {
					unblock()
					rest, err := io.ReadAll(br)
					if err != nil || string(rest) != `{"delta":"Done."}`+"\n"+`{"reply":"Café 🌙\nDone."}`+"\n" {
						t.Fatalf("final answer leaked or duplicated content: %q %v", rest, err)
					}
				}
				srv.Close()
				if b.active.Load() != nil || requests.Load() != 1 {
					t.Fatal("did not release single-request guard or replayed upstream")
				}
			})
		}
	}
}

func TestStreamLateFailureAndPrivacy(t *testing.T) {
	usage := completionUsage("openrouter", "stop")
	for _, tc := range []struct {
		provider, name, tail string
		status               int
	}{
		{"chatgpt", "restriction", responsesData(`{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"private"}}}`) + responsesDone, 429},
		{"chatgpt", "no completion", completionDone, 502},
		{"anthropic", "rate", responsesData(`{"type":"error","error":{"type":"rate_limit_error","message":"private"}}`), 429},
		{"anthropic", "open block", claudeEnd, 502},
		{"anthropic", "refusal", responsesData(`{"type":"content_block_stop","index":1}`) + strings.Replace(claudeEnd, "end_turn", "refusal", 1), 502},
		{"openai", "filter", responsesData(`{"choices":[{"finish_reason":"content_filter","delta":{"content":"private"}}]}`) + completionDone, 502},
		{"openrouter", "error after finish", completionStop + responsesData(`{"error":{"message":"private"},"choices":[]}`) + completionDone, 502},
		{"openrouter", "error after usage", completionStop + usage + responsesData(`{"error":{"message":"private"}}`) + completionDone, 502},
		{"openrouter", "no done after usage", completionStop + usage, 502},
		{"openrouter", "duplicate usage", completionStop + usage + usage + completionDone, 502},
		{"openrouter", "duplicate finish without usage", completionStop + completionStop + completionDone, 502},
		{"openrouter", "null usage", completionStop + strings.Replace(usage, `{"total_tokens":12}`, `null`, 1) + completionDone, 502},
		{"openrouter", "content in usage", completionStop + strings.Replace(usage, `"content":""`, `"content":"private"`, 1) + completionDone, 502},
		{"openrouter", "refusal in usage", completionStop + strings.Replace(usage, `"content":""`, `"refusal":"private"`, 1) + completionDone, 502},
		{"openrouter", "error in usage", completionStop + strings.Replace(usage, `"content":""`, `"error":{"message":"private"}`, 1) + completionDone, 502},
		{"openai", "duplicate finish with usage", completionStop + usage + completionDone, 502},
		{"custom", "duplicate finish with usage", completionStop + usage + completionDone, 502},
		{"openrouter", "choice error", responsesData(`{"choices":[{"error":{"message":"private"},"delta":{"content":"private"}}]}`), 502},
		{"custom", "delta error", responsesData(`{"choices":[{"delta":{"content":"private","error":{"message":"private"}}}]}`), 502},
		{"custom", "truncated", completionStop, 502},
		{"custom", "bad UTF8", "data: {\"choices\":[{\"delta\":{\"content\":\"\xff\"}}]}\n\n" + completionStop + completionDone, 502},
	} {
		t.Run(tc.provider+"/"+tc.name, func(t *testing.T) {
			start, _ := visibleStream(tc.provider)
			requests := 0
			b := streamBridge(t, tc.provider, func(*http.Request) (*http.Response, error) {
				requests++
				return testPlanResponse(200, start+tc.tail), nil
			})
			w := post(b, streamChatBody)
			lines := strings.Split(w.Body.String(), "\n")
			var terminal streamEvent
			if !w.Flushed || requests != 1 || len(lines) != 3 || lines[0] != `{"delta":"Café 🌙\n"}` || lines[2] != "" || json.Unmarshal([]byte(lines[1]), &terminal) != nil ||
				terminal.Status != tc.status || terminal.Error == "" || terminal.Reply != "" || terminal.Delta != "" || len(terminal.Sources) != 0 || strings.Contains(w.Body.String(), "private") {
				t.Fatalf("expected a preview then a single safe failure, got %q", w.Body.String())
			}
		})
	}
}

func TestStreamCustomJSONWithoutRetry(t *testing.T) {
	const plain = `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Final.","reasoning":"private"}}]}`
	requests := 0
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		requests++
		resp := testPlanResponse(200, "\n "+plain)
		resp.Header.Set("Content-Type", "application/json")
		return resp, nil
	})
	checkResponse(t, post(b, strings.Replace(streamChatBody, "synthetic-session", "stale", 1)), 409, "changed")
	checkResponse(t, post(&bridge{demo: true, session: b.session}, streamChatBody), 200, "Offline demo")
	w := post(b, streamChatBody)
	if requests != 1 || !w.Flushed || w.Body.String() != `{"reply":"Final."}`+"\n" {
		t.Fatalf("expected a single terminal response, got %q", w.Body.String())
	}
}

func TestStreamCustomJSONChoiceError(t *testing.T) {
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		return testPlanResponse(200, `{"choices":[{"error":{"message":"private"},"message":{"content":"private"}}]}`), nil
	})
	w := post(b, streamChatBody)
	var terminal streamEvent
	if json.Unmarshal(w.Body.Bytes(), &terminal) != nil || terminal.Status != 502 || terminal.Error == "" || strings.Contains(w.Body.String(), "private") {
		t.Fatal("nested provider failure treated as a reply")
	}
}

func TestStreamDeadlineAndPreviewBudget(t *testing.T) {
	ctx, cancel := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
	defer cancel()
	w := httptest.NewRecorder()
	turn := &modelTurn{}
	turn.serveStream(ctx, w, nil, func(context.Context, *modelTurn) (string, *problem) {
		t.Fatal("expired request reached the model")
		return "", nil
	})
	var failure streamEvent
	if json.Unmarshal(w.Body.Bytes(), &failure) != nil || failure.Status != 504 || failure.Error == "" {
		t.Fatal("missing safe terminal timeout")
	}
	w = httptest.NewRecorder()
	turn = &modelTurn{}
	turn.serveStream(context.Background(), w, nil, func(_ context.Context, turn *modelTurn) (string, *problem) {
		var reply strings.Builder
		for range maxReplyBytes {
			if issue := turn.appendVisible(&reply, "<"); issue != nil {
				t.Fatal(issue)
			}
		}
		if issue := turn.appendVisible(&reply, "x"); issue == nil {
			t.Fatal("accepted oversized preview")
		}
		return reply.String(), nil
	})
	lines := strings.Split(strings.TrimSpace(w.Body.String()), "\n")
	var terminal streamEvent
	if w.Body.Len() >= 1<<20 || len(lines) > 8193 || json.Unmarshal([]byte(lines[len(lines)-1]), &terminal) != nil || len(terminal.Reply) != maxReplyBytes {
		t.Fatal("unbounded response or lost authoritative terminal reply")
	}
}
