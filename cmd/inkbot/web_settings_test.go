package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func webSettingsFixture(t *testing.T) (*bridge, string) {
	t.Helper()
	home := t.TempDir()
	if err := os.Chmod(home, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	return &bridge{session: strings.Repeat("a", 32), search: func(context.Context, string, string) ([]webResult, error) {
		t.Error("A settings request must never search")
		return nil, nil
	}}, filepath.Join(home, ".config", "inkbot-web", "settings.json")
}

func webPostRequest(body string) *http.Request {
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/web", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.RemoteAddr = "127.0.0.1:50000"
	return r
}

// Test fixtures exercise the same explicit first-use choice as the panel.
func enableTestWeb(t *testing.T, b *bridge) {
	t.Helper()
	setTestWeb(t, b, true, webPending, 200)
}

func webChange(t *testing.T, b *bridge, enabled bool, status int) {
	t.Helper()
	setTestWeb(t, b, enabled, webOff, status)
}

func setTestWeb(t *testing.T, b *bridge, enabled bool, expected webChoice, status int) {
	t.Helper()
	fields := map[string]any{"session": b.session, "enabled": enabled}
	want := `{"enabled":false}`
	if enabled {
		fields["webEngine"], fields["expected"] = "exa", expected
		want = `{"enabled":true,"webEngine":"exa"}`
	}
	body, _ := json.Marshal(fields)
	w := httptest.NewRecorder()
	b.ServeHTTP(w, webPostRequest(string(body)))
	if status != http.StatusOK {
		checkResponse(t, w, status, "")
		return
	}
	if w.Code != status || w.Body.String() != want+"\n" {
		t.Fatalf("unexpected preference response: %d", w.Code)
	}
}

func webHealth(t *testing.T, b *bridge, want webChoice, header ...string) {
	t.Helper()
	r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	for _, value := range header {
		r.Header.Add("X-InkBot-Web", value)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var data map[string]any
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &data) != nil {
		t.Fatal("invalid health response")
	}
	for key, value := range map[string]any{"webSearch": want == webOn, "webPending": want == webPending, "webEngine": "exa"} {
		if got, ok := data[key]; ok != (want != "") || ok && got != value {
			t.Fatalf("unexpected %s for choice %q", key, want)
		}
	}
}

func TestWebPreferencePersistence(t *testing.T) {
	b, path := webSettingsFixture(t)
	for _, headers := range [][]string{nil, {"1"}, {"2", "2"}, {"2", "1"}, {"true"}} {
		webHealth(t, b, "", headers...)
	}
	webHealth(t, b, webPending, "2")
	if _, err := os.Lstat(filepath.Join(os.Getenv("HOME"), ".config")); !os.IsNotExist(err) {
		t.Fatal("health created settings")
	}
	webChange(t, b, false, 200)
	webHealth(t, b, webOff, "2")
	if err := checkProfileDir(filepath.Dir(path), false, true); err != nil {
		t.Fatal(err)
	}
	if data, err := readPrivateProfile(path); err != nil || string(data) != "{\"enabled\":false}\n" {
		t.Fatal("expected only an owner-private Boolean preference")
	}
	// A new bridge and another eligible provider share the same opt-out.
	next := &bridge{session: strings.Repeat("b", 32), search: b.search,
		completions: &completionsClient{profile: providerProfile{Provider: "custom", Tools: true}}}
	webHealth(t, next, webOff, "2")
	setTestWeb(t, next, true, webPending, 412)
	webChange(t, next, true, 200)
	if data, err := readPrivateProfile(path); err != nil || string(data) != "{\"enabled\":true,\"engine\":\"exa\"}\n" {
		t.Fatal("expected an explicit, private Exa setting")
	}
	webHealth(t, next, webOn, "2")
	webHealth(t, next, "", "1")
	webHealth(t, &bridge{search: b.search}, webOn, "2")
	// A stale panel's in-memory Off is never silently raised by another writer.
	webHealth(t, b, webOff, "2")
	if err := os.WriteFile(path, []byte(webSettingOff), 0600); err != nil {
		t.Fatal(err)
	}
	webHealth(t, next, webOff, "2")
}

func TestWebPreferenceUpgrade(t *testing.T) {
	for _, tc := range []struct {
		tag, record string
		want        webChoice
	}{
		{"missing", "", webPending}, {"legacy", webLegacyOn, webPending}, {"legacy-LF", webLegacyOn + "\n", webPending},
		{"off", webSettingOff, webOff}, {"off-LF", webSettingOff + "\n", webOff}, {"accepted", webSettingOn, webOn},
	} {
		t.Run(tc.tag, func(t *testing.T) {
			b, path := webSettingsFixture(t)
			if tc.record != "" {
				if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(path, []byte(tc.record), 0600); err != nil {
					t.Fatal(err)
				}
			}
			webHealth(t, b, tc.want, "2")
			webHealth(t, b, "", "1")
			if data, err := os.ReadFile(path); string(data) != tc.record || (err != nil && !os.IsNotExist(err)) || (tc.record == "") != os.IsNotExist(err) {
				t.Fatal("health migrated a preference without a choice")
			}
			if tc.want == webPending {
				webChange(t, b, true, 412) // stale Off
				enableTestWeb(t, b)
			} else if tc.want == webOff {
				setTestWeb(t, b, true, webPending, 412) // stale first-use sheet
				webHealth(t, b, webOff, "2")
				webChange(t, b, true, 200)
			}
			// A lost acknowledgment cannot be replayed. Save Off is always
			// available, including from a legacy client.
			setTestWeb(t, b, true, webPending, 412)
			webChange(t, b, true, 412)
			webHealth(t, b, webOn, "2")
			webChange(t, b, false, 200)
			webChange(t, b, false, 200)
			webHealth(t, b, webOff, "2")
		})
	}
}

func TestWebPreferenceRefusals(t *testing.T) {
	b, path := webSettingsFixture(t)
	for _, unsupported := range []*bridge{
		{demo: true, session: b.session, search: b.search},
		{session: b.session, search: b.search, completions: &completionsClient{}},
		{session: b.session},
	} {
		webHealth(t, unsupported, "", "2")
		webChange(t, unsupported, true, 403)
	}
	b.active.Store(&activeChat{})
	webChange(t, b, false, 423)
	b.active.Store(nil)
	b.updates = &updateManager{state: "installing"}
	webChange(t, b, false, 423)
	b.updates = nil

	prefix := `{"session":"` + b.session + `",`
	valid := prefix + `"enabled":false}`
	for _, tc := range []struct {
		body string
		edit func(*http.Request)
		code int
	}{
		{`{"enabled":true}`, nil, 400},
		{`{"session":"stale","enabled":true}`, nil, 409},
		{prefix + `"session":"other","enabled":true}`, nil, 400},
		{prefix + `"enabled":false,"enabled":true}`, nil, 400},
		{prefix + `"enabled":null}`, nil, 400},
		{prefix + `"enabled":true}`, nil, 400},
		{prefix + `"enabled":true,"webEngine":"exa"}`, nil, 400},
		{prefix + `"enabled":true,"expected":"pending"}`, nil, 400},
		{prefix + `"enabled":true,"webEngine":"other","expected":"pending"}`, nil, 400},
		{prefix + `"enabled":true,"webEngine":"exa","expected":"on"}`, nil, 400},
		{prefix + `"enabled":true,"webEngine":"exa","expected":null}`, nil, 400},
		{prefix + `"enabled":true,"webEngine":"exa","webEngine":"exa","expected":"pending"}`, nil, 400},
		{prefix + `"enabled":false,"webEngine":null}`, nil, 400},
		{prefix + `"enabled":false,"expected":"off"}`, nil, 400},
		{prefix + `"enabled":"true"}`, nil, 400},
		{prefix + `"Enabled":false}`, nil, 400},
		{prefix + `"enabled":false,"query":"PRIVATE"}`, nil, 400},
		{valid + `{}`, nil, 400},
		{valid + "\xff", nil, 400},
		{valid + strings.Repeat(" ", 512), nil, 413},
		{valid, func(r *http.Request) { r.Method = "GET" }, 405},
		{valid, func(r *http.Request) { r.Host = "elsewhere.invalid" }, 403},
		{valid, func(r *http.Request) { r.RemoteAddr = "192.0.2.1:123" }, 403},
		{valid, func(r *http.Request) { r.Header.Set("Origin", "") }, 403},
		{valid, func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "") }, 403},
		{valid, func(r *http.Request) { r.URL.RawQuery = "enabled=true" }, 403},
		{valid, func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{valid, func(r *http.Request) { r.Header.Add("Content-Type", "application/json") }, 415},
	} {
		r := webPostRequest(tc.body)
		if tc.edit != nil {
			tc.edit(r)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
		if strings.Contains(w.Body.String(), "PRIVATE") || strings.Contains(w.Body.String(), b.session) {
			t.Fatal("request details in error")
		}
	}
	if _, err := os.Lstat(filepath.Dir(path)); !os.IsNotExist(err) {
		t.Fatal("refused settings request wrote state")
	}
	webHealth(t, b, webPending, "2")
}

func TestWebPreferenceChatRequiresNamedExa(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) {
		t.Fatal("charged for a disallowed Web turn")
		return nil, nil
	})
	b.completions.profile.Tools = true
	b.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("unapproved search")
		return nil, nil
	}
	body := `{"session":"` + b.session + `","messages":[{"role":"user","text":"x"}],`
	on := body + `"webSearch":true,"webEngine":"exa"}`
	checkResponse(t, post(b, on), 403, "Web")
	enableTestWeb(t, b)
	for _, fields := range []string{`"webSearch":true`, `"webSearch":true,"webEngine":null`, `"webSearch":true,"webEngine":"other"`} {
		checkResponse(t, post(b, body+fields+"}"), 403, "Web")
	}
	for _, fields := range []string{`"webEngine":"exa"`, `"webSearch":false,"webEngine":"exa"`, `"webSearch":false,"webEngine":null`, `"webSearch":true,"webEngine":"exa","webEngine":"exa"`} {
		checkResponse(t, post(b, body+fields+"}"), 400, "")
	}
	b.completions.profile.Tools = false
	checkResponse(t, post(b, on), 403, "Web")
	b.completions.profile.Tools = true
	b.demo = true
	checkResponse(t, post(b, on), 403, "Web")
	b.demo = false
	webChange(t, b, false, 200)
	checkResponse(t, post(b, on), 403, "Web")
}

