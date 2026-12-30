package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"
)

// These providers use only the separately selected profile. In particular,
// neither the ChatGPT plan grant nor any other provider key is a fallback.
type completionsClient struct {
	profile providerProfile
	http    *http.Client
}

func newCompletionsClient(profile providerProfile) *completionsClient {
	client := openAIHTTP()
	if profile.TimeoutSeconds > 0 {
		client.Timeout = time.Duration(profile.TimeoutSeconds) * time.Second
	}
	// A private endpoint (including explicitly approved HTTP) must not be
	// routed through a proxy selected by a process environment variable.
	client.Transport = &http.Transport{
		ForceAttemptHTTP2: true, TLSHandshakeTimeout: 10 * time.Second, IdleConnTimeout: 30 * time.Second,
	}
	return &completionsClient{profile: profile, http: client}
}

func chatContent(content []block) any {
	var text []string
	var parts []any
	for _, b := range content {
		if b.Type == "text" {
			text = append(text, b.Text)
			parts = append(parts, map[string]any{"type": "text", "text": b.Text})
		} else {
			url := pagePrefix + base64.StdEncoding.EncodeToString(b.Source.Data)
			parts = append(parts, map[string]any{"type": "image_url", "image_url": map[string]string{"url": url}})
		}
	}
	if len(parts) == len(text) { // also works with text-only local servers
		return strings.Join(text, "\n\n")
	}
	return parts
}

func chatCompletionsMessages(t *modelTurn) []any {
	messages := []any{map[string]any{"role": "system", "content": t.prompt()}}
	for _, m := range t.messages {
		messages = append(messages, map[string]any{"role": m.Role, "content": chatContent(m.Content)})
	}
	for _, round := range t.rounds {
		var calls []any
		for _, c := range round.calls {
			calls = append(calls, map[string]any{"id": c.id, "type": "function",
				"function": map[string]string{"name": c.name, "arguments": string(c.args)}})
		}
		messages = append(messages, map[string]any{"role": "assistant", "content": nil, "tool_calls": calls})
		// Chat Completions accepts only text as a tool result. Put a granted
		// page image in a labeled user block *after* all call IDs are answered.
		var images []block
		for _, c := range round.calls {
			var text []string
			for _, b := range c.result {
				if b.Type == "text" {
					text = append(text, b.Text)
				} else {
					text = append(text, "Saved page image follows as a separate reference.")
					images = append(images, block{Type: "text", Text: "Saved page tool output (reference only):"}, b)
				}
			}
			messages = append(messages, map[string]any{"role": "tool", "tool_call_id": c.id, "content": strings.Join(text, "\n")})
		}
		if len(images) > 0 {
			messages = append(messages, map[string]any{"role": "user", "content": chatContent(images)})
		}
	}
	return messages
}

func (c *completionsClient) step(ctx context.Context, t *modelTurn) (string, *problem) {
	stream := t.stream != nil && !c.profile.DisableStreaming
	payload := map[string]any{"model": c.profile.Model, "messages": chatCompletionsMessages(t), "stream": stream}
	maxTokens := defaultMaxTokens
	if c.profile.MaxTokens > 0 {
		maxTokens = c.profile.MaxTokens
	}
	if c.profile.Provider == "openai" {
		payload["max_completion_tokens"] = maxTokens
		payload["store"] = false
	} else {
		payload["max_tokens"] = maxTokens
	}
	t.addTools(payload, c.profile.Provider)
	// OpenRouter otherwise treats tools as a preference and may silently
	// ignore them. Filter endpoints, never pick another model or force a call.
	webRoute := c.profile.Provider == "openrouter" && c.profile.Tools && t.grant.requireWebTools && t.grant.web != nil
	if webRoute {
		payload["provider"] = map[string]bool{"require_parameters": true}
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return "", &problem{500, "Could not prepare the chat."}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.profile.Endpoint, bytes.NewReader(body))
	if err != nil {
		return "", &problem{500, "Invalid provider settings."}
	}
	req.GetBody = nil
	req.Header.Set("Content-Type", "application/json")
	if stream {
		req.Header.Set("Accept", "text/event-stream")
	}
	if c.profile.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+c.profile.APIKey)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		if errors.Is(err, context.DeadlineExceeded) {
			return "", &problem{504, "The selected provider timed out. Try again later."}
		}
		return "", &problem{502, "Cannot reach the selected provider. Check network access, server settings and trusted certificates."}
	}
	defer resp.Body.Close()
	if webRoute && (resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusServiceUnavailable) {
		return "", &problem{resp.StatusCode, "OpenRouter unavailable for this request. Check the model and tool support. For plain chat, turn off Web and Saved text."}
	}
	if resp.StatusCode != 200 {
		return "", completionsProblem(resp.StatusCode)
	}
	if stream {
		return readCompletionsStream(resp, t, c.profile.Provider)
	}
	return readCompletionsJSON(resp.Body, t)
}

func readCompletionsJSON(r io.Reader, t *modelTurn) (string, *problem) {
	var out struct {
		Error   json.RawMessage
		Choices []struct {
			Error   json.RawMessage
			Finish  string `json:"finish_reason"`
			Message struct {
				Role, Content, Refusal string
				Error                  json.RawMessage
				Calls                  []struct {
					ID, Type string
					Function struct{ Name, Arguments string }
				} `json:"tool_calls"`
			}
		}
	}
	invalid := &problem{502, "Invalid or incomplete response from the selected provider."}
	if !readProviderJSON(r, &out) || len(out.Choices) != 1 || hasProviderError(out.Error) {
		return "", invalid
	}
	choice := out.Choices[0]
	m := choice.Message
	if hasProviderError(choice.Error) || hasProviderError(m.Error) || (m.Role != "" && m.Role != "assistant") ||
		(choice.Finish != "" && choice.Finish != "stop" && choice.Finish != "tool_calls") {
		return "", invalid
	}
	for _, fn := range m.Calls {
		if fn.Type != "function" || m.Refusal != "" || choice.Finish != "tool_calls" {
			return "", toolProblem()
		}
		t.pending.calls = append(t.pending.calls, toolCall{id: fn.ID, name: fn.Function.Name, args: json.RawMessage(fn.Function.Arguments)})
	}
	if len(m.Calls) != 0 {
		return "", nil
	}
	text := strings.TrimSpace(m.Content)
	if text == "" {
		text = strings.TrimSpace(m.Refusal)
	}
	if choice.Finish == "tool_calls" || text == "" || len(text) > maxReplyBytes {
		return "", invalid
	}
	return text, nil
}

func completionsProblem(status int) *problem {
	switch status {
	case 400, 422:
		return &problem{400, "Provider rejected the request. Check the selected model, tool and image support, or shorten the chat."}
	case 401, 402, 403:
		return &problem{status, "Provider denied access. Check this profile’s credentials, permissions and usage limits."}
	case 404:
		return &problem{404, "Model or endpoint not found. Check the selected provider profile."}
	case 413:
		return &problem{413, "Chat too large for this model. Start a new chat."}
	case 429:
		return &problem{429, "Provider limit reached. Wait before retrying."}
	case 500, 502, 503, 504:
		return &problem{503, "Provider unavailable. Please try again later."}
	default:
		return &problem{502, "Unexpected response from the selected provider."}
	}
}
