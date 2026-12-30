package main

import (
	"errors"
	"path/filepath"
	"regexp"
	"strings"
)

func validSetupMode(mode string) bool {
	return mode == "demo" || mode == "chatgpt" || mode == "live" || validProfileName(mode)
}

// Check only the selected provider, without creating files, refreshing an
// authorization or contacting a service. No key is returned to the wizard.
func setupModeSaved(mode string) bool {
	switch mode {
	case "demo":
		return true
	case "chatgpt":
		dir, err := configDir()
		if err != nil {
			return false
		}
		_, err = newChatGPTClient(dir)
		return err == nil
	case "live":
		dir, err := profileConfigDir(false)
		if err != nil {
			return false
		}
		data, err := readPrivateProfile(filepath.Join(dir, "inkbot.env"))
		return err == nil && recognizedClaudeSettings(data)
	default:
		_, err := loadProviderProfile(mode)
		return err == nil
	}
}

// Claude uses a systemd EnvironmentFile, not the JSON API profiles. Keep the
// legacy format unquoted, with no shell/systemd syntax or extra assignments.
var (
	claudeKeyToken = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._-]*$`)
	claudeModelID  = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._:-]*$`)
)

func validateClaudeSettings(key, model string) error {
	if len(key) > 4096 || !claudeKeyToken.MatchString(key) {
		return errors.New("enter one Anthropic API key without quotes, spaces or line breaks")
	}
	if model != "" && (len(model) > 256 || !claudeModelID.MatchString(model)) {
		return errors.New("enter a Claude model ID or leave it blank for the default")
	}
	return nil
}

func recognizedClaudeSettings(data []byte) bool {
	_, ok := decodeClaudeSettings(data)
	return ok
}

func decodeClaudeSettings(data []byte) (providerSettings, bool) {
	var s providerSettings
	for _, line := range strings.Split(strings.TrimSuffix(string(data), "\n"), "\n") {
		name, value, ok := strings.Cut(line, "=")
		if !ok || value == "" {
			return providerSettings{}, false
		}
		switch {
		case name == "ANTHROPIC_API_KEY" && s.APIKey == "":
			s.APIKey = value
		case name == "ANTHROPIC_MODEL" && s.Model == "":
			s.Model = value
		default:
			return providerSettings{}, false
		}
	}
	return s, validateClaudeSettings(s.APIKey, s.Model) == nil
}

func encodeClaudeSettings(s providerSettings) ([]byte, error) {
	if err := validateClaudeSettings(s.APIKey, s.Model); err != nil {
		return nil, err
	}
	data := "ANTHROPIC_API_KEY=" + s.APIKey + "\n"
	if s.Model != "" {
		data += "ANTHROPIC_MODEL=" + s.Model + "\n"
	}
	return []byte(data), nil
}

func saveSetupProfile(mode string, s providerSettings) error {
	if validProfileName(mode) {
		return saveProviderProfile(mode, s)
	}
	if mode != "live" || s.BaseURL != "" || s.AllowHTTP || s.Tools || s.DisableStreaming {
		return errors.New("unexpected settings for this provider")
	}
	data, err := encodeClaudeSettings(s)
	if err != nil {
		return err
	}
	dir, err := profileConfigDir(true)
	if err != nil {
		return err
	}
	return savePrivateProfile(filepath.Join(dir, "inkbot.env"), data, recognizedClaudeSettings)
}
