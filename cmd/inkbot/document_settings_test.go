//go:build linux

package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func accessHealth(t *testing.T, b *bridge, want *documentAccess, model string, headers ...string) {
	t.Helper()
	r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
	for _, value := range headers {
		r.Header.Add("X-InkBot-Access", value)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var health map[string]json.RawMessage
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("invalid health response")
	}
	if raw, ok := health["documentAccess"]; ok != (want != nil) || ok && (string(raw)+"\n" != string(want.data()) || string(health["documents"]) != "true") {
		t.Fatal("wrong document permissions")
	}
	if raw, ok := health["openRouterModel"]; ok != (model != "") || ok && string(raw) != `"`+model+`"` {
		t.Fatal("wrong running OpenRouter model")
	}
	for _, private := range []string{"private-fixture", "private-endpoint", "openrouter.ai/api", os.Getenv("HOME")} {
		if private != "" && strings.Contains(w.Body.String(), private) {
			t.Fatal("private data in health")
		}
	}
}

func accessRequest(body string) *http.Request {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/document-access", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json; charset=utf-8")
	r.RemoteAddr = "127.0.0.1:1234"
	return r
}

func changeAccess(t *testing.T, b *bridge, field string, value documentAccess, status int) {
	t.Helper()
	data, _ := json.Marshal(map[string]any{"session": b.session, "field": field, "text": value.Text, "library": value.Library, "images": value.Images})
	w := httptest.NewRecorder()
	b.ServeHTTP(w, accessRequest(string(data)))
	if status == 200 {
		if w.Code != status || w.Body.String() != string(value.data()) {
			t.Fatal("wrong document permission acknowledgement")
		}
	} else {
		checkResponse(t, w, status, "")
	}
}

func TestRunningOpenRouterModel(t *testing.T) {
	actionLibrary(t)
	settings := providerSettings{Model: "vendor/current:free", APIKey: "private-fixture"}
	if err := saveProviderProfile("openrouter", settings); err != nil {
		t.Fatal(err)
	}
	running, err := selectBridge(false, false, "openrouter", false, false)
	if err != nil {
		t.Fatal(err)
	}
	settings.Model, settings.Tools = "~vendor/new:nitro", true
	if err := saveProviderProfile("openrouter", settings); err != nil {
		t.Fatal(err)
	}
	// A wizard save is not a running-provider change. Even when Tools is off,
	// opt-in health must describe the old connection until an actual restart.
	accessHealth(t, running, nil, "")
	accessHealth(t, running, nil, "", "1", "1")
	accessHealth(t, running, nil, "", "yes")
	accessHealth(t, running, nil, "vendor/current:free", "1")
	next, err := selectBridge(false, false, "openrouter", false, false)
	if err != nil {
		t.Fatal(err)
	}
	all := documentAccess{true, true, true}
	accessHealth(t, next, &all, settings.Model, "1")
	p := &next.completions.profile
	for _, id := range []string{"openrouter/auto", strings.Repeat("m", 256)} {
		p.Model = id
		accessHealth(t, next, &all, id, "1")
	}
	for _, bad := range []string{p.APIKey, "vendor/" + p.APIKey, "sk-or-test-value", "https://private-endpoint/api", "../id", "a\nb", strings.Repeat("a", 257)} {
		p.Model = bad
		accessHealth(t, next, &all, "", "1")
	}
	p.Provider, p.Model, p.Endpoint = "custom", "private-fixture", "http://private-endpoint/v1"
	accessHealth(t, next, &all, "", "1")
	next.demo = true
	accessHealth(t, next, nil, "", "1")
}

