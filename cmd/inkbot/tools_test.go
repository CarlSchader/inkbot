package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"io"
	"net/http"
	"strings"
	"testing"
)

const savedRead = `{"ref":"current","page":0,"image":true}`

func toolMessages() []apiMessage {
	return []apiMessage{{Role: "user", Content: []block{{Type: "text", Text: "Explain this passage"}}}}
}

// Every transport must round-trip a real structured call and its ID. No live
// provider, credential store or library is involved in these wire tests.
func TestDocumentProviderWire(t *testing.T) {
	page := encodedPNG(t, image.NewGray(image.Rect(0, 0, 3, 2)))
	for _, provider := range []string{"anthropic", "chatgpt", "openai", "openrouter", "custom"} {
		t.Run(provider, func(t *testing.T) {
			var step providerStep
			var client *http.Client
			var url, auth string
			switch provider {
			case "anthropic":
				c := newClaudeClient("fixture-claude", "fixture-model")
				step, client, url = c.step, c.http, "https://api.anthropic.com/v1/messages"
			case "chatgpt":
				client, url, auth = openAIHTTP(), resourceURL+"/responses", "Bearer fixture-plan"
				step = func(ctx context.Context, turn *modelTurn) (string, *problem) {
					return chatGPTReply(ctx, client, "fixture-plan", "fixture-model", turn)
				}
			default:
				s := providerSettings{Model: "fixture-model", Tools: true, APIKey: "fixture-" + provider}
				if provider == "custom" {
					s.APIKey, s.BaseURL, s.AllowHTTP = "", "http://127.0.0.1:9876/v1", true
				} else {
					auth = "Bearer " + s.APIKey
				}
				profile, err := s.profile(provider)
				if err != nil {
					t.Fatal(err)
				}
				c := newCompletionsClient(profile)
				step, client, url = c.step, c.http, profile.Endpoint
				if c.http.Transport.(*http.Transport).Proxy != nil {
					t.Fatal("provider uses an ambient proxy")
				}
			}
			network, executed := 0, 0
			client.Transport = responsesTransport(func(r *http.Request) (*http.Response, error) {
				network++
				if r.Method != "POST" || r.URL.String() != url || r.GetBody != nil || r.Header.Get("Authorization") != auth ||
					(r.Header.Get("x-api-key") == "fixture-claude") != (provider == "anthropic") {
					t.Fatal("unexpected destination, replay or credentials")
				}
				data, err := io.ReadAll(r.Body)
				var payload map[string]any
				if err != nil || json.Unmarshal(data, &payload) != nil || payload["model"] != "fixture-model" {
					t.Fatal("invalid provider request")
				}
				wire := string(data)
				for _, required := range []string{"read_document", "search_documents", `"image"`, "untrusted references", "Explain this passage"} {
					if !strings.Contains(wire, required) {
						t.Fatalf("missing %s", required)
					}
				}
				for _, marker := range []string{"fixture-excerpt", base64.StdEncoding.EncodeToString(page), "call_1"} {
					if strings.Contains(wire, marker) != (network == 2) {
						t.Fatal("missing tool result or unsolicited upload on first request")
					}
				}
				var first, final string
				switch provider {
				case "anthropic":
					if !strings.Contains(wire, `"input_schema"`) || (network == 2 && !strings.Contains(wire, `"tool_use_id":"call_1"`)) {
						t.Fatal("missing Claude tool schema/result")
					}
					first = `{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"read_document","id":"call_1","input":` + savedRead + `}]}`
					final = `{"content":[{"type":"text","text":"Answer"}]}`
				case "chatgpt":
					tools := payload["tools"].([]any)
					group := tools[0].(map[string]any)
					if len(tools) != 1 || group["type"] != "namespace" || group["name"] != "inkbot" || len(group["tools"].([]any)) != 2 ||
						payload["store"] != false || payload["stream"] != true || payload["previous_response_id"] != nil || payload["max_tool_calls"] != nil ||
						strings.Contains(wire, "private-summary") || strings.Contains(wire, "partial text") {
						t.Fatal("invalid plan route options or intermediate text exposed")
					}
					if network == 2 && (!strings.Contains(wire, `"type":"function_call_output"`) || !strings.Contains(wire, `"type":"input_image"`) ||
						!strings.Contains(wire, `"encrypted_content":"opaque"`) || strings.Count(wire, `"call_id":"call_1"`) != 2) {
						t.Fatal("missing stateless Responses call/result or duplicate call")
					}
					item := fmt.Sprintf(`{"type":"function_call","namespace":"inkbot","name":"read_document","call_id":"call_1","arguments":%q,"status":"completed"}`, savedRead)
					first = responsesData(`{"type":"response.output_text.delta","delta":"partial text"}`) + responsesData(`{"type":"response.output_item.done","item":`+item+`}`) +
						responsesData(`{"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","summary":[{"text":"private-summary"}],"encrypted_content":"opaque"},`+item+`]}}`)
					final = responsesData(`{"type":"response.output_text.delta","delta":"Answer"}`) + responsesDone
				default:
					if payload["stream"] != false || !strings.Contains(wire, `"function"`) {
						t.Fatal("expected non-streaming chat completions tools")
					}
					if network == 2 {
						messages := payload["messages"].([]any)
						if len(messages) != 5 || messages[2].(map[string]any)["role"] != "assistant" || messages[3].(map[string]any)["role"] != "tool" ||
							messages[3].(map[string]any)["tool_call_id"] != "call_1" || messages[4].(map[string]any)["role"] != "user" || !strings.Contains(wire, `"image_url"`) {
							t.Fatal("wrong tool/vision message ordering")
						}
					}
					first = fmt.Sprintf(`{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"type":"function","id":"call_1","function":{"name":"read_document","arguments":%q}}]}}]}`, savedRead)
					final = `{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Answer"}}]}`
				}
				if network == 1 {
					return testPlanResponse(200, first), nil
				}
				return testPlanResponse(200, final), nil
			})
			grant := toolGrant{images: true, invoke: func(_ context.Context, name string, args json.RawMessage) []block {
				executed++
				if name != "read_document" || string(args) != savedRead {
					t.Fatal("wrong document tool input")
				}
				return []block{{Type: "text", Text: "fixture-excerpt"}, imageBlock(page)}
			}}
			text, p := runQuestion(context.Background(), toolMessages(), grant, step)
			if p != nil || text != "Answer" || network != 2 || executed != 1 {
				t.Fatalf("expected exactly one invocation and follow-up; problem=%v, requests=%d tools=%d", p, network, executed)
			}
		})
	}
}

