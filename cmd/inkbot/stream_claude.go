package main

import (
	"bytes"
	"encoding/json"
	"io"
	"strings"
)

type claudeEvent struct {
	Type    string
	Index   *int
	Message struct{ Role, Type string }
	Error   *struct{ Type string }
	Block   struct {
		Type, Text, Name, ID string
		Input                json.RawMessage
	} `json:"content_block"`
	Delta struct {
		Type       string
		Text       *string
		Partial    *string `json:"partial_json"`
		StopReason string  `json:"stop_reason"`
	}
}

// Claude streams one typed block at a time. Never interpret a delta without
// its matching block type/index, or execute a closed tool block before the
// message's own stop reason and terminal message_stop have both arrived.
func readClaudeStream(r io.Reader, t *modelTurn) (string, *problem) {
	events := newProviderEvents(r)
	invalid := &problem{502, "Invalid or incomplete response from Claude."}
	var reply strings.Builder
	var calls []toolCall
	var input json.RawMessage
	var active, stop string
	var started, newText bool
	index := 0
	for {
		if err := events.next(); err != nil {
			if err == io.EOF || err == errSSE {
				return "", invalid
			}
			return "", networkProblem(err)
		}
		var e claudeEvent
		if json.Unmarshal(events.data, &e) != nil || !events.matches(e.Type) {
			return "", invalid
		}
		if e.Error != nil {
			switch e.Error.Type {
			case "rate_limit_error":
				return "", claudeProblem(429)
			case "overloaded_error", "api_error":
				return "", claudeProblem(503)
			default:
				return "", invalid
			}
		}
		if e.Type == "ping" {
			continue
		}
		if e.Type == "message_start" {
			if started || (e.Message.Role != "" && e.Message.Role != "assistant") || (e.Message.Type != "" && e.Message.Type != "message") {
				return "", invalid
			}
			started = true
			continue
		}
		if !started || (stop != "" && e.Type != "message_stop") {
			return "", invalid
		}
		var visible string
		switch e.Type {
		case "content_block_start":
			if active != "" || e.Index == nil || *e.Index != index {
				return "", invalid
			}
			active = e.Block.Type
			switch active {
			case "text":
				newText, visible = true, e.Block.Text
			case "tool_use":
				if len(calls) >= maxDocumentCalls || len(e.Block.ID) > 256 || len(e.Block.Name) > 64 || len(e.Block.Input) > 2048 {
					return "", toolProblem()
				}
				input = e.Block.Input
				calls = append(calls, toolCall{id: e.Block.ID, name: e.Block.Name})
			case "thinking", "redacted_thinking":
				// Neither a thought nor a signature is assistant text.
			default:
				return "", invalid
			}
		case "content_block_delta":
			if active == "" || e.Index == nil || *e.Index != index {
				return "", invalid
			}
			switch e.Delta.Type {
			case "text_delta":
				if active != "text" || e.Delta.Text == nil {
					return "", invalid
				}
				visible = *e.Delta.Text
			case "input_json_delta":
				if active != "tool_use" || e.Delta.Partial == nil || (len(input) != 0 && !bytes.Equal(input, []byte("{}"))) {
					return "", toolProblem()
				}
				call := &calls[len(calls)-1]
				if len(call.args)+len(*e.Delta.Partial) > 2048 {
					return "", toolProblem()
				}
				call.args = append(call.args, (*e.Delta.Partial)...)
			case "thinking_delta", "signature_delta":
				if active != "thinking" {
					return "", invalid
				}
			case "citations_delta":
				if active != "text" {
					return "", invalid
				}
			default:
				return "", invalid
			}
		case "content_block_stop":
			if active == "" || e.Index == nil || *e.Index != index {
				return "", invalid
			}
			if active == "tool_use" && len(calls[len(calls)-1].args) == 0 {
				calls[len(calls)-1].args = input
			}
			active = ""
			index++
		case "message_delta":
			if active != "" {
				return "", invalid
			}
			stop = e.Delta.StopReason
			switch stop {
			case "", "end_turn", "stop_sequence", "tool_use":
			default: // max_tokens, refusal, context limit, or unsupported stop
				return "", &problem{502, "Claude could not finish the reply. Try a shorter question."}
			}
		case "message_stop":
			if active != "" || stop == "" {
				return "", invalid
			}
			if stop == "tool_use" || len(calls) != 0 {
				if stop != "tool_use" || len(calls) == 0 {
					return "", toolProblem()
				}
				t.pending.calls = calls
				return "", nil
			}
			text := strings.TrimSpace(reply.String())
			if text == "" {
				return "", invalid
			}
			return text, nil
		default:
			return "", invalid
		}
		if visible != "" {
			if newText && reply.Len() != 0 {
				visible = "\n" + visible
			}
			newText = false
			if issue := t.appendVisible(&reply, visible); issue != nil {
				return "", issue
			}
		}
	}
}
