package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSetupClaudeSettings(t *testing.T) {
	home := profileHome(t)
	for _, mode := range []string{"chatgpt", "live", "openai", "openrouter", "custom"} {
		if setupModeSaved(mode) {
			t.Fatal("missing profile accepted or ambient credential reused")
		}
	}
	dir := filepath.Join(home, ".config")
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatal("checking a profile created files")
	}
	path := filepath.Join(dir, "inkbot.env")
	check := func(want string) {
		t.Helper()
		st, err := os.Lstat(path)
		if err != nil || !privateProfileFile(st) || !setupModeSaved("live") {
			t.Fatal("missing or insecure Claude settings")
		}
		b, err := os.ReadFile(path)
		if err != nil || string(b) != want {
			t.Fatal("Claude environment did not match intended settings")
		}
		if files, err := os.ReadDir(dir); err != nil || len(files) != 1 {
			t.Fatal("unexpected temporary or unrelated files")
		}
	}
	if err := saveSetupProfile("live", providerSettings{Model: "claude-fixture.v1", APIKey: "test-first_1"}); err != nil {
		t.Fatal(err)
	}
	check("ANTHROPIC_API_KEY=test-first_1\nANTHROPIC_MODEL=claude-fixture.v1\n")
	if err := saveSetupProfile("live", providerSettings{APIKey: "test-second"}); err != nil {
		t.Fatal(err)
	}
	for _, s := range []providerSettings{
		{}, {APIKey: "private-fixture\nHOME=/tmp"}, {APIKey: "private-fixture\\"},
		{APIKey: "private-fixture key"}, {APIKey: "private-fixture$VAR"}, {APIKey: "'private-fixture'"},
		{APIKey: strings.Repeat("X", 4097)}, {APIKey: "fixture", Model: strings.Repeat("x", 257)},
		{APIKey: "fixture", Model: "private-fixture\nINKBOT_FLAGS=-demo"}, {APIKey: "fixture", Model: "$(private-fixture)"},
		{APIKey: "fixture", BaseURL: "https://private-fixture.example"}, {APIKey: "fixture", DisableStreaming: true},
	} {
		if err := saveSetupProfile("live", s); err == nil || strings.Contains(err.Error(), "private-fixture") {
			t.Fatal("unsafe Claude setting accepted or disclosed")
		}
	}
	check("ANTHROPIC_API_KEY=test-second\n")
}

func TestSetupDoesNotOverwriteUnknownSettings(t *testing.T) {
	for _, mode := range []string{"live", "openai"} {
		t.Run(mode, func(t *testing.T) {
			home := profileHome(t)
			s := providerSettings{APIKey: "test-value", Model: "fixture"}
			if err := saveSetupProfile(mode, s); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(home, ".config", "inkbot.env")
			cases := []string{
				"ANTHROPIC_API_KEY=private-fixture\nHOME=/tmp\n",
				"ANTHROPIC_API_KEY=private-fixture\nANTHROPIC_API_KEY=duplicate\n",
				"ANTHROPIC_API_KEY=private-fixture\nINKBOT_FLAGS=-chatgpt\n",
				"ANTHROPIC_API_KEY=private-fixture\nANTHROPIC_MODEL=\n",
				"ANTHROPIC_API_KEY=private-fixture\r\n", "# unknown\n",
			}
			if mode == "openai" {
				path = filepath.Join(home, ".config", "inkbot-providers", mode+".json")
				cases = []string{`{"api_key":"private-fixture","model":"x","unknown":1}`, `not-json`}
			}
			for _, original := range cases {
				if err := os.WriteFile(path, []byte(original), 0600); err != nil {
					t.Fatal(err)
				}
				if setupModeSaved(mode) || !errors.Is(saveSetupProfile(mode, s), errProfileExisting) {
					t.Fatal("unknown settings reused or overwritten")
				}
				if b, err := os.ReadFile(path); err != nil || string(b) != original {
					t.Fatal("old settings changed")
				}
			}
			if err := os.Rename(path, path+"-other"); err != nil {
				t.Fatal(err)
			}
			for _, link := range []func(string, string) error{os.Symlink, os.Link} {
				if err := link(path+"-other", path); err != nil {
					t.Fatal(err)
				}
				if setupModeSaved(mode) || !errors.Is(saveSetupProfile(mode, s), errProfileStorage) {
					t.Fatal("unexpected link accepted")
				}
				if err := os.Remove(path); err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}

func TestCustomProfileStreamingChoice(t *testing.T) {
	profileHome(t)
	s := providerSettings{Model: "test", BaseURL: "https://host.example/v1", Tools: true}
	for _, disabled := range []bool{false, true, false} {
		s.DisableStreaming = disabled
		if err := saveSetupProfile("custom", s); err != nil {
			t.Fatal(err)
		}
		if p, err := loadProviderProfile("custom"); err != nil || p.DisableStreaming != disabled || !p.Tools {
			t.Fatal("streaming preference did not round trip independently of tools")
		}
	}
	for _, mode := range []string{"openai", "openrouter", "chatgpt", "demo", "live", "../custom"} {
		if err := saveSetupProfile(mode, providerSettings{Model: "test", APIKey: "fixture", DisableStreaming: true}); err == nil {
			t.Fatalf("%s accepted custom settings", mode)
		}
	}
}