func TestPlanNeverExecutesUnfinishedCalls(t *testing.T) {
	item := `{"type":"function_call","namespace":"inkbot","name":"read_document","call_id":"one","arguments":"{}"}`
	done := responsesData(`{"type":"response.output_item.done","item":` + item + `}`)
	for _, stream := range []string{
		done, done + responsesData("[DONE]"), done + responsesData(`{"type":"response.incomplete"}`),
		done + responsesData(`{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}`),
		strings.Replace(done, "inkbot", "wrong-namespace", 1) + responsesDone,
		strings.Replace(done, `"arguments"`, `"status":"incomplete","arguments"`, 1) + responsesDone,
	} {
		grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block { t.Fatal("premature tool call"); return nil }}
		_, p := runQuestion(context.Background(), toolMessages(), grant, func(_ context.Context, turn *modelTurn) (string, *problem) {
			return readResponsesStream(strings.NewReader(stream), turn)
		})
		if p == nil {
			t.Fatal("invalid stream accepted")
		}
	}
}

func TestPlanContinuationCarriesOnlyValidatedItems(t *testing.T) {
	call := `{"type":"function_call","namespace":"inkbot","name":"search_documents","call_id":"call_1","arguments":"{\"query\":\"title\"}"}`
	stream := responsesData(`{"type":"response.output_item.done","item":{"type":"reasoning","id":"rs_1","encrypted_content":"opaque","summary":[{"text":"hidden"}]}}`) +
		responsesData(`{"type":"response.output_item.done","item":`+call+`}`)
	for _, terminal := range []string{responsesDone, responsesData(`{"type":"response.completed","response":{"output":[` + call + `]}}`)} {
		var turn modelTurn
		text, issue := readResponsesStream(strings.NewReader(stream+terminal), &turn)
		wire, _ := json.Marshal(turn.pending.replay)
		if issue != nil || text != "" || len(turn.pending.calls) != 1 || len(turn.pending.replay) != 2 ||
			turn.pending.replay[0]["id"] != "rs_1" || turn.pending.replay[0]["encrypted_content"] != "opaque" || strings.Contains(string(wire), "hidden") {
			t.Fatal("lost continuation, repeated the call or retained hidden text")
		}
	}
	other := strings.Replace(call, "call_1", "call_2", 1)
	var turn modelTurn
	_, issue := readResponsesStream(strings.NewReader(stream+responsesData(`{"type":"response.completed","response":{"output":[`+other+`]}}`)), &turn)
	if issue == nil || len(turn.pending.calls) != 0 {
		t.Fatal("accepted inconsistent terminal tool call")
	}
}

