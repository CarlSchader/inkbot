package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
)

// A profile is selected at process startup, never by a chat request or tool.
// The only settings with a configurable destination belong to custom.
type providerProfile struct {
	Provider, Model  string
	CustomName       string `json:"-"`
	APIKey           string `json:"-"`
	Endpoint         string `json:"-"`
	Tools            bool
	DisableStreaming bool
	TimeoutSeconds   int
	MaxTokens        int
}

type providerSettings struct {
	Model            string `json:"model"`
	APIKey           string `json:"api_key,omitempty"`
	BaseURL          string `json:"base_url,omitempty"`
	AllowHTTP        bool   `json:"allow_http,omitempty"`
	Tools            bool   `json:"tools"`
	DisableStreaming bool   `json:"disable_streaming,omitempty"`
	TimeoutSeconds   int    `json:"timeout_seconds,omitempty"`
	MaxTokens        int    `json:"max_tokens,omitempty"`
}

const (
	maxProfileBytes    = 16 << 10
	customProfilesDir  = "inkbot-custom"
	customActiveFile   = "_active.json"
	maxCustomProfiles  = 8
	defaultChatTimeout = 95
	minTimeoutSeconds  = 30
	maxTimeoutSeconds  = 600
	defaultMaxTokens   = 1024
	minMaxTokens       = 256
	maxMaxTokens       = 16384
)

var (
	errProfileName      = errors.New("select openai, openrouter or custom")
	errProfileMissing   = errors.New("profile not found; run inkbot.sh setup first")
	errProfileStorage   = errors.New("cannot use InkBot settings; check ownership, permissions (private directory 700, file 600), links and free space")
	errProfileExisting  = errors.New("existing settings are not recognized; check the private file before replacing it")
	errProfileJSON      = errors.New("invalid provider settings; check JSON field names, types and duplicates")
	errProfileModel     = errors.New("enter a model ID of up to 256 characters without spaces")
	errProfileURL       = errors.New("enter a valid API base URL without credentials, query, fragment or /chat/completions suffix")
	errProfileHTTP      = errors.New("HTTP requires a private, loopback or Tailscale IP literal and explicit allow_http consent")
	errProfileTimeout   = errors.New("timeout_seconds must be an integer between 30 and 600 seconds")
	errProfileMaxTokens = errors.New("max_tokens must be an integer between 256 and 16384")
	modelID             = regexp.MustCompile(`^[a-zA-Z0-9_@./:+~-]{1,256}$`)
	hostLabel           = regexp.MustCompile(`^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`)
	baseSegment         = regexp.MustCompile(`^[a-zA-Z0-9_.~-]+$`)
	customSlugPattern   = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
	strictPosInt        = regexp.MustCompile(`^[1-9][0-9]{0,9}$`)
	tailnetIPv4         = netip.MustParsePrefix("100.64.0.0/10")
)

func validProfileName(name string) bool {
	return name == "openai" || name == "openrouter" || name == "custom"
}

func parseCustomPreset(name string) (string, bool) {
	slug, ok := strings.CutPrefix(name, "custom:")
	if !ok || !customSlugPattern.MatchString(slug) {
		return "", false
	}
	return slug, true
}

func isCustomProvider(name string) bool {
	if name == "custom" {
		return true
	}
	_, ok := parseCustomPreset(name)
	return ok
}

func validProfileTarget(name string) bool {
	return validProfileName(name) || isCustomProvider(name)
}

func validConnectionTarget(name string) bool {
	return name == "demo" || name == "chatgpt" || name == "anthropic" || validProfileTarget(name)
}