func TestDocumentAccessPersistence(t *testing.T) {
	actionLibrary(t)
	b := &bridge{session: "first", search: func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("settings contacted web")
		return nil, nil
	}}
	all := documentAccess{true, true, true}
	accessHealth(t, b, nil, "")
	accessHealth(t, b, &all, "", "1")
	config := filepath.Join(os.Getenv("HOME"), ".config")
	if _, err := os.Lstat(config); !os.IsNotExist(err) {
		t.Fatal("health created settings")
	}
	webChange(t, b, false, 200)
	path := filepath.Join(config, "inkbot-access", "settings.json")
	for _, step := range []struct {
		field string
		value documentAccess
	}{
		{"text", documentAccess{false, true, true}}, {"images", documentAccess{false, true, false}},
		{"text", documentAccess{true, true, false}}, {"library", documentAccess{true, false, false}},
		{"text", documentAccess{}}, {"images", documentAccess{false, false, true}},
		{"text", documentAccess{true, false, true}}, {"library", all},
	} {
		choice := step.value
		previous, _ := os.Lstat(path)
		changeAccess(t, b, step.field, choice, 200)
		info, err := os.Lstat(path)
		if err != nil || !privateProfileFile(info) || previous != nil && os.SameFile(info, previous) || checkProfileDir(filepath.Dir(path), false, true) != nil {
			t.Fatal("unsafe or non-atomic setting save")
		}
		data, err := os.ReadFile(path)
		if err != nil || string(data) != string(choice.data()) {
			t.Fatal("unexpected data in saved setting")
		}
		next := &bridge{session: "other", completions: &completionsClient{profile: providerProfile{Provider: "custom", Tools: true}}}
		accessHealth(t, next, &choice, "", "1")
		webHealth(t, b, webOff, "2")
	}
	// A removed setting must not silently lift an observed opt-out.
	partial := documentAccess{Text: true, Images: true}
	changeAccess(t, b, "library", partial, 200)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	accessHealth(t, b, &partial, "", "1")
	changeAccess(t, b, "library", all, 200)
	accessHealth(t, b, &all, "", "1")
}

func TestDocumentAccessStalePanel(t *testing.T) {
	actionLibrary(t)
	b := &bridge{session: "shared"}
	// Two panels both saw all three choices on. One turns off images;
	// the other's old payload must not turn images on while disabling search.
	first := documentAccess{Text: true, Library: true}
	changeAccess(t, b, "images", first, 200)
	changeAccess(t, b, "library", documentAccess{Text: true, Images: true}, 412)
	changeAccess(t, b, "images", first, 412)
	changeAccess(t, b, "off", documentAccess{Text: true}, 400)
	accessHealth(t, b, &first, "", "1")
	accessHealth(t, &bridge{session: "restart"}, &first, "", "1")
	changeAccess(t, b, "off", documentAccess{}, 200)
	accessHealth(t, b, &documentAccess{}, "", "1")
}