func TestWebPreferenceUnsafeState(t *testing.T) {
	for _, tag := range []string{"home", "config", "directory", "file", "linked-dir", "symlink", "hardlink", "null", "duplicate", "extra", "oversized", "missing-LF", "extra-LF", "foreign"} {
		t.Run(tag, func(t *testing.T) {
			b, path := webSettingsFixture(t)
			enableTestWeb(t, b)
			dir := filepath.Dir(path)
			var err error
			switch tag {
			case "home":
				t.Setenv("HOME", filepath.Join(t.TempDir(), "absent"))
			case "config":
				err = os.Chmod(filepath.Dir(dir), 0777)
			case "directory":
				err = os.Chmod(dir, 0755)
			case "file":
				err = os.Chmod(path, 0644)
			case "linked-dir":
				if err = os.Rename(dir, dir+".original"); err == nil {
					err = os.Symlink(dir+".original", dir)
				}
			case "symlink":
				if err = os.Rename(path, path+".original"); err == nil {
					err = os.Symlink(path+".original", path)
				}
			case "hardlink":
				err = os.Link(path, path+".original")
			case "null":
				err = os.WriteFile(path, []byte(`{"enabled":null}`), 0600)
			case "duplicate":
				err = os.WriteFile(path, []byte(`{"enabled":false,"enabled":true}`), 0600)
			case "extra":
				err = os.WriteFile(path, []byte(`{"enabled":true,"PRIVATE":true}`), 0600)
			case "oversized":
				err = os.WriteFile(path, []byte(strings.Repeat(" ", maxProfileBytes+1)), 0600)
			case "missing-LF":
				err = os.WriteFile(path, []byte(strings.TrimSuffix(webSettingOn, "\n")), 0600)
			case "extra-LF":
				err = os.WriteFile(path, []byte(webSettingOn+"\n"), 0600)
			case "foreign":
				err = os.WriteFile(path, []byte(strings.Replace(webSettingOn, "exa", "other", 1)), 0600)
			}
			if err != nil {
				t.Fatal(err)
			}
			old, err := os.Lstat(path)
			if err != nil {
				t.Fatal(err)
			}
			webHealth(t, b, webOff, "2")
			webChange(t, b, true, 503)
			webChange(t, b, false, 503)
			if now, err := os.Lstat(path); err != nil || !os.SameFile(old, now) {
				t.Fatal("unsafe settings replaced")
			}
		})
	}
}

