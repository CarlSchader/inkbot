package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"unicode/utf8"
)

// The caller supplies the bounded, no-redirect client, OAuth access token and
// a model from that account's catalog. Never replay a turn or change payers.
func chatGPTReply(ctx context.Context, client *http.Client, token, model string, messages []apiMessage) (string, *problem) {
	if strings.TrimSpace(token) == "" || strings.TrimSpace(model) == "" {
		return "", &problem{401, "Check your ChatGPT sign-in and model selection."}
	}
	input, ok := responsesInput(messages)
	if !ok {
		return "", &problem{400, "Invalid ChatGPT history. Start a new chat."}
	}
	body, err := json.Marshal(map[string]any{
		"model":        model,
		"instructions": systemPrompt,
		"input":        input,
		"store":        false,
		"stream":       true,
	})
	if err != nil {
		return "", &problem{500, "Could not prepare the chat."}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://api.openai.com/v1/responses", bytes.NewReader(body))
	if err != nil {
		return "", &problem{500, "Could not prepare the ChatGPT request."}
	}
	req.GetBody = nil
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	resp, err := client.Do(req)
	if err != nil {
		return "", responsesNetworkProblem(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		// Direct admission can return only a diagnostic detail, not an API error.
		var envelope struct{ Error responsesError }
		const limit = 32 << 10
		data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
		if err != nil || len(data) > limit || json.Unmarshal(data, &envelope) != nil {
			return "", responsesProblem(resp.StatusCode, responsesError{})
		}
		return "", responsesProblem(resp.StatusCode, envelope.Error)
	}
	return readResponsesStream(resp.Body)
}

// Replay the prepared conversation, not a server-side response ID. In particular,
// keep the current location, view, pen input and their labels in user block order.
func responsesInput(messages []apiMessage) ([]map[string]any, bool) {
	if len(messages)%2 != 1 || len(messages) > maxMessages {
		return nil, false
	}
	input := make([]map[string]any, 0, len(messages))
	for i, m := range messages {
		if i%2 == 1 {
			if m.Role != "assistant" || len(m.Content) != 1 || m.Content[0].Type != "text" {
				return nil, false
			}
			input = append(input, map[string]any{"role": m.Role, "content": m.Content[0].Text})
			continue
		}
		if m.Role != "user" || len(m.Content) == 0 {
			return nil, false
		}
		parts := make([]map[string]string, 0, len(m.Content))
		for _, b := range m.Content {
			switch b.Type {
			case "text":
				parts = append(parts, map[string]string{"type": "input_text", "text": b.Text})
			case "image":
				s := b.Source
				if s == nil || s.Type != "base64" || s.MediaType != "image/png" || len(s.Data) == 0 {
					return nil, false
				}
				parts = append(parts, map[string]string{
					"type":      "input_image",
					"detail":    "auto",
					"image_url": pagePrefix + base64.StdEncoding.EncodeToString(s.Data),
				})
			default:
				return nil, false
			}
		}
		input = append(input, map[string]any{"role": m.Role, "content": parts})
	}
	return input, true
}

type responsesError struct{ Code, Param string }

type responsesEvent struct {
	Type, Text, Refusal string
	Delta               *string
	Code, Param         string
	Error               *responsesError
	Response            struct {
		Status string
		Error  *responsesError
		Output []struct {
			Type, Role string
			Content    []struct{ Type, Text, Refusal string }
		}
	}
}

// Use the final snapshot only if the stream contained no visible text parts.
func (e *responsesEvent) appendFinalText(reply *strings.Builder) {
	for _, item := range e.Response.Output {
		if item.Type != "message" || item.Role != "assistant" {
			continue
		}
		for _, part := range item.Content {
			switch part.Type {
			case "output_text":
				reply.WriteString(part.Text)
			case "refusal":
				reply.WriteString(part.Refusal)
			}
		}
	}
}

// A plan restriction may arrive *after* text. Only release the reply on a
// completed event, never on EOF, [DONE], or a single content part's done event.
func readResponsesStream(r io.Reader) (string, *problem) {
	const maxEvent = 256 << 10
	scan := bufio.NewScanner(io.LimitReader(r, 4<<20))
	scan.Buffer(nil, maxEvent)
	invalid := &problem{502, "Invalid response from ChatGPT."}
	var data []byte
	var reply strings.Builder
	var deltas bool
	for lines := 0; scan.Scan(); lines++ {
		if lines >= 64<<10 { // bound work even for tiny events and comments
			return "", invalid
		}
		line := scan.Bytes()
		if len(line) != 0 {
			// SSE joins data fields with newlines. Ignore comments and other
			// fields; the Responses JSON carries the event type.
			if field, ok := bytes.CutPrefix(line, []byte("data:")); ok {
				if len(data)+len(field)+1 > maxEvent {
					return "", invalid
				}
				data = append(data, field...)
				data = append(data, '\n')
			}
			continue
		}
		if len(data) == 0 {
			continue
		}
		if bytes.Equal(bytes.TrimSpace(data), []byte("[DONE]")) {
			break
		}
		var e responsesEvent
		if !utf8.Valid(data) || json.Unmarshal(data, &e) != nil {
			return "", invalid
		}
		data = data[:0]
		if e.Response.Error != nil {
			return "", responsesProblem(502, *e.Response.Error)
		}
		if e.Error != nil {
			return "", responsesProblem(502, *e.Error)
		}
		switch e.Type {
		case "":
			return "", invalid
		case "error", "response.failed", "response.error":
			return "", responsesProblem(502, responsesError{e.Code, e.Param})
		case "response.incomplete", "response.cancelled":
			return "", &problem{502, "ChatGPT could not finish the reply. Try a shorter question."}
		case "response.output_text.delta", "response.refusal.delta":
			if e.Delta == nil {
				return "", invalid
			}
			reply.WriteString(*e.Delta)
			deltas = true
		case "response.output_text.done", "response.refusal.done":
			if !deltas {
				if e.Type == "response.refusal.done" {
					reply.WriteString(e.Refusal)
				} else {
					reply.WriteString(e.Text)
				}
			}
			deltas = false
		case "response.completed":
			if e.Response.Status != "" && e.Response.Status != "completed" {
				return "", invalid
			}
			if reply.Len() == 0 {
				e.appendFinalText(&reply)
			}
			text := strings.TrimSpace(reply.String())
			if text == "" || reply.Len() > maxReplyBytes {
				return "", &problem{502, "ChatGPT did not return a usable text reply. Try a shorter question."}
			}
			return text, nil
		}
		if reply.Len() > maxReplyBytes {
			return "", &problem{502, "ChatGPT reply too long. Ask for a shorter answer."}
		}
	}
	if err := scan.Err(); err != nil {
		if errors.Is(err, bufio.ErrTooLong) {
			return "", invalid
		}
		return "", responsesNetworkProblem(err)
	}
	return "", &problem{502, "ChatGPT stream ended before completion. Try again later."}
}

func responsesNetworkProblem(err error) *problem {
	var e net.Error
	if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &e) && e.Timeout()) {
		return &problem{504, "ChatGPT timed out. Try again later."}
	}
	return &problem{502, "Could not reach ChatGPT. Check Wi-Fi, the tablet clock and trusted certificates."}
}