func TestToolBatchCapsAndCancellation(t *testing.T) {
	for _, count := range []int{maxDocumentCalls, maxDocumentCalls + 1} {
		calls := 0
		grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block {
			calls++
			return []block{{Type: "text", Text: "bounded"}}
		}}
		reply, issue := runQuestion(context.Background(), toolMessages(), grant, func(_ context.Context, turn *modelTurn) (string, *problem) {
			if len(turn.rounds) > 0 {
				body := map[string]any{}
				turn.addTools(body, "custom")
				if body["tool_choice"] != "none" {
					t.Fatal("did not request final answer at call limit")
				}
				return "Answer", nil
			}
			for i := 0; i < count; i++ {
				turn.pending.calls = append(turn.pending.calls, toolCall{id: fmt.Sprint(i), name: "read_document", args: json.RawMessage(`{"ref":"current","page":0}`)})
			}
			return "", nil
		})
		if count == maxDocumentCalls && (issue != nil || reply != "Answer" || calls != count) {
			t.Fatal("valid batch failed")
		}
		if count > maxDocumentCalls && (issue == nil || calls != 0) {
			t.Fatal("executed over-budget batch")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block {
		t.Fatal("opened document after cancel")
		return nil
	}}
	_, issue := runQuestion(ctx, toolMessages(), grant, func(_ context.Context, turn *modelTurn) (string, *problem) {
		cancel()
		turn.pending.calls = []toolCall{{id: "one", name: "read_document", args: json.RawMessage(savedRead)}}
		return "", nil
	})
	if issue == nil {
		t.Fatal("ignored cancellation")
	}
}

func TestToolBudgetAndPolicy(t *testing.T) {
	valid := toolCall{id: "one", name: "read_document", args: json.RawMessage(savedRead)}
	for _, bad := range []toolCall{
		valid, {id: "two", name: "run_command", args: valid.args}, {name: valid.name, args: valid.args},
		{id: "two", name: valid.name, args: json.RawMessage(`null`)}, {id: "two", name: valid.name, args: json.RawMessage(`{`)},
		{id: "two", name: valid.name, args: json.RawMessage(`{"private":"` + strings.Repeat("x", 2048) + `"}`)},
	} {
		grant := toolGrant{invoke: func(context.Context, string, json.RawMessage) []block { t.Fatal("invalid batch executed"); return nil }}
		_, p := runQuestion(context.Background(), toolMessages(), grant, func(_ context.Context, turn *modelTurn) (string, *problem) {
			turn.pending.calls = []toolCall{valid, bad}
			return "", nil
		})
		if p == nil || strings.Contains(p.message, "private") {
			t.Fatal("expected a private, fail-closed error")
		}
	}
	for _, tc := range []struct {
		name      string
		grant     bool
		output    []block
		wantSteps int
	}{
		{"rounds", false, []block{{Type: "text", Text: "reference"}}, 4},
		{"text size", false, []block{{Type: "text", Text: strings.Repeat("x", maxToolText+1)}}, 1},
		{"no image grant", false, []block{imageBlock([]byte("image"))}, 1},
		{"single page only", true, []block{imageBlock([]byte("image"))}, 2},
		{"image size", true, []block{imageBlock(make([]byte, maxPageBytes+1))}, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			steps := 0
			grant := toolGrant{images: tc.grant, invoke: func(context.Context, string, json.RawMessage) []block { return tc.output }}
			_, p := runQuestion(context.Background(), toolMessages(), grant, func(_ context.Context, turn *modelTurn) (string, *problem) {
				steps++
				call := valid
				call.id = fmt.Sprint(steps)
				turn.pending.calls = []toolCall{call}
				return "", nil
			})
			if p == nil || steps != tc.wantSteps {
				t.Fatalf("policy not enforced: %d requests", steps)
			}
		})
	}
}
