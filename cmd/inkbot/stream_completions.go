package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"strings"
)

type completionChunk struct {
	Object  string
	Error   json.RawMessage
	Usage   json.RawMessage
	Choices []struct {
		Index  int
		Error  json.RawMessage
		Finish string `json:"finish_reason"`
		Delta  struct {
			Role, Content, Refusal string
			Error                  json.RawMessage
			Calls                  []callFragment  `json:"tool_calls"`
			Legacy                 json.RawMessage `json:"function_call"`
		}
	}
}

type callFragment struct {
	Index    *int
	ID, Type string
	Function struct{ Name, Arguments string }
}

// Parallel tool calls can be interleaved. Their argument fragments are
// strings, not individually valid JSON; validate all joined calls in run().
type completionCalls struct {
	calls    [maxDocumentCalls]toolCall
	function [maxDocumentCalls]bool
	count    int
}

func (batch *completionCalls) add(part callFragment) bool {
	if part.Index == nil || *part.Index < 0 || *part.Index >= len(batch.calls) {
		return false
	}
	i := *part.Index
	batch.count = max(batch.count, i+1)
	c := &batch.calls[i]
	if part.Type != "" {
		if part.Type != "function" {
			return false
		}
		batch.function[i] = true
	}
	if part.ID != "" {
		if len(part.ID) > 256 || (c.id != "" && c.id != part.ID) {
			return false
		}
		c.id = part.ID
	}
	if name := part.Function.Name; name != "" && name != c.name {
		if len(c.name)+len(name) > 64 {
			return false
		}
		c.name += name
	}
	if len(c.args)+len(part.Function.Arguments) > 2048 {
		return false
	}
	c.args = append(c.args, part.Function.Arguments...)
	return true
}

func hasProviderError(raw json.RawMessage) bool {
	return len(raw) != 0 && !bytes.Equal(raw, []byte("null"))
}

// Some local Chat Completions servers ignore stream:true and send one normal
// JSON completion. Accept it on this same request, without replaying a prompt
// or pretending it streamed. An advertised SSE response must actually finish.
func readCompletionsStream(resp *http.Response, t *modelTurn, provider string) (string, *problem) {
	var r io.Reader = resp.Body
	if provider == "custom" && !strings.HasPrefix(strings.ToLower(resp.Header.Get("Content-Type")), "text/event-stream") {
		peek := bufio.NewReader(r)
		r = peek
		for i := 1; i <= peek.Size(); i++ {
			prefix, err := peek.Peek(i)
			if err != nil {
				return "", streamProblem(err)
			}
			if c := prefix[i-1]; c == '{' {
				return readCompletionsJSON(r, t)
			} else if c != ' ' && c != '\r' && c != '\n' && c != '\t' {
				break
			}
		}
	}
	events := newProviderEvents(r)
	var reply strings.Builder
	var finish string
	var refusal, usageTrailer bool
	var calls completionCalls
	invalid := streamProblem(errSSE)
	for {
		if err := events.next(); err != nil {
			return "", streamProblem(err)
		}
		if !events.matches("") {
			return "", invalid
		}
		if events.done() {
			break
		}
		if usageTrailer {
			return "", invalid // Only [DONE] may follow the repeated finish.
		}
		var chunk completionChunk
		if json.Unmarshal(events.data, &chunk) != nil || hasProviderError(chunk.Error) ||
			(chunk.Object != "" && chunk.Object != "chat.completion.chunk") || chunk.Choices == nil || len(chunk.Choices) > 1 {
			return "", invalid
		}
		if len(chunk.Choices) == 0 { // optional usage-only chunk
			continue
		}
		choice := chunk.Choices[0]
		d := choice.Delta
		if choice.Index != 0 || hasProviderError(choice.Error) || hasProviderError(d.Error) || hasProviderError(d.Legacy) ||
			(d.Role != "" && d.Role != "assistant") || (choice.Finish != "" && choice.Finish != "stop" && choice.Finish != "tool_calls") {
			return "", invalid
		}
		if finish != "" {
			// OpenRouter may repeat the finished choice instead of sending
			// choices:[] with usage. Never append text or extend a tool call here.
			if provider != "openrouter" || choice.Finish != finish || len(chunk.Usage) == 0 || chunk.Usage[0] != '{' ||
				d.Content != "" || d.Refusal != "" || len(d.Calls) != 0 {
				return "", invalid
			}
			usageTrailer = true
			continue
		}
		for _, part := range d.Calls {
			if !calls.add(part) {
				return "", toolProblem()
			}
		}
		visible := d.Content
		if d.Refusal != "" {
			if d.Content != "" || (!refusal && reply.Len() > 0) {
				return "", invalid
			}
			refusal, visible = true, d.Refusal
		} else if refusal && d.Content != "" {
			return "", invalid
		}
		if issue := t.appendVisible(&reply, visible); issue != nil {
			return "", issue
		}
		finish = choice.Finish
	}
	// A finish_reason alone may still be followed by a provider error.
	// Require both that reason and [DONE] before releasing any tool calls.
	if finish == "tool_calls" || calls.count > 0 {
		if finish != "tool_calls" || calls.count == 0 || refusal {
			return "", toolProblem()
		}
		for i := 0; i < calls.count; i++ {
			if !calls.function[i] || calls.calls[i].id == "" {
				return "", toolProblem()
			}
		}
		t.pending.calls = calls.calls[:calls.count]
		return "", nil
	}
	text := strings.TrimSpace(reply.String())
	if finish != "stop" || text == "" {
		return "", invalid
	}
	return text, nil
}