// Never echo provider messages, diagnostic details, identifiers or network errors.
func responsesProblem(status int, failure responsesError) *problem {
	switch failure.Code {
	case "subscription_sharing_usage_limit_exceeded":
		return &problem{429, "ChatGPT usage limit reached. Manage usage: https://chatgpt.com/settings/usage"}
	case "subscription_sharing_usage_unavailable":
		return &problem{503, "ChatGPT usage could not be checked. Try again later."}
	case "subscription_sharing_user_unavailable":
		return &problem{503, "ChatGPT account or workspace temporarily unavailable. Try again later."}
	case "subscription_sharing_user_not_eligible":
		return &problem{403, "ChatGPT plan usage is not available for this account or workspace."}
	case "subscription_sharing_route_not_supported":
		return &problem{403, "ChatGPT plan usage is not supported on this route. Check the InkBot integration."}
	case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
		return &problem{403, "ChatGPT plan usage is not authorized. Check your account and permissions."}
	case "subscription_sharing_invalid_user":
		status = 401
	case "subscription_sharing_unsupported_capability":
		if failure.Param == "model" {
			return &problem{400, "Model unavailable for ChatGPT plan usage. Choose another model."}
		}
		return &problem{400, "Unsupported ChatGPT input or feature. Try text only or choose another model."}
	case "model_not_found":
		status = 404
	case "context_length_exceeded":
		status = 413
	case "rate_limit_exceeded":
		status = 429
	}
	switch status {
	case 400:
		return &problem{400, "ChatGPT rejected the request. Check the model, images and chat length."}
	case 401:
		return &problem{401, "Check your ChatGPT sign-in, selected account and plan permissions."}
	case 402, 403:
		return &problem{status, "ChatGPT access restricted. Check account permissions and workspace or region restrictions."}
	case 404:
		return &problem{404, "ChatGPT model unavailable. Choose another model."}
	case 413:
		return &problem{413, "Chat too large for ChatGPT. Start a new chat."}
	case 429:
		return &problem{429, "ChatGPT rate limit reached. Wait before retrying."}
	case 500, 503, 504, 529:
		return &problem{503, "ChatGPT is temporarily unavailable. Try again later."}
	default:
		return &problem{502, "ChatGPT could not complete the reply. Try again later."}
	}
}