func (s providerSettings) profile(name string) (providerProfile, error) {
	var endpoint, provider, customName string
	switch {
	case name == "openai":
		provider = "openai"
		endpoint = "https://api.openai.com/v1/chat/completions"
	case name == "openrouter":
		provider = "openrouter"
		endpoint = "https://openrouter.ai/api/v1/chat/completions"
	case isCustomProvider(name):
		provider = "custom"
		customName, _ = parseCustomPreset(name)
		var err error
		endpoint, err = customEndpoint(s.BaseURL, s.AllowHTTP)
		if err != nil {
			return providerProfile{}, err
		}
	default:
		return providerProfile{}, errProfileName
	}
	if provider != "custom" && (s.BaseURL != "" || s.AllowHTTP || s.DisableStreaming || s.TimeoutSeconds != 0 || s.MaxTokens != 0) {
		return providerProfile{}, errors.New("only custom accepts server, streaming, timeout or token limit settings")
	}
	if s.TimeoutSeconds != 0 && (s.TimeoutSeconds < minTimeoutSeconds || s.TimeoutSeconds > maxTimeoutSeconds) {
		return providerProfile{}, errProfileTimeout
	}
	if s.MaxTokens != 0 && (s.MaxTokens < minMaxTokens || s.MaxTokens > maxMaxTokens) {
		return providerProfile{}, errProfileMaxTokens
	}
	if !modelID.MatchString(s.Model) {
		return providerProfile{}, errProfileModel
	}
	if s.APIKey == "" && provider != "custom" {
		return providerProfile{}, errors.New("this provider requires its own API key; run inkbot.sh configure for this profile")
	}
	if len(s.APIKey) > 4096 || strings.IndexFunc(s.APIKey, func(r rune) bool { return r < '!' || r > '~' }) >= 0 {
		return providerProfile{}, errors.New("invalid API key format; use one token without spaces or line breaks")
	}
	return providerProfile{
		Provider: provider, CustomName: customName, Model: s.Model, APIKey: s.APIKey, Endpoint: endpoint,
		Tools: s.Tools, DisableStreaming: s.DisableStreaming,
		TimeoutSeconds: s.TimeoutSeconds, MaxTokens: s.MaxTokens,
	}, nil
}

func customEndpoint(base string, allowHTTP bool) (string, error) {
	if len(base) > 2048 || strings.ContainsAny(base, "?#%\\") {
		return "", errProfileURL
	}
	u, err := url.Parse(base)
	if err != nil || u.User != nil || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") {
		return "", errProfileURL
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return "", errProfileURL
		}
	}
	host := u.Hostname()
	ip, _ := netip.ParseAddr(host)
	if ip.Is6() != strings.HasPrefix(u.Host, "[") || len(host) > 253 {
		return "", errProfileURL
	}
	if !ip.IsValid() {
		for _, label := range strings.Split(host, ".") {
			if !hostLabel.MatchString(label) {
				return "", errProfileURL
			}
		}
	}
	switch u.Scheme {
	case "http":
		// No DNS lookups to classify a host: connect to the same numeric
		// address we validated. IPv6 unique-local includes Tailscale IPv6.
		ip = ip.Unmap()
		if !allowHTTP || !(ip.IsPrivate() || ip.IsLoopback() || tailnetIPv4.Contains(ip)) {
			return "", errProfileHTTP
		}
	case "https":
		if allowHTTP {
			return "", errors.New("remove allow_http for an HTTPS server")
		}
	default:
		return "", errProfileURL
	}
	u.Path = strings.TrimSuffix(u.Path, "/")
	if strings.HasSuffix(u.Path, "/chat/completions") {
		return "", errProfileURL
	}
	if u.Path != "" {
		for _, segment := range strings.Split(u.Path[1:], "/") {
			if !baseSegment.MatchString(segment) || segment == "." || segment == ".." {
				return "", errProfileURL
			}
		}
	}
	u.Path += "/chat/completions"
	return u.String(), nil
}

func parseStrictProfileInt(v any) (int, bool) {
	num, ok := v.(json.Number)
	if !ok || !strictPosInt.MatchString(string(num)) {
		return 0, false
	}
	n, err := strconv.Atoi(string(num))
	return n, err == nil && n > 0
}

// The file format is a single flat object. Reject duplicate keys (particularly
// tools/allow_http), nulls and unknown options. Never propagate decoder errors:
// they can quote a secret copied into the wrong place.
func decodeProfile(name string, data []byte) (providerSettings, error) {
	s := providerSettings{Tools: true}
	d := json.NewDecoder(bytes.NewReader(data))
	d.UseNumber()
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return providerSettings{}, errProfileJSON
	}
	seen := make(map[string]bool)
	for d.More() {
		key, err := d.Token()
		field, ok := key.(string)
		if err != nil || !ok || seen[field] {
			return providerSettings{}, errProfileJSON
		}
		seen[field] = true
		value, err := d.Token()
		switch field {
		case "model":
			s.Model, ok = value.(string)
		case "api_key":
			s.APIKey, ok = value.(string)
		case "base_url":
			s.BaseURL, ok = value.(string)
		case "allow_http":
			s.AllowHTTP, ok = value.(bool)
		case "tools":
			s.Tools, ok = value.(bool)
		case "disable_streaming":
			s.DisableStreaming, ok = value.(bool)
		case "timeout_seconds":
			s.TimeoutSeconds, ok = parseStrictProfileInt(value)
		case "max_tokens":
			s.MaxTokens, ok = parseStrictProfileInt(value)
		default:
			ok = false
		}
		if err != nil || !ok {
			return providerSettings{}, errProfileJSON
		}
	}
	if t, err := d.Token(); err != nil || t != json.Delim('}') || len(bytes.TrimSpace(data[d.InputOffset():])) != 0 {
		return providerSettings{}, errProfileJSON
	}
	if !isCustomProvider(name) && (seen["base_url"] || seen["allow_http"] || seen["disable_streaming"] || seen["timeout_seconds"] || seen["max_tokens"]) {
		return providerSettings{}, errProfileJSON
	}
	return s, nil
}

