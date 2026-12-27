package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// Two complete calls, with their protocol-specific terminal withheld. The
// Chat Completions fragments are deliberately interleaved across both indices.
func streamToolRound(provider string) (string, string) {
	switch provider {
	case "anthropic":
		return claudeStart + claudeOpenText +
				responsesData(`{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Interim."}}`) + claudeClose +
				responsesData(`{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"one","name":"read_document","input":{}}}`) +
				responsesData(`{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"ref\":\"cur"}}`) +
				responsesData(`{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"rent\",\"page\":0}"}}`) +
				responsesData(`{"type":"content_block_stop","index":1}`) +
				responsesData(`{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"two","name":"search_documents","input":{}}}`) +
				responsesData(`{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"private α\"}"}}`) +
				responsesData(`{"type":"content_block_stop","index":2}`) + responsesData(`{"type":"message_delta","delta":{"stop_reason":"tool_use"}}`),
			responsesData(`{"type":"message_stop"}`)
	case "chatgpt":
		return responsesData(`{"type":"response.output_text.delta","delta":"Interim."}`) +
			responsesData(`{"type":"response.function_call_arguments.delta","delta":"private α"}`) +
			responsesData(`{"type":"response.output_item.done","item":{"type":"function_call","namespace":"inkbot","call_id":"one","name":"read_document","arguments":"{\"ref\":\"current\",\"page\":0}"}}`) +
			responsesData(`{"type":"response.output_item.done","item":{"type":"function_call","namespace":"inkbot","call_id":"two","name":"search_documents","arguments":"{\"query\":\"private α\"}"}}`), responsesDone
	default:
		return responsesData(`{"choices":[{"delta":{"role":"assistant","content":"Interim."}}]}`) +
			responsesData(`{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"one","type":"function","function":{"name":"read_","arguments":"{\"ref\":\"cur"}}]}}]}`) +
			responsesData(`{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"two","type":"function","function":{"name":"search_documents","arguments":"{\"query\":\"pri"}}]}}]}`) +
			responsesData(`{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"vate α\"}"}},{"index":0,"function":{"name":"document","arguments":"rent\",\"page\":0}"}}]}}]}`) +
			responsesData(`{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}`), completionUsage(provider, "tool_calls") + completionDone
	}
}

func TestStreamToolFollowup(t *testing.T) {
	for _, provider := range streamModes {
		t.Run(provider, func(t *testing.T) {
			w := httptest.NewRecorder()
			requests, executed := 0, 0
			b := streamBridge(t, provider, func(r *http.Request) (*http.Response, error) {
				requests++
				data, err := io.ReadAll(r.Body)
				wire := string(data)
				if err != nil || !strings.Contains(wire, `"stream":true`) || !strings.Contains(wire, "search_documents") ||
					strings.Contains(wire, "Interim.") || strings.Contains(wire, "private result") != (requests == 2) {
					t.Fatal("wrong request contents, repeated tool-round prose or unsolicited excerpt")
				}
				if requests == 1 {
					first, terminal := streamToolRound(provider)
					return testPlanResponse(200, first+terminal), nil
				}
				if requests != 2 || executed != 2 || !strings.Contains(wire, `"one"`) || !strings.Contains(wire, `"two"`) {
					t.Fatal("wrong tool pairing or request count")
				}
				first, last := visibleStream(provider)
				return testPlanResponse(200, first+last), nil
			})
			step := b.api.step
			if b.plan != nil {
				step = b.plan.step
			} else if b.completions != nil {
				step = b.completions.step
			}
			const prefix = `{"delta":"Interim."}` + "\n" + `{"reset":true}` + "\n"
			grant := toolGrant{invoke: func(_ context.Context, name string, args json.RawMessage) []block {
				if w.Body.String() != prefix || requests != 1 {
					t.Fatal("tool access was not preceded by reset")
				}
				executed++
				if (executed == 1 && (name != "read_document" || string(args) != `{"ref":"current","page":0}`)) ||
					(executed == 2 && (name != "search_documents" || string(args) != `{"query":"private α"}`)) {
					t.Fatalf("mixed tool fragments on call %d", executed)
				}
				return []block{{Type: "text", Text: "private result"}}
			}}
			turn := &modelTurn{messages: toolMessages(), grant: grant}
			turn.serveStream(context.Background(), w, &documentTools{labels: []string{"Book · page 1"}}, step)
			want := prefix + `{"delta":"Café 🌙\n"}` + "\n" + `{"delta":"Done."}` + "\n" + `{"reply":"Café 🌙\nDone.","sources":["Book · page 1"]}` + "\n"
			if requests != 2 || executed != 2 || w.Body.String() != want {
				t.Fatalf("bad sequence: %d requests / %d executions / %q", requests, executed, w.Body.String())
			}
		})
	}
}

