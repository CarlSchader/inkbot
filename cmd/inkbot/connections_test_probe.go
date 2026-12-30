package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	probeTimeout       = 7 * time.Second
	maxProbeBodyBytes  = 512 << 10
	maxProbeModelsScan = 2048
)

// Public reachability summary only. Never echo API keys, raw server errors,
// response bodies, headers or URL paths.
type connectionTestResult struct {
	OK         bool   `json:"ok"`
	Reachable  bool   `json:"reachable"`
	ModelCount *int   `json:"modelCount,omitempty"`
	ModelFound *bool  `json:"modelFound,omitempty"`
	HTTPStatus int    `json:"httpStatus,omitempty"`
	LatencyMs  int64  `json:"latencyMs,omitempty"`
	Status     string `json:"status"`
}

func probeModelsTarget(provider string, b *bridge) (endpoint, model, authHeader, authValue string, extraHeaders map[string]string, isLocalOnly bool, localMsg string) {
	switch provider {
	case "demo":
		return "", "", "", "", nil, true, "Offline demo is local and ready. No network requests."
	case "chatgpt":
		return "", "", "", "", nil, true, "Saved ChatGPT plan found locally. No network test sent."
	case "anthropic":
		return "https://api.anthropic.com/v1/models", b.api.model, "x-api-key", b.api.key, map[string]string{"anthropic-version": "2023-06-01"}, false, ""
	case "openai":
		return "https://api.openai.com/v1/models", b.completions.profile.Model, "Authorization", "Bearer " + b.completions.profile.APIKey, nil, false, ""
	case "openrouter":
		return "https://openrouter.ai/api/v1/models", b.completions.profile.Model, "Authorization", "Bearer " + b.completions.profile.APIKey, nil, false, ""
	default:
		p := b.completions.profile
		base := strings.TrimSuffix(p.Endpoint, "/chat/completions")
		if p.APIKey != "" {
			return base + "/models", p.Model, "Authorization", "Bearer " + p.APIKey, nil, false, ""
		}
		return base + "/models", p.Model, "", "", nil, false, ""
	}
}

func parseModelsProbe(raw []byte, wantModel string) (count int, found bool, parsed bool) {
	if len(raw) == 0 || !utf8.Valid(raw) {
		return 0, false, false
	}
	var payload struct {
		Data   []struct{ ID string }   `json:"data"`
		Models []struct{ Name string } `json:"models"`
	}
	if json.Unmarshal(raw, &payload) != nil {
		return 0, false, false
	}
	if len(payload.Data) > 0 {
		limit := min(len(payload.Data), maxProbeModelsScan)
		for _, item := range payload.Data[:limit] {
			if item.ID != "" {
				count++
				if item.ID == wantModel {
					found = true
				}
			}
		}
		return count, found, true
	}
	if len(payload.Models) > 0 {
		limit := min(len(payload.Models), maxProbeModelsScan)
		for _, item := range payload.Models[:limit] {
			if item.Name != "" {
				count++
				if item.Name == wantModel {
					found = true
				}
			}
		}
		return count, found, true
	}
	return 0, false, true
}

func probePlural(n int) string {
	if n == 1 {
		return "model"
	}
	return "models"
}

// Perform a strictly read-only GET /models probe with zero prompt body, zero
// inference billing, no redirect following (so keys never leak), and no proxy
// environment variables.
func probeProviderModels(ctx context.Context, transport http.RoundTripper, provider string, b *bridge) connectionTestResult {
	endpoint, model, authHeader, authValue, extra, localOnly, localMsg := probeModelsTarget(provider, b)
	if localOnly {
		return connectionTestResult{OK: true, Reachable: true, Status: localMsg}
	}
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return connectionTestResult{OK: false, Reachable: false, Status: "Invalid server address. Check profile settings."}
	}
	req.Header.Set("Accept", "application/json")
	if authHeader != "" {
		req.Header.Set(authHeader, authValue)
	}
	for k, v := range extra {
		req.Header.Set(k, v)
	}
	if transport == nil {
		transport = &http.Transport{
			ForceAttemptHTTP2:     true,
			TLSHandshakeTimeout:   5 * time.Second,
			ResponseHeaderTimeout: 6 * time.Second,
			DisableKeepAlives:     true,
		}
	}
	client := &http.Client{
		Transport: transport,
		Timeout:   probeTimeout,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	start := time.Now()
	resp, err := client.Do(req)
	latency := max(int64(0), time.Since(start).Milliseconds())
	if err != nil {
		var netErr net.Error
		if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout()) {
			return connectionTestResult{
				OK: false, Reachable: false, LatencyMs: latency,
				Status: "Timed out reaching server. Check Wi-Fi, Tailscale and server address.",
			}
		}
		return connectionTestResult{
			OK: false, Reachable: false, LatencyMs: latency,
			Status: "Cannot reach server. Check Wi-Fi, Tailscale, address and trusted certificates.",
		}
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, maxProbeBodyBytes+1))
	if resp.StatusCode != http.StatusOK {
		status := "Server reachable, but returned an unexpected status."
		switch resp.StatusCode {
		case http.StatusUnauthorized, http.StatusPaymentRequired, http.StatusForbidden:
			status = "Server reachable, but access was denied. Check this profile’s API key."
		case http.StatusNotFound:
			status = "Server reachable, but /models endpoint was not found. Check the base URL."
		case http.StatusTooManyRequests:
			status = "Server reachable, but rate-limited. Wait before retrying."
		default:
			if resp.StatusCode >= 500 && resp.StatusCode <= 599 {
				status = "Server reachable, but returned a server error. Try again later."
			}
		}
		return connectionTestResult{
			OK: false, Reachable: true, HTTPStatus: resp.StatusCode, LatencyMs: latency, Status: status,
		}
	}
	if len(body) > maxProbeBodyBytes {
		return connectionTestResult{
			OK: true, Reachable: true, LatencyMs: latency,
			Status: "Connected · server responded.",
		}
	}
	count, found, parsed := parseModelsProbe(body, model)
	res := connectionTestResult{OK: true, Reachable: true, LatencyMs: latency}
	if parsed && count > 0 {
		res.ModelCount = &count
		res.ModelFound = &found
		if found {
			res.Status = fmt.Sprintf("Connected · %d %s available (configured model found).", count, probePlural(count))
		} else {
			res.Status = fmt.Sprintf("Connected · %d %s listed; configured model ID not in list.", count, probePlural(count))
		}
	} else {
		res.Status = "Connected · server responded."
	}
	return res
}
