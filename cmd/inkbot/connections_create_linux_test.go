package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const setupOpenAI = `{"model":"gpt-5","api_key":"private-test-token","tools":false}`

func TestConnectionsCreateThenUse(t *testing.T) {
	ctx := context.Background()
	for _, tc := range []struct{ provider, raw string }{
		{"anthropic", `{"model":"","api_key":"private-test-token"}`},
		{"openai", setupOpenAI},
		{"openrouter", `{"model":"example/model:free","api_key":"private-test-token","tools":true}`},
		{"custom", `{"model":"qwen3","api_key":"","base_url":"http://[::1]:8080/v1","allow_http":true,"tools":false,"disable_streaming":true}`},
	} {
		t.Run(tc.provider, func(t *testing.T) {
			c, f := connectionFixture(t, "arm64", true)
			old := c.current
			selector := c.install.mode("demo")
			if _, issue := c.review(ctx, old.session, tc.provider); issue != connectionNotSaved {
				t.Fatal("not reported absent")
			}
			ticket, issue := c.beginCreate(ctx, old.session, tc.provider)
			if issue != nil || !validRequestID(ticket) {
				t.Fatal("could not start creation")
			}
			if issue := c.save(ctx, old.session, ticket, []byte(tc.raw)); issue != nil {
				t.Fatal(issue)
			}
			if old != c.current || !os.SameFile(selector, c.install.mode("demo")) || c.pending != nil || c.current.switched || len(f.actions) > 0 {
				t.Fatal("Save changed running mode")
			}
			if _, issue = c.confirm(ctx, old.session, ticket); issue != connectionExpired {
				t.Fatal("Save authorized switching")
			}
			path, err := connectionPath(tc.provider, false)
			updateMust(t, err)
			var settings providerSettings
			updateMust(t, json.Unmarshal([]byte(tc.raw), &settings))
			file, err := readPrivateProfile(path)
			updateMust(t, err)
			if tc.provider == "anthropic" {
				if !setupModeSaved("live") || string(file) != "ANTHROPIC_API_KEY=private-test-token\n" {
					t.Fatal("Claude file incompatible with CLI")
				}
			} else {
				d, err := os.Lstat(filepath.Dir(path))
				updateMust(t, err)
				got, err := decodeProfile(tc.provider, file)
				updateMust(t, err)
				if d.Mode().Perm() != 0700 || settings != got || !setupModeSaved(tc.provider) {
					t.Fatal("profile mismatch")
				}
				if b, err := selectBridge(false, false, tc.provider, true, false); b != nil || err != nil {
					t.Fatal("CLI -check-profile rejected tablet settings")
				}
			}
			if matches, _ := filepath.Glob(filepath.Dir(path) + "/.pending-*"); len(matches) > 0 {
				t.Fatal("left temporary credentials")
			}
			if _, issue := c.beginCreate(ctx, old.session, tc.provider); issue != connectionExists {
				t.Fatal("offered replacement")
			}
			review := connectionChoice(t, c, tc.provider)
			id, issue := c.confirm(ctx, old.session, review.Ticket)
			if issue != nil || id == old.session || c.current.provider() != tc.provider {
				t.Fatal("separate use failed")
			}
			if _, issue := c.beginCreate(ctx, id, tc.provider); issue != connectionExists {
				t.Fatal("offered active replacement")
			}
		})
	}
}

func TestConnectionInvalidCreation(t *testing.T) {
	custom := `{"model":"llama","api_key":"private-token","tools":false,"allow_http":false,"disable_streaming":false,"base_url":"https://example.invalid/v1"}`
	cases := map[string][]string{
		"anthropic":  {setupOpenAI, `{"model":"x","api_key":"key\nHOME=x"}`, `{"model":"x","api_key":"key'"}`},
		"openai":     {`{}`, setupOpenAI + `{}`, `{"model":"m","api_key":"x"}`, `{"model":"m","api_key":"x","tools":null}`, `{"model":"m","api_key":"x","tools":"true"}`, `{"model":"m","api_key":"x","tools":true,"tools":false}`, `{"model":"m","api_key":null,"tools":true}`, `{"model":"m","api_key":"key","Tools":true}`, `{"model":"m","api_key":"x","tools":true,"base_url":""}`, strings.Repeat(" ", maxProfileBytes) + setupOpenAI, string([]byte{0xff})},
		"openrouter": {`{"model":"owner/sk-secret","api_key":"key","tools":true}`, `{"model":"secret","api_key":"secret","tools":false}`, custom},
		"custom":     {setupOpenAI, strings.Replace(custom, "https://", "http://", 1), strings.Replace(custom, "https://", "https://user@", 1), strings.Replace(custom, "/v1", "/private-token", 1), strings.Replace(custom, "/v1", "?key=private", 1), strings.Replace(custom, "example.invalid", "127.1", 1), strings.Replace(custom, `"private-token"`, `null`, 1), strings.Replace(custom, `"disable_streaming":false,`, ``, 1)},
	}
	for provider, invalid := range cases {
		for i, raw := range invalid {
			if newConnectionData(provider, []byte(raw)) != nil {
				t.Fatalf("accepted invalid %s options #%d", provider, i)
			}
		}
	}
}