func TestStreamNoPrematureTools(t *testing.T) {
	for _, provider := range []string{"anthropic", "chatgpt", "openrouter", "custom"} {
		first, terminal := streamToolRound(provider)
		cases := map[string]string{
			"truncated":      first,
			"late_error":     first + responsesData(`{"type":"error","error":{"message":"private"}}`) + terminal,
			"forbidden_name": strings.Replace(first, "search_documents", "unknown_tool", 1) + terminal,
			"duplicate_id":   strings.Replace(first, `"two"`, `"one"`, 1) + terminal,
			"oversized_args": strings.Replace(first, "query", strings.Repeat("x", 2048), 1) + terminal,
		}
		if provider == "openrouter" {
			cases["usage_without_done"] = first + completionUsage(provider, "tool_calls")
			cases["changed_finish"] = first + completionUsage(provider, "stop") + completionDone
			cases["late_call"] = first + strings.Replace(terminal, `"content":""`, `"tool_calls":[{"index":0}]`, 1)
		} else if provider == "custom" {
			cases["wrong_finish"] = strings.Replace(first, `"finish_reason":"tool_calls"`, `"finish_reason":"stop"`, 1) + terminal
			cases["missing_index"] = strings.Replace(first, `"index":0,`, ``, 1) + terminal
			cases["changed_id"] = strings.Replace(first, `"index":1,"function"`, `"index":1,"id":"other","function"`, 1) + terminal
			cases["hole"] = strings.ReplaceAll(first, `"index":1`, `"index":2`) + terminal
			cases["wrong_type"] = strings.Replace(first, `"type":"function"`, `"type":"other"`, 1) + terminal
			cases["large_index"] = strings.Replace(first, `"index":1`, `"index":10000000`, 1) + terminal
		} else if provider == "anthropic" {
			cases["wrong_finish"] = strings.Replace(first, `"stop_reason":"tool_use"`, `"stop_reason":"end_turn"`, 1) + terminal
			cases["wrong_index"] = strings.Replace(first, `"index":1`, `"index":7`, 1) + terminal
			cases["wrong_delta"] = strings.Replace(first, `"type":"input_json_delta","partial_json"`, `"type":"text_delta","text"`, 1) + terminal
		}
		for name, input := range cases {
			t.Run(provider+"/"+name, func(t *testing.T) {
				grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block {
					t.Fatal("opened a document for an incomplete or invalid call batch")
					return nil
				}}
				turn := &modelTurn{messages: toolMessages(), grant: grant, stream: func(e streamEvent) bool {
					if e.Reset || e.Delta != "Interim." {
						t.Fatal("invalid call leaked content or triggered a reset")
					}
					return true
				}}
				text, issue := turn.run(context.Background(), func(_ context.Context, turn *modelTurn) (string, *problem) {
					switch provider {
					case "anthropic":
						return readClaudeStream(strings.NewReader(input), turn)
					case "chatgpt":
						return readResponsesStream(strings.NewReader(input), turn)
					default:
						return readCompletionsStream(testPlanResponse(200, input), turn, provider)
					}
				})
				if text != "" || issue == nil || strings.Contains(issue.message, "private") {
					t.Fatal("unsafe terminal failure")
				}
			})
		}
	}
}

type failingStreamWriter struct {
	*httptest.ResponseRecorder
	flushes int
}

func (w *failingStreamWriter) FlushError() error {
	w.flushes++
	if w.flushes > 1 {
		return io.ErrClosedPipe
	}
	return nil
}

func TestStreamBrokenFlushStopsTool(t *testing.T) {
	w := &failingStreamWriter{ResponseRecorder: httptest.NewRecorder()}
	grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block {
		t.Fatal("performed document read after client disconnected")
		return nil
	}}
	turn := &modelTurn{messages: toolMessages(), grant: grant}
	turn.serveStream(context.Background(), w, nil, func(ctx context.Context, turn *modelTurn) (string, *problem) {
		turn.pending.calls = []toolCall{{id: "one", name: "read_document", args: json.RawMessage(`{"ref":"current","page":0}`)}}
		return "", nil
	})
	if w.flushes != 2 || w.Body.String() != `{"reset":true}`+"\n" {
		t.Fatal("wrote after a failed flush")
	}
}