func TestDocumentAccessGuards(t *testing.T) {
	b := &bridge{session: "fixture-session"}
	t.Setenv("HOME", t.TempDir())
	accessHealth(t, b, nil, "", "1")
	changeAccess(t, b, "off", documentAccess{}, 403)
	actionLibrary(t)
	for _, unsupported := range []*bridge{{session: b.session, demo: true}, {session: b.session, completions: &completionsClient{}}} {
		accessHealth(t, unsupported, nil, "", "1")
		changeAccess(t, unsupported, "off", documentAccess{}, 403)
	}
	b.active.Store(&activeChat{})
	changeAccess(t, b, "off", documentAccess{}, 423)
	b.active.Store(nil)
	b.updates = &updateManager{state: "installing"}
	changeAccess(t, b, "off", documentAccess{}, 423)
	b.updates = nil
	const valid = `{"session":"fixture-session","field":"images","text":true,"library":true,"images":false}`
	for _, tc := range []struct {
		body string
		edit func(*http.Request)
		code int
	}{
		{`{}`, nil, 400}, {strings.Replace(valid, "fixture-session", "stale", 1), nil, 409},
		{strings.Replace(valid, `"text":true,`, "", 1), nil, 400}, {strings.Replace(valid, `"images":false`, `"images":null`, 1), nil, 400},
		{strings.Replace(valid, `"library":true`, `"library":false,"libr\u0061ry":true`, 1), nil, 400},
		{strings.Replace(valid, `"field":"images",`, "", 1), nil, 400}, {strings.Replace(valid, `"field":"images"`, `"field":"other"`, 1), nil, 400},
		{strings.Replace(valid, `"text":true`, `"Text":true`, 1), nil, 400}, {strings.Replace(valid, "{", `{"secret":"private-fixture",`, 1), nil, 400},
		{valid + `{}`, nil, 400}, {valid + strings.Repeat(" ", 512), nil, 413},
		{valid, func(r *http.Request) { r.Method = "GET" }, 405}, {valid, func(r *http.Request) { r.Host = "elsewhere.invalid" }, 403},
		{valid, func(r *http.Request) { r.RemoteAddr = "192.0.2.1:1234" }, 403}, {valid, func(r *http.Request) { r.Header.Set("Origin", "") }, 403},
		{valid, func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "") }, 403}, {valid, func(r *http.Request) { r.URL.RawQuery = "text=true" }, 403},
		{valid, func(r *http.Request) { r.Header.Add("Content-Type", "application/json") }, 415},
	} {
		r := accessRequest(tc.body)
		if tc.edit != nil {
			tc.edit(r)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
		if strings.Contains(w.Body.String(), "private-fixture") || strings.Contains(w.Body.String(), b.session) {
			t.Fatal("released invalid input")
		}
	}
	if _, err := os.Lstat(filepath.Join(os.Getenv("HOME"), ".config")); !os.IsNotExist(err) {
		t.Fatal("invalid settings created state")
	}
}

func TestDocumentAccessFailsClosed(t *testing.T) {
	for _, fault := range []string{"link", "hardlink", "dir", "mode", "shape", "duplicate", "oversized"} {
		t.Run(fault, func(t *testing.T) {
			actionLibrary(t)
			b := &bridge{session: "test"}
			changeAccess(t, b, "library", documentAccess{Text: true, Images: true}, 200)
			path := filepath.Join(os.Getenv("HOME"), ".config", "inkbot-access", "settings.json")
			var err error
			switch fault {
			case "link":
				if err = os.Rename(path, path+".previous"); err == nil {
					err = os.Symlink(path+".previous", path)
				}
			case "hardlink":
				err = os.Link(path, path+".link")
			case "dir":
				err = os.Chmod(filepath.Dir(path), 0755)
			case "mode":
				err = os.Chmod(path, 0644)
			case "shape":
				err = os.WriteFile(path, []byte(`{"text":true}`), 0600)
			case "duplicate":
				err = os.WriteFile(path, []byte(`{"text":false,"text":true,"library":true,"images":true}`+"\n"), 0600)
			case "oversized":
				err = os.WriteFile(path, []byte(strings.Repeat(" ", maxProfileBytes+1)), 0600)
			}
			if err != nil {
				t.Fatal(err)
			}
			old, err := os.Lstat(path)
			if err != nil {
				t.Fatal(err)
			}
			// A failed write alone, even without a preceding health read, latches Off.
			if fault != "mode" {
				accessHealth(t, b, &documentAccess{}, "", "1")
			}
			changeAccess(t, b, "off", documentAccess{}, 503)
			if st, err := os.Lstat(path); err != nil || !os.SameFile(st, old) {
				t.Fatal("overwrote unrecognized settings")
			}
			if fault == "mode" {
				if err = os.Chmod(path, 0600); err != nil {
					t.Fatal(err)
				}
				accessHealth(t, b, &documentAccess{}, "", "1")
				changeAccess(t, b, "off", documentAccess{}, 200)
				changeAccess(t, b, "text", documentAccess{Text: true}, 200)
				accessHealth(t, b, &documentAccess{Text: true}, "", "1")
			}
		})
	}
}