func TestConnectionsCreateRace(t *testing.T) {
	ctx := context.Background()
	c, _ := connectionFixture(t, "arm64", false)
	id := c.current.session
	for _, p := range []string{"chatgpt", "demo", "live", "../../openai"} {
		if _, issue := c.beginCreate(ctx, id, p); issue == nil {
			t.Fatal("accepted non-API provider")
		}
	}
	start := func() string {
		t.Helper()
		ticket, issue := c.beginCreate(ctx, id, "openai")
		if issue != nil {
			t.Fatal(issue)
		}
		return ticket
	}
	key := start()
	if _, issue := c.confirm(ctx, id, key); issue != connectionExpired {
		t.Fatal("create ticket authorized use")
	}
	key = start()
	if c.cancel(id, key) != nil || c.save(ctx, id, key, []byte(setupOpenAI)) != connectionExpired {
		t.Fatal("save after cancel")
	}
	key = start()
	c.pending.expires = time.Now().Add(-time.Second)
	if c.save(ctx, id, key, []byte(setupOpenAI)) != connectionExpired {
		t.Fatal("save after expiry")
	}
	key = start()
	if c.save(ctx, "changed", key, []byte(setupOpenAI)) != connectionStale {
		t.Fatal("wrong session")
	}
	if c.save(ctx, id, key, []byte(`{"private-test-token":"private"}`)) != connectionInvalid || c.save(ctx, id, key, []byte(setupOpenAI)) != connectionExpired {
		t.Fatal("bad request or replay")
	}
	key = start()
	if issue := c.save(ctx, id, strings.Repeat("0", 32), []byte(setupOpenAI)); issue != connectionExpired {
		t.Fatal("wrong ticket")
	}
	path, err := connectionPath("openai", true)
	updateMust(t, err)
	if !updateAbsent(path) {
		t.Fatal("failed requests saved settings")
	}
	// Simulate a concurrent desktop setup between review and Save.
	updateMust(t, saveSetupProfile("openai", providerSettings{APIKey: "previous", Model: "gpt-5"}))
	if c.save(ctx, id, key, []byte(setupOpenAI)) != connectionExists {
		t.Fatal("replaced profile")
	}
	prior, err := loadProviderProfile("openai")
	updateMust(t, err)
	if prior.APIKey != "previous" {
		t.Fatal("overwrote settings")
	}
	updateMust(t, os.Remove(path))
	// Also insert a file at the final commit boundary, after the temporary file was synced.
	if publishConnectionFile(path, []byte(setupOpenAI), func() bool { updateMust(t, os.WriteFile(path, []byte("unknown"), 0600)); return true }) {
		t.Fatal("publication clobbered an existing file")
	}
	data, err := os.ReadFile(path)
	updateMust(t, err)
	if string(data) != "unknown" {
		t.Fatal("foreign file changed")
	}
	if _, issue := c.beginCreate(ctx, id, "openai"); issue != connectionUnavailable {
		t.Fatal("unrecognized profile treated as absent")
	}
	updateMust(t, os.Remove(path))
	updateMust(t, os.Symlink("not-present", path))
	if _, issue := c.beginCreate(ctx, id, "openai"); issue != connectionUnavailable {
		t.Fatal("dangling link treated as absent")
	}
	updateMust(t, os.Remove(path))
	key = start()
	updateMust(t, os.Chmod(filepath.Dir(path), 0755))
	if c.save(ctx, id, key, []byte(setupOpenAI)) != connectionUnavailable || !updateAbsent(path) {
		t.Fatal("unsafe parent accepted")
	}
	if c.current.session != id || c.install.mode("demo") == nil {
		t.Fatal("failed save changed active connection")
	}
}