// Trusted HOME is fixed by the tablet service. Check each parent before
// descending; don't follow links, use a shared writable directory or adopt a
// foreign profile. Only an explicit configuration command creates directories.
func profileConfigDir(create bool) (string, error) {
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return "", errProfileStorage
	}
	home = filepath.Clean(home)
	config := filepath.Join(home, ".config")
	if err := checkProfileDir(home, false, false); err != nil {
		return "", err
	}
	return config, checkProfileDir(config, create, false)
}

func checkProfileDir(dir string, create, private bool) error {
	if create {
		if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return errProfileStorage
		}
	}
	st, err := os.Lstat(dir)
	if !create && os.IsNotExist(err) {
		return errProfileMissing
	}
	if err != nil || !st.IsDir() || st.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) ||
		st.Mode().Perm()&0022 != 0 || (private && st.Mode() != os.ModeDir|0700) {
		return errProfileStorage
	}
	return nil
}

func providerProfilePath(name string, create bool) (string, error) {
	if slug, ok := parseCustomPreset(name); ok {
		config, err := profileConfigDir(create)
		if err != nil {
			return "", err
		}
		private := filepath.Join(config, customProfilesDir)
		return filepath.Join(private, slug+".json"), checkProfileDir(private, create, true)
	}
	if !validProfileName(name) {
		return "", errProfileName
	}
	config, err := profileConfigDir(create)
	if err != nil {
		return "", err
	}
	private := filepath.Join(config, "inkbot-providers")
	return filepath.Join(private, name+".json"), checkProfileDir(private, create, true)
}

func privateProfileFile(st os.FileInfo) bool {
	stat := st.Sys().(*syscall.Stat_t)
	return st.Mode() == 0600 && stat.Uid == uint32(os.Geteuid()) && stat.Nlink == 1
}

func readPrivateProfile(path string) ([]byte, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, errProfileMissing
		}
		return nil, errProfileStorage
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !privateProfileFile(st) || st.Size() > maxProfileBytes {
		return nil, errProfileStorage
	}
	data, err := io.ReadAll(io.LimitReader(f, maxProfileBytes+1))
	if err != nil || len(data) > maxProfileBytes {
		return nil, errProfileStorage
	}
	return data, nil
}

func loadProviderProfile(name string) (providerProfile, error) {
	path, err := providerProfilePath(name, false)
	if err != nil {
		return providerProfile{}, err
	}
	data, err := readPrivateProfile(path)
	if err != nil {
		return providerProfile{}, err
	}
	settings, err := decodeProfile(name, data)
	if err != nil {
		return providerProfile{}, err
	}
	return settings.profile(name)
}

func saveProviderProfile(name string, settings providerSettings) error {
	if _, err := settings.profile(name); err != nil {
		return err
	}
	path, err := providerProfilePath(name, true)
	if err != nil {
		return err
	}
	data, err := json.MarshalIndent(settings, "", "  ")
	if err != nil || len(data)+1 > maxProfileBytes {
		return errProfileStorage
	}
	return savePrivateProfile(path, append(data, '\n'), func(old []byte) bool {
		previous, err := decodeProfile(name, old)
		if err != nil {
			return false
		}
		_, err = previous.profile(name)
		return err == nil
	})
}

func savePrivateProfile(path string, data []byte, recognized func([]byte) bool) error {
	old, err := readPrivateProfile(path)
	if err == nil {
		if !recognized(old) {
			return errProfileExisting
		}
	} else if !errors.Is(err, errProfileMissing) {
		return err
	}
	// Keep the previous settings intact on cancellation, invalid input or
	// failed writes. Never write through the old file, even for a rotation.
	f, err := os.CreateTemp(filepath.Dir(path), ".pending-*")
	if err != nil {
		return errProfileStorage
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err != nil || closeErr != nil || os.Rename(f.Name(), path) != nil {
		return errProfileStorage
	}
	return nil
}