func TestDocumentAccessEnforcesGrants(t *testing.T) {
	root := selectedNotebook(t)
	calls := 0
	var wire string
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		calls++
		data, _ := io.ReadAll(r.Body)
		wire = string(data)
		if strings.Contains(wire, "requireCurrent") || strings.Contains(wire, "documentAccess") || strings.Contains(wire, fixtureUUID(1)) {
			t.Fatal("sent local metadata")
		}
		return testPlanResponse(200, webDoneJSON), nil
	})
	b.completions.profile.Tools = true
	base := `{"session":"synthetic-session","messages":[{"role":"user","text":"question"}]}`
	request := func(fields string) string { return strings.Replace(base, "{", `{"documents":{`+fields+`},`, 1) }
	const current = `"requireCurrent":true,`
	id := `"id":"` + fixtureUUID(1) + `"`
	ordinary := request(current + id + `,"images":true,"library":true`)
	old := request(id + `,"images":false,"library":false`)
	crop := strings.Replace(selectedRequest(), `"selection":true`, current+`"selection":true`, 1)
	check := func(body string, status int) {
		t.Helper()
		before := calls
		checkResponse(t, post(b, body), status, "")
		if (calls != before) != (status == 200) {
			t.Fatal("wrong provider admission")
		}
	}
	check(base, 200)
	if strings.Contains(wire, `"tools":`) {
		t.Fatal("no documents should mean no saved access")
	}
	check(old, 200)
	if strings.Contains(wire, "saved library") || strings.Contains(wire, `"image":`) {
		t.Fatal("legacy grant widened")
	}
	check(ordinary, 200)
	if !strings.Contains(wire, "saved library") || !strings.Contains(wire, `"image":`) {
		t.Fatal("missing enabled capabilities")
	}
	check(strings.Replace(crop, `"images":true`, `"images":false`, 1), 400) // no implicit crop
	check(request(current+`"library":true`), 400)
	check(request(current+`"library":true,"id":"`+fixtureUUID(2)+`"`), 400)
	docWrite(t, root, fixtureUUID(2)+".metadata", []byte(`{"type":"DocumentType","visibleName":"Deleted","deleted":true}`))
	check(request(current+`"library":true,"id":"`+fixtureUUID(2)+`"`), 400)
	check(request(`"library":true`), 200) // explicit older library-only request
	changeAccess(t, b, "images", documentAccess{Text: true, Library: true}, 200)
	check(ordinary, 403)
	check(request(current+id+`,"library":true`), 200)
	changeAccess(t, b, "library", documentAccess{Text: true}, 200)
	changeAccess(t, b, "images", documentAccess{Text: true, Images: true}, 200)
	check(ordinary, 403)
	check(request(current+id+`,"images":true`), 200)
	check(request(`"library":true`), 403)
	changeAccess(t, b, "images", documentAccess{Text: true}, 200)
	check(crop, 200)
	if strings.Contains(wire, "search_documents") || !strings.Contains(wire, `"enum":[0]`) {
		t.Fatal("crop widened")
	}
	check(strings.Replace(crop, `"library":false`, `"library":true`, 1), 400)
	changeAccess(t, b, "library", documentAccess{Text: true, Library: true}, 200)
	changeAccess(t, b, "images", documentAccess{true, true, true}, 200)
	// Master Off must override both remembered On switches and a crop grant.
	changeAccess(t, b, "text", documentAccess{Library: true, Images: true}, 200)
	check(crop, 403)
	check(old, 403)
	check(ordinary, 403)
	check(base, 200)
	changeAccess(t, b, "text", documentAccess{true, true, true}, 200)
	if err := os.Rename(root, root+".removed"); err != nil {
		t.Fatal(err)
	}
	check(ordinary, 400)
}

func TestDocumentAccessConcurrentHealth(t *testing.T) {
	actionLibrary(t)
	b := &bridge{session: "fixture"}
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 30 {
				b.access.current()
			}
		}()
	}
	for i := range 8 {
		changeAccess(t, b, "library", documentAccess{Text: true, Library: i%2 == 1, Images: true}, 200)
	}
	wg.Wait()
	accessHealth(t, b, &documentAccess{true, true, true}, "", "1")
}
