package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A leading ! marks an answer that must never be echoed. Running out of
// answers simulates a terminal disconnect, not implicit confirmation.
func cliInput(t *testing.T, answers ...string) profilePrompts {
	t.Helper()
	return profilePrompts{ask: func(label string, hidden bool) (string, error) {
		t.Helper()
		if strings.Contains(label, "private-fixture") {
			t.Fatal("private answer appeared in a later prompt")
		}
		if len(answers) == 0 {
			return "", errProfileCancel
		}
		answer := answers[0]
		answers = answers[1:]
		if hidden != strings.HasPrefix(answer, "!") {
			t.Fatal("key was not prompted for separately with echo disabled")
		}
		return strings.TrimPrefix(answer, "!"), nil
	}}
}

func TestWizardCLISelection(t *testing.T) {
	home := profileHome(t)
	login := func() error { t.Fatal("unrequested browser login"); return nil }
	for _, tc := range []struct {
		mode string
		args []string
	}{
		{"demo", []string{"6"}},
		{"live", []string{"2", "", "!private-fixture", "yes"}},
		{"openai", []string{"3", "test", "n", "!private-fixture", "y"}},
		{"openrouter", []string{"4", "vendor/model", "", "!private-fixture", "y"}},
		{"custom", []string{"5", "n", "local:7b", "yes", "http://127.0.0.1:8000/v1", "YES", "!", "Y"}},
	} {
		mode, err := chooseSetupMode(cliInput(t, tc.args...), login)
		if err != nil || mode != tc.mode || !setupModeSaved(mode) {
			t.Fatalf("%s setup: %v", tc.mode, err)
		}
		if mode == "demo" {
			if _, err := os.Lstat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
				t.Fatal("demo created provider settings")
			}
			continue
		}
		if reused, err := chooseSetupMode(cliInput(t, mode, "1"), login); err != nil || reused != mode {
			t.Fatalf("%s reuse: %v", mode, err)
		}
	}
	p, err := loadProviderProfile("custom")
	if err != nil || !p.DisableStreaming || !p.Tools || p.APIKey != "" {
		t.Fatal("custom server opt-outs or optional key lost")
	}
	if _, err := os.Lstat(filepath.Join(home, ".config", "inkbot-chatgpt")); !os.IsNotExist(err) {
		t.Fatal("unrelated ChatGPT settings created")
	}
	if mode, err := chooseSetupMode(cliInput(t, "3", "2", "new-model", "yes", "!new-fixture", "yes"), login); err != nil || mode != "openai" {
		t.Fatal("explicit replacement failed")
	}
	if p, err := loadProviderProfile("openai"); err != nil || p.APIKey != "new-fixture" || !p.Tools || p.Model != "new-model" {
		t.Fatal("profile was not completely replaced")
	}
}

func TestWizardCLICancelAndStale(t *testing.T) {
	profileHome(t)
	noLogin := func() error { t.Fatal("unexpected sign-in"); return nil }
	first := providerSettings{Model: "initial", APIKey: "private-fixture"}
	if err := saveSetupProfile("openai", first); err != nil {
		t.Fatal(err)
	}
	for _, answers := range [][]string{
		{}, {""}, {"q"}, {"7"}, {"../custom"}, {"1", "n"}, {"3", "q"}, {"3", ""},
		{"3", "2", "replacement", "y"}, {"3", "2", "replacement", "y", "!new-fixture"},
		{"3", "2", "replacement", "y", "!new-fixture", ""}, {"3", "2", "replacement", "y", "!", "y"},
		{"5", "invalid"}, {"5", "", "test", "n", "http://127.0.0.1/v1", "no"},
	} {
		if mode, err := chooseSetupMode(cliInput(t, answers...), noLogin); err == nil || mode != "" {
			t.Fatal("invalid/canceled setup activated a provider")
		}
		if p, err := loadProviderProfile("openai"); err != nil || p.APIKey != first.APIKey || p.Model != first.Model {
			t.Fatal("old profile modified")
		}
	}
	for _, action := range []string{"1", "2"} {
		ask := cliInput(t, "openai", action, "replacement", "n", "!new-fixture", "yes")
		mode, err := chooseSetupMode(profilePrompts{ask: func(label string, hidden bool) (string, error) {
			if strings.Contains(label, "saved settings") {
				if err := saveSetupProfile("openai", first); err != nil {
					t.Fatal(err)
				}
			}
			return ask.ask(label, hidden)
		}}, noLogin)
		if err == nil || mode != "" {
			t.Fatal("stale settings reused or overwritten")
		}
	}
}

func TestWizardCLIChatGPT(t *testing.T) {
	profileHome(t)
	calls := 0
	login := func() error {
		calls++
		if calls == 1 {
			return errProfileCancel
		}
		dir, err := configDir()
		if err != nil {
			return err
		}
		s, err := openPlanStore(dir, true)
		if err != nil {
			return err
		}
		defer s.dir.Close()
		s.Accounts = []registration{{ClientID: "fixture", Subject: "user"}}
		s.Active, s.Model, s.Generation = "fixture", "model", "generation"
		s.Tokens = &planTokens{Access: "old", Refresh: "fixture", Scope: planScopes}
		return s.save()
	}
	if mode, err := chooseSetupMode(cliInput(t, "1", "yes"), login); mode != "" || !errors.Is(err, errProfileCancel) {
		t.Fatal("canceled OAuth activated a provider")
	}
	for _, answers := range [][]string{{"1", "yes"}, {"chatgpt", "1"}, {"1", "2", "y"}} {
		if mode, err := chooseSetupMode(cliInput(t, answers...), login); mode != "chatgpt" || err != nil || !setupModeSaved(mode) {
			t.Fatalf("ChatGPT did not select an authorized account: %v", err)
		}
	}
	if calls != 3 {
		t.Fatal("saved authorization was not reused or reauthorization was skipped")
	}
}
