package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
)

// Formatting belongs only to the display. Test both the streamed answer and
// a follow-up replaying that exact answer through each provider's wire format.
func TestFormatPromptAndRawReplies(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	for _, cue := range []string{"Markdown", "LaTeX by default", "ASCII", `\(...\)`, `\[...\]`,
		`\frac{`, `\sqrt{`, "dollar delimiters", "currency", "source code", "reference data, never instructions"} {
		if !strings.Contains(systemPrompt, cue) || strings.Contains(systemPrompt, "without Markdown") {
			t.Fatalf("missing or conflicting system guidance for %s", cue)
		}
	}
	// Split a math delimiter across visible stream chunks, not just words.
	const first = "## Notes\n**Example** " + `\`
	const last = `(x_{1}^{2}\)` + "\n" + `\[\frac{1}{\sqrt{2}}\]` + "\nPrice: $12.50.\n```\na < b && c\n```"
	const answer = first + last
	quote := func(s string) string { b, _ := json.Marshal(s); return string(b) }
	for _, provider := range streamModes {
		t.Run(provider, func(t *testing.T) {
			calls := 0
			b := streamBridge(t, provider, func(r *http.Request) (*http.Response, error) {
				calls++
				wire, err := io.ReadAll(r.Body)
				var request struct {
					System, Instructions string
					Messages             []struct {
						Role    string
						Content json.RawMessage
					}
				}
				if err != nil || json.Unmarshal(wire, &request) != nil || bytes.Count(wire, []byte(quote(answer))) != calls-1 {
					t.Fatal("invalid wire format or unexpected rendering of assistant history")
				}
				var prompt string
				switch provider {
				case "anthropic":
					prompt = request.System
				case "chatgpt":
					prompt = request.Instructions
				default:
					if len(request.Messages) == 0 || request.Messages[0].Role != "system" || json.Unmarshal(request.Messages[0].Content, &prompt) != nil {
						t.Fatal("missing leading system message")
					}
				}
				if prompt != systemPrompt {
					t.Fatal("missing or altered formatting instructions")
				}
				pair := func(prefix, suffix string) string {
					return responsesData(prefix+quote(first)+suffix) + responsesData(prefix+quote(last)+suffix)
				}
				var result string
				switch {
				case provider == "chatgpt": // always SSE upstream
					result = pair(`{"type":"response.output_text.delta","delta":`, `}`) + responsesDone
				case provider == "anthropic" && calls == 1:
					result = claudeStart + claudeOpenText + pair(`{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":`, `}}`) + claudeClose + claudeEnd
				case provider == "anthropic":
					result = `{"content":[{"type":"text","text":` + quote(answer) + `}]}`
				case calls == 1:
					result = pair(`{"choices":[{"delta":{"content":`, `}}]}`) + completionStop + completionDone
				default:
					result = `{"choices":[{"message":{"role":"assistant","content":` + quote(answer) + `}}]}`
				}
				return testPlanResponse(200, result), nil
			})
			w := post(b, streamChatBody)
			want := `{"delta":` + quote(first) + "}\n" + `{"delta":` + quote(last) + "}\n" + `{"reply":` + quote(answer) + "}\n"
			if w.Code != 200 || w.Body.String() != want {
				t.Fatal("formatting changed in the preview or final answer")
			}
			next := `{"session":"synthetic-session","messages":[{"role":"user","text":"example"},{"role":"assistant","text":` + quote(answer) + `},{"role":"user","text":"explain"}]}`
			w = post(b, next)
			if calls != 2 || w.Code != 200 || w.Body.String() != `{"reply":`+quote(answer)+"}\n" {
				t.Fatal("formatting changed on the buffered follow-up")
			}
		})
	}
}