func TestWebPreferenceFailedOff(t *testing.T) {
	b, path := webSettingsFixture(t)
	enableTestWeb(t, b)
	if err := os.Chmod(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	webChange(t, b, false, 503)
	if err := os.Chmod(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	webHealth(t, b, webOff, "2") // Old On remains on disk but cannot authorize this session.
	checkResponse(t, post(b, `{"session":"`+b.session+`","webSearch":true,"webEngine":"exa","messages":[{"role":"user","text":"x"}]}`), 403, "")
	b.updates = &updateManager{state: "checking"}
	webChange(t, b, false, 200) // A daily check must not prevent a privacy opt-out.
	webHealth(t, &bridge{search: b.search}, webOff, "2")
}

func TestWebPreferenceFailedEnableFromPending(t *testing.T) {
	b, path := webSettingsFixture(t)
	dir := filepath.Dir(path)
	webHealth(t, b, webPending, "2")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0755); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0700) })
	setTestWeb(t, b, true, webPending, 503)
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	webHealth(t, b, webOff, "2")
	setTestWeb(t, b, true, webPending, 412)
	webChange(t, b, false, 200)
	webChange(t, b, true, 200)
	webHealth(t, b, webOn, "2")
}

func TestWebPreferenceConcurrentHealth(t *testing.T) {
	b, _ := webSettingsFixture(t)
	webChange(t, b, false, 200)
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 20 {
				b.webPreference()
			}
		}()
	}
	for i := range 8 {
		webChange(t, b, i%2 == 0, 200)
	}
	wg.Wait()
	webHealth(t, b, webOff, "2")
}
