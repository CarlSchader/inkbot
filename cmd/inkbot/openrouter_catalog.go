package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Only public, bounded display data crosses into a picker. Empty badges mean
// unknown, not unsupported. No account, profile or pricing state is fetched.
type openRouterModel struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Vendor string `json:"vendor"`
	Images string `json:"images"`
	Tools  string `json:"tools"`
}

type openRouterLoader func(context.Context) ([]openRouterModel, error)

const (
	openRouterCatalogURL = "https://openrouter.ai/api/v1/models"
	maxCatalogBytes      = 4 << 20
	maxCatalogModels     = 2048
)

var errOpenRouterCatalog = errors.New("OpenRouter model list unavailable. Enter a model ID manually.")

// Allow direct IDs and routing aliases, not paths, URLs or likely pasted
// credentials. The chosen ID is shown in plain text before confirmation.
func validOpenRouterID(id string) bool {
	if !modelID.MatchString(id) || strings.HasPrefix(id, "~/") {
		return false
	}
	for _, part := range strings.Split(id, "/") {
		if part == "" || part[0] == '.' || part[0] == ':' || strings.HasSuffix(part, ":") ||
			!strings.ContainsFunc(part, func(r rune) bool { return unicode.IsLetter(r) || unicode.IsDigit(r) }) {
			return false
		}
		lower := strings.ToLower(part)
		for _, prefix := range []string{"sk-", "sk_", "ghp_", "github_pat_", "http:", "https:", "file:", "data:"} {
			if strings.HasPrefix(lower, prefix) {
				return false
			}
		}
	}
	return true
}

// Use a fresh transport with no environment proxy, cookies, credentials,
// redirects or provider headers. Neither the filter nor any model ID is sent.
func openRouterCatalog(ctx context.Context) ([]openRouterModel, error) {
	return fetchOpenRouterCatalog(ctx, openRouterTransport())
}

func openRouterTransport() *http.Transport {
	return &http.Transport{
		DisableKeepAlives: true, MaxResponseHeaderBytes: 32 << 10,
		TLSHandshakeTimeout: 3 * time.Second, ResponseHeaderTimeout: 4 * time.Second,
	}
}

func fetchOpenRouterCatalog(ctx context.Context, transport http.RoundTripper) ([]openRouterModel, error) {
	if ctx.Err() != nil || transport == nil {
		return nil, errOpenRouterCatalog
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, openRouterCatalogURL, nil)
	if err != nil {
		return nil, errOpenRouterCatalog
	}
	req.Header.Set("User-Agent", "InkBot")
	req.Header.Set("Accept", "application/json")
	client := http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errOpenRouterCatalog
	}
	defer resp.Body.Close()
	kind, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if resp.StatusCode != http.StatusOK || err != nil || kind != "application/json" ||
		len(resp.Header.Values("Content-Type")) != 1 || len(resp.Header.Values("Content-Encoding")) != 0 || resp.ContentLength > maxCatalogBytes {
		return nil, errOpenRouterCatalog
	}
	// The size bound applies after any transparent gzip decoding.
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxCatalogBytes+1))
	if err != nil || ctx.Err() != nil || len(raw) > maxCatalogBytes || !utf8.Valid(raw) ||
		(resp.ContentLength >= 0 && int64(len(raw)) != resp.ContentLength) {
		return nil, errOpenRouterCatalog
	}
	return parseOpenRouterCatalog(ctx, raw)
}

func parseOpenRouterCatalog(ctx context.Context, raw []byte) ([]openRouterModel, error) {
	var response struct{ Data json.RawMessage }
	var entries []json.RawMessage
	if json.Unmarshal(raw, &response) != nil || decodeList(response.Data, &entries, maxCatalogModels) != nil {
		return nil, errOpenRouterCatalog
	}
	var models []openRouterModel
	seen := make(map[string]bool)
	for _, entry := range entries {
		if ctx.Err() != nil {
			return nil, errOpenRouterCatalog
		}
		var row struct {
			ID, Name     string
			Architecture struct {
				Inputs json.RawMessage `json:"input_modalities"`
			}
			Parameters json.RawMessage `json:"supported_parameters"`
		}
		if len(entry) > 128<<10 || json.Unmarshal(entry, &row) != nil || !validOpenRouterID(row.ID) || seen[row.ID] {
			continue
		}
		seen[row.ID] = true
		vendor, _, ok := strings.Cut(row.ID, "/")
		if !ok {
			vendor = ""
		}
		models = append(models, openRouterModel{
			ID: row.ID, Name: catalogName(row.Name, row.ID), Vendor: vendor,
			Images: catalogBadge(row.Architecture.Inputs, "image"), Tools: catalogBadge(row.Parameters, "tools"),
		})
	}
	if len(models) == 0 || ctx.Err() != nil {
		return nil, errOpenRouterCatalog
	}
	return models, nil
}

func catalogName(name, fallback string) string {
	// Reject the whole label rather than letting a control sequence, bidi
	// override or line break obscure the actual ID in either interface.
	if len(name) > 1024 || strings.IndexFunc(name, func(r rune) bool { return !unicode.IsPrint(r) || r == utf8.RuneError }) >= 0 {
		return fallback
	}
	clean := []rune(strings.Join(strings.Fields(name), " "))
	if len(clean) == 0 {
		return fallback
	}
	if len(clean) > 100 {
		return string(clean[:99]) + "…"
	}
	return string(clean)
}

func catalogBadge(raw json.RawMessage, capability string) string {
	var list []string
	if len(raw) == 0 || decodeList(raw, &list, 128) != nil {
		return ""
	}
	badge := "no"
	for _, value := range list {
		if value == "" || len(value) > 128 {
			return ""
		}
		if value == capability {
			badge = "yes"
		}
	}
	return badge
}
