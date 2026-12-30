package main

import (
	"net/netip"
	"net/url"
	"path/filepath"
	"regexp"
	"strings"
)

// Only this projection is suitable for a review. Never marshal a provider's
// settings, a plan registration, the URL path or a credential fingerprint.
type connectionLabel struct {
	Provider       string `json:"provider"`
	Model          string `json:"model,omitempty"`
	Authority      string `json:"authority,omitempty"`
	HTTP           bool   `json:"insecureHTTP,omitempty"`
	Tools          bool   `json:"tools"`
	TimeoutSeconds int    `json:"timeoutSeconds,omitempty"`
	MaxTokens      int    `json:"maxTokens,omitempty"`
}

var (
	connectionSecret = regexp.MustCompile(`(?i)(^|[./:+_-])(sk[-_]|gh[pousr]_|github_pat_|bearer|eyJ[a-z0-9_-]{12})|[a-zA-Z0-9]{32}`)
	connectionFamily = regexp.MustCompile(`(?i)^(gpt-|chatgpt-|o[1-9]|claude-|llama|mistral|qwen|gemma|deepseek|phi-)[a-z0-9._:+-]*$`)
)

func publicConnectionValue(value string, secrets ...string) bool {
	if len(value) > 128 || connectionSecret.MatchString(value) {
		return false
	}
	for _, secret := range secrets {
		if secret != "" && strings.Contains(value, secret) {
			return false
		}
	}
	return true
}

func (l *connectionLabel) model(id string, secrets ...string) {
	// A model can be a hand-edited arbitrary string. Omit ambiguous labels
	// rather than turning an account name, path or pasted key into UI text.
	if !validOpenRouterID(id) || !publicConnectionValue(id, secrets...) {
		return
	}
	if l.Provider == "openrouter" || connectionFamily.MatchString(id) {
		l.Model = id
	}
}

// Called only on a validated custom profile. Require an unambiguous authority:
// no numeric host shorthand, noncanonical IP, IDN labels or disguised port.
func (l *connectionLabel) custom(p providerProfile) bool {
	u, err := url.Parse(p.Endpoint)
	if err != nil || u.User != nil || u.Host == "" || !publicConnectionValue(u.Host, p.APIKey) {
		return false
	}
	host := u.Hostname()
	if ip, err := netip.ParseAddr(host); err == nil {
		if ip.String() != host || ip.Is4In6() {
			return false
		}
	} else {
		for _, part := range strings.Split(strings.ToLower(host), ".") {
			if !hostLabel.MatchString(part) || strings.HasPrefix(part, "xn--") {
				return false
			}
		}
		last := host[strings.LastIndexByte(host, '.')+1:]
		if last[0] >= '0' && last[0] <= '9' {
			return false
		}
	}
	if strings.HasPrefix(u.Port(), "0") {
		return false
	}
	l.Authority, l.HTTP = u.Host, u.Scheme == "http"
	return true
}

// Resolve exactly the requested provider offline. In particular, never reuse
// a Claude credential from the original process environment, fall back from a
// plan to API billing, or call the plan's token-refresh machinery here.
func savedConnection(provider string) (*bridge, connectionLabel) {
	b := &bridge{}
	l := connectionLabel{Provider: provider, Tools: provider != "demo"}
	switch provider {
	case "demo":
		b.demo = true
	case "anthropic":
		dir, err := profileConfigDir(false)
		if err != nil {
			return nil, connectionLabel{}
		}
		data, err := readPrivateProfile(filepath.Join(dir, "inkbot.env"))
		s, ok := decodeClaudeSettings(data)
		if err != nil || !ok {
			return nil, connectionLabel{}
		}
		if s.Model == "" {
			s.Model = "claude-sonnet-4-6"
		}
		b.api = newClaudeClient(s.APIKey, s.Model)
		l.model(s.Model, s.APIKey)
	case "chatgpt":
		if _, err := profileConfigDir(false); err != nil {
			return nil, connectionLabel{}
		}
		dir, err := configDir()
		if err != nil {
			return nil, connectionLabel{}
		}
		s, err := openPlanStore(dir, false)
		if err != nil {
			return nil, connectionLabel{}
		}
		defer s.dir.Close()
		if !s.signedIn() {
			return nil, connectionLabel{}
		}
		b.plan = &chatGPTClient{client: openAIHTTP(), path: dir, generation: s.Generation}
		l.model(s.Model, s.Tokens.Access, s.Tokens.Refresh, s.Tokens.ID, s.Active, s.account(s.Active).Subject)
	default:
		p, err := loadProviderProfile(provider)
		if err != nil || isCustomProvider(provider) && !l.custom(p) {
			return nil, connectionLabel{}
		}
		b.completions = newCompletionsClient(p)
		l.Tools = p.Tools
		l.TimeoutSeconds = p.TimeoutSeconds
		l.MaxTokens = p.MaxTokens
		l.model(p.Model, p.APIKey)
	}
	return b, l
}

type customPresetSummary struct {
	Provider       string `json:"provider"`
	Name           string `json:"name"`
	Model          string `json:"model,omitempty"`
	Authority      string `json:"authority"`
	HTTP           bool   `json:"insecureHTTP,omitempty"`
	Tools          bool   `json:"tools"`
	Streaming      bool   `json:"streaming"`
	TimeoutSeconds int    `json:"timeoutSeconds,omitempty"`
	MaxTokens      int    `json:"maxTokens,omitempty"`
}

func customPresetProjection(p providerProfile) (customPresetSummary, bool) {
	if p.Provider != "custom" || p.CustomName == "" {
		return customPresetSummary{}, false
	}
	label := connectionLabel{Provider: "custom:" + p.CustomName, Tools: p.Tools}
	if !label.custom(p) {
		return customPresetSummary{}, false
	}
	label.model(p.Model, p.APIKey)
	return customPresetSummary{
		Provider:       label.Provider,
		Name:           p.CustomName,
		Model:          label.Model,
		Authority:      label.Authority,
		HTTP:           label.HTTP,
		Tools:          p.Tools,
		Streaming:      !p.DisableStreaming,
		TimeoutSeconds: p.TimeoutSeconds,
		MaxTokens:      p.MaxTokens,
	}, true
}
