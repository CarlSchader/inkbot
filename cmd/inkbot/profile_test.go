package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func profileHome(t *testing.T) string {
	t.Helper()
	home := filepath.Join(t.TempDir(), "home")
	if err := os.Mkdir(home, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	for _, name := range []string{"OPENAI_API_KEY", "OPENROUTER_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_BASE_URL"} {
		t.Setenv(name, "ignored-environment-fixture")
	}
	return home
}

func TestProviderProfilesAreIndependent(t *testing.T) {
	home := profileHome(t)
	for _, name := range []string{"openai", "openrouter", "custom", "chatgpt", "../openai", ""} {
		if _, err := loadProviderProfile(name); err == nil {
			t.Fatal("missing or unknown profile accepted")
		}
	}
	if _, err := os.Lstat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
		t.Fatal("checking an unset profile modified HOME")
	}
	profiles := map[string]providerSettings{
		"openai":     {Model: "api-model", APIKey: "first-fixture", Tools: true},
		"openrouter": {Model: "provider/other-model:free", APIKey: "second-fixture"},
		"custom":     {Model: "local:7b", BaseURL: "http://127.0.0.1:11434/v1/", AllowHTTP: true},
	}
	endpoints := map[string]string{
		"openai":     "https://api.openai.com/v1/chat/completions",
		"openrouter": "https://openrouter.ai/api/v1/chat/completions",
		"custom":     "http://127.0.0.1:11434/v1/chat/completions",
	}
	for name, settings := range profiles {
		if err := saveProviderProfile(name, settings); err != nil {
			t.Fatal(err)
		}
	}
	for name, s := range profiles {
		p, err := loadProviderProfile(name)
		if err != nil || p.Provider != name || p.Model != s.Model || p.Tools != s.Tools || p.APIKey != s.APIKey || p.Endpoint != endpoints[name] {
			t.Fatalf("%s settings not isolated: %v", name, err)
		}
		b, err := json.Marshal(p)
		if err != nil || bytes.Contains(b, []byte("fixture")) || bytes.Contains(b, []byte("http")) {
			t.Fatal("runtime profile exposed credentials or URL")
		}
	}
	before, _ := loadProviderProfile("openai")
	if err := saveProviderProfile("openai", providerSettings{Model: "replacement"}); err == nil {
		t.Fatal("ambient key accepted instead of an explicit API key")
	}
	if after, err := loadProviderProfile("openai"); err != nil || after != before {
		t.Fatal("failed rotation modified profile")
	}
	s := profiles["openai"]
	s.APIKey = "replacement-fixture"
	if err := saveProviderProfile("openai", s); err != nil {
		t.Fatal(err)
	}
	if after, err := loadProviderProfile("openai"); err != nil || after.APIKey != s.APIKey || before.APIKey == after.APIKey {
		t.Fatal("could not replace key independently of a running instance")
	}
	files, err := os.ReadDir(filepath.Join(home, ".config", "inkbot-providers"))
	if err != nil || len(files) != len(profiles) {
		t.Fatal("unexpected temporary files after configuration")
	}
}

func TestProfileDecodingAndSafeErrors(t *testing.T) {
	profileHome(t)
	for _, name := range []string{"openai", "openrouter"} {
		path, err := providerProfilePath(name, true)
		if err != nil {
			t.Fatal(err)
		}
		write := func(text string) {
			t.Helper()
			if err := os.WriteFile(path, []byte(text), 0600); err != nil {
				t.Fatal(err)
			}
		}
		const fields = `"model":"test","api_key":"private-fixture"`
		write(`{` + fields + `}`)
		if p, err := loadProviderProfile(name); err != nil || !p.Tools {
			t.Fatal("tools should default on when omitted")
		}
		for i, invalid := range []string{
			`{"model":"test"}`, `{"model":"test","api_key":""}`, `{"api_key":"private-fixture"}`,
			`{"model":"test","api_key":"private-fixture\r\nextra"}`, `{"model":"test","api_key":" two words"}`,
			`{"model":"` + strings.Repeat("x", 257) + `","api_key":"private-fixture"}`,
			`{"model":"test","api_key":"` + strings.Repeat("x", 4097) + `"}`,
			`{` + fields + `,"base_url":"https://private-fixture.invalid"}`,
			`{` + fields + `,"allow_http":true}`, `{` + fields + `,"private-fixture":0}`,
			`{` + fields + `,"disable_streaming":true}`, `{` + fields + `,"disable_streaming":false}`,
			`{` + fields + `,"API_KEY":"private-fixture"}`, `{` + fields + `,"tools":null}`,
			`{` + fields + `,"tools":false,"tools":true}`, `{` + fields + `,"tools":"false"}`,
			`{` + fields + `,"model":[]}`, `{` + fields + `} {}`, `{` + fields + `,`, `[]`, `null`,
			`{` + fields + `}` + strings.Repeat(" ", maxProfileBytes),
		} {
			write(invalid)
			p, err := loadProviderProfile(name)
			if err == nil || p != (providerProfile{}) || strings.Contains(err.Error(), "private-fixture") {
				t.Fatalf("%s test %d: invalid settings accepted or disclosed", name, i)
			}
		}
	}
}

