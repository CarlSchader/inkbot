package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"slices"
	"strings"
)

type completionChunk struct {
	Object  string
	Error   json.RawMessage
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

// OpenRouter sometimes repeats the finished choice in place of choices:[].
// This is only a receipt, never another source of text or calls. Inspect its
// exact shape instead of treating absent/null fields as Go zero values.
func openRouterTrailer(data []byte, finish string) bool {
	if !json.Valid(data) {
		return false
	}
	// The envelope can carry provider-specific metadata. Don't limit it to
	// one vendor's list of keys, but never ignore a competing output or error.
	header := trailerFields(data)
	for _, field := range []string{"error", "message", "delta", "content", "text", "refusal", "tool_calls", "function_call", "finish_reason"} {
		if hasProviderError(header[field]) {
			return false
		}
	}
	var choices []json.RawMessage
	if obj := header["object"]; (hasProviderError(obj) && string(obj) != `"chat.completion.chunk"`) ||
		decodeList(header["choices"], &choices, 1) != nil {
		return false
	}
	if len(choices) == 0 {
		return true // conventional usage-only chunk
	}
	choice := trailerFields(choices[0], "index", "finish_reason", "native_finish_reason", "logprobs", "delta")
	var reason string
	if string(choice["index"]) != "0" || json.Unmarshal(choice["finish_reason"], &reason) != nil || reason != finish ||
		len(header["usage"]) == 0 || header["usage"][0] != '{' {
		return false
	}
	delta := trailerFields(choice["delta"], "role", "content", "refusal", "reasoning", "reasoning_content",
		"reasoning_details", "tool_calls", "annotations", "images")
	for name, value := range delta {
		if !hasProviderError(value) { // null
			continue
		}
		switch name {
		case "tool_calls", "reasoning_details", "annotations", "images":
			var empty []json.RawMessage
			if decodeList(value, &empty, 0) != nil {
				return false
			}
		default:
			if string(value) != `""` && !(name == "role" && string(value) == `"assistant"`) {
				return false
			}
		}
	}
	return delta != nil
}

// The SSE event is already bounded and valid JSON. Reject duplicate keys (even
// escaped spellings), competing payloads and non-null errors at each level.
func trailerFields(data []byte, allowed ...string) map[string]json.RawMessage {
	d := json.NewDecoder(bytes.NewReader(data))
	if start, err := d.Token(); err != nil || start != json.Delim('{') {
		return nil
	}
	fields := make(map[string]json.RawMessage)
	for d.More() {
		field, err := d.Token()
		name, ok := field.(string)
		key := strings.ToLower(name)
		var value json.RawMessage
		if err != nil || !ok || fields[key] != nil || len(fields) >= 64 || d.Decode(&value) != nil {
			return nil
		}
		if len(allowed) != 0 && (name != key || (!slices.Contains(allowed, key) && hasProviderError(value))) {
			return nil
		}
		fields[key] = value
	}
	return fields
}

func openRouterFailure(reason string) *problem {
	return &problem{502, reason + " Not saved in InkBot. Retry may cost extra."}
}

// Only called for an already rejected, fully decoded event. Never show raw
// provider text or diagnose a conflicting output, duplicate key or tool call.
func openRouterFailedFinish(data []byte, finish string) *problem {
	unknown := streamProblem(errSSE)
	header := trailerFields(data, "id", "model", "object", "provider", "created", "system_fingerprint", "choices", "error")
	var choices []json.RawMessage
	if obj := header["object"]; (obj != nil && string(obj) != `"chat.completion.chunk"`) ||
		decodeList(header["choices"], &choices, 1) != nil || len(choices) != 1 {
		return unknown
	}
	choice := trailerFields(choices[0], "index", "finish_reason", "native_finish_reason", "delta")
	delta := trailerFields(choice["delta"], "role", "content")
	if string(choice["index"]) != "0" || delta == nil ||
		(hasProviderError(delta["role"]) && string(delta["role"]) != `"assistant"`) ||
		(hasProviderError(delta["content"]) && string(delta["content"]) != `""`) {
		return unknown
	}
	if raw := choice["native_finish_reason"]; hasProviderError(raw) {
		var native string
		if json.Unmarshal(raw, &native) != nil || (!strings.EqualFold(native, finish) &&
			!(finish == "length" && strings.EqualFold(native, "max_tokens"))) {
			return unknown
		}
	}
	if finish == "error" {
		fields := trailerFields(header["error"], "code", "message", "metadata")
		var code int
		var message string
		if json.Unmarshal(fields["code"], &code) != nil || code < 400 || code > 599 ||
			json.Unmarshal(fields["message"], &message) != nil || strings.TrimSpace(message) == "" ||
			(hasProviderError(fields["metadata"]) && fields["metadata"][0] != '{') {
			return unknown
		}
		return openRouterFailure("OpenRouter error.")
	}
	if !hasProviderError(header["error"]) {
		switch finish {
		case "length":
			return openRouterFailure("Reply limit hit.")
		case "content_filter":
			return openRouterFailure("Reply filtered.")
		}
	}
	return unknown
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
			if provider == "openrouter" && (err == io.EOF || err == io.ErrUnexpectedEOF) {
				return "", openRouterFailure("Stream cut short.")
			}
			return "", streamProblem(err)
		}
		if !events.matches("") {
			return "", invalid
		}
		if events.done() {
			break
		}
		if finish != "" && provider == "openrouter" {
			// Only [DONE] may follow either OpenRouter trailer.
			if usageTrailer || !openRouterTrailer(events.data, finish) {
				return "", openRouterFailure("Invalid reply ending.")
			}
			usageTrailer = true
			continue
		}
		var chunk completionChunk
		if json.Unmarshal(events.data, &chunk) != nil || (chunk.Object != "" && chunk.Object != "chat.completion.chunk") ||
			chunk.Choices == nil || len(chunk.Choices) > 1 {
			return "", invalid
		}
		if provider == "openrouter" && len(chunk.Choices) == 1 && calls.count == 0 && !refusal {
			switch reason := chunk.Choices[0].Finish; reason {
			case "length", "content_filter", "error":
				return "", openRouterFailedFinish(events.data, reason)
			}
		}
		if hasProviderError(chunk.Error) {
			return "", invalid
		}
		if len(chunk.Choices) == 0 { // optional usage-only chunk
			continue
		}
		choice := chunk.Choices[0]
		d := choice.Delta
		if choice.Index != 0 || hasProviderError(choice.Error) || hasProviderError(d.Error) || hasProviderError(d.Legacy) || finish != "" ||
			(d.Role != "" && d.Role != "assistant") || (choice.Finish != "" && choice.Finish != "stop" && choice.Finish != "tool_calls") {
			return "", invalid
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