func TestCustomProviderEndpoint(t *testing.T) {
	for _, base := range []string{
		"https://model.example.test:9443/api/v1", "https://server.example.ts.net/v1/", "https://[::1]/v1",
		"http://127.0.0.1:11434/v1", "http://10.4.5.6/v1", "http://192.168.1.2:1234/", "http://172.31.5.1",
		"http://100.64.0.1:8000/v1/", "http://100.127.255.254/v1", "http://[::1]:8080/v1", "http://[fd7a:115c:a1e0::1]/v1",
	} {
		http := strings.HasPrefix(base, "http:")
		if endpoint, err := customEndpoint(base, http); err != nil || endpoint != strings.TrimSuffix(base, "/")+"/chat/completions" {
			t.Errorf("valid base rejected: %s: %v", base, err)
		}
		if _, err := customEndpoint(base, !http); err == nil {
			t.Errorf("mismatched HTTP opt-in accepted: %s", base)
		}
	}
	for i, base := range []string{
		"", "file:///tmp", "//host/v1", "http://localhost/v1", "http://host.local/v1", "http://host.example.ts.net/v1",
		"http://100.63.255.255", "http://100.128.0.1", "http://169.254.169.254/v1", "http://8.8.8.8/v1", "http://0.0.0.0",
		"http://[2001:db8::1]/v1", "http://[::ffff:8.8.8.8]", "http://[::1%25zone]", "http://127.0.0.1.example/v1",
		"http://127.0.0.1:/v1", "https://host:0/v1", "https://host:65536", "https://bad_host", "https://[host]",
		"https://user:private-fixture@host/v1", "https://host/v1?key=private-fixture", "https://host/?", "https://host/#",
		"https://host/v1#private-fixture", "https://host/a/../v1", "https://host/a//v1", "https://host/%2Fv1", "https://host/\\foo",
		"https://host/v1/chat/completions/", "https://host/private-fixture\r\n", "https://host/" + strings.Repeat("x", 2048),
	} {
		if endpoint, err := customEndpoint(base, strings.HasPrefix(base, "http:")); err == nil || endpoint != "" || strings.Contains(err.Error(), "private-fixture") {
			t.Errorf("invalid custom endpoint accepted or disclosed in case %d", i)
		}
	}
}

func TestProviderProfileProtectedPaths(t *testing.T) {
	for _, kind := range []string{"home link", "config link", "dir link", "file link", "hard link", "fifo", "shared home", "shared config", "shared dir", "shared file"} {
		t.Run(kind, func(t *testing.T) {
			home := profileHome(t)
			settings := providerSettings{Model: "test", APIKey: "fixture"}
			if err := saveProviderProfile("openai", settings); err != nil {
				t.Fatal(err)
			}
			path, err := providerProfilePath("openai", false)
			if err != nil {
				t.Fatal(err)
			}
			private := filepath.Dir(path)
			config := filepath.Dir(private)
			check := func(err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
			}
			switch kind {
			case "home link", "config link", "dir link", "file link":
				target := map[string]string{"home link": home, "config link": config, "dir link": private, "file link": path}[kind]
				check(os.Rename(target, target+"-other"))
				check(os.Symlink(target+"-other", target))
			case "hard link":
				check(os.Link(path, path+"-other"))
			case "fifo":
				check(os.Remove(path))
				check(syscall.Mkfifo(path, 0600))
			case "shared home":
				check(os.Chmod(home, 0770))
			case "shared config":
				check(os.Chmod(config, 0770))
			case "shared dir":
				check(os.Chmod(private, 0750))
			case "shared file":
				check(os.Chmod(path, 0640))
			}
			if _, err := loadProviderProfile("openai"); !errors.Is(err, errProfileStorage) {
				t.Fatal("unsafe read permitted")
			}
			if err := saveProviderProfile("openai", settings); !errors.Is(err, errProfileStorage) {
				t.Fatal("unsafe overwrite permitted")
			}
		})
	}
}

func TestProfilePrompts(t *testing.T) {
	profileHome(t)
	for _, tc := range []struct {
		provider string
		answers  []string
		wantOK   bool
	}{
		{"openai", []string{"test", "", "private-fixture"}, true},
		{"openrouter", []string{"vendor/model", "yes", "private-fixture"}, true},
		{"custom", []string{"test:7b", "yes", "https://host/v1", "private-fixture"}, true},
		{"custom", []string{"test:7b", "n", "http://127.0.0.1/v1", "YES", ""}, true},
		{"custom", []string{"test:7b", "yes", "http://127.0.0.1/v1", ""}, false},
		{"custom", []string{"test:7b", "yes", "http://public.invalid/v1", "YES"}, false},
		{"openai", []string{"test", "maybe"}, false},
	} {
		i := 0
		s, err := promptProviderSettings(tc.provider, profilePrompts{ask: func(label string, hidden bool) (string, error) {
			if i >= len(tc.answers) || hidden != (tc.wantOK && i == len(tc.answers)-1) || strings.Contains(label, "private-fixture") {
				t.Fatal("unexpected prompt or visible key input")
			}
			if i == 1 && (!strings.Contains(label, "document tools and web search") || !strings.Contains(label, "n to disable both")) {
				t.Error("tools prompt must explain both permissions")
			}
			i++
			return tc.answers[i-1], nil
		}})
		if (err == nil) != tc.wantOK || i != len(tc.answers) {
			t.Fatal("unexpected prompt result")
		}
		if tc.wantOK {
			if err := saveProviderProfile(tc.provider, s); err != nil {
				t.Fatal(err)
			}
			if p, err := loadProviderProfile(tc.provider); err != nil || p.Tools != (tc.answers[1] != "n") || p.APIKey != tc.answers[len(tc.answers)-1] {
				t.Fatal("saved settings do not match prompts")
			}
		}
	}
	t.Setenv("PATH", t.TempDir())
	if !errors.Is(configureProviderProfile("openai"), errProfileTTY) {
		t.Fatal("configuration proceeded without stty")
	}
}
