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

const (
	launcherDefault = `{"hideWithToolbar":false}`
	launcherOn      = `{"hideWithToolbar":true}`
)

func launcherRequest(session, body string) *http.Request {
	payload := `{"session":"` + session + `",` + strings.TrimPrefix(body, "{")
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/launcher", strings.NewReader(payload))
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.RemoteAddr = "127.0.0.1:5678"
	return r
}

func checkLauncherPost(t *testing.T, b *bridge, body string, want int) {
	t.Helper()
	w := httptest.NewRecorder()
	b.ServeHTTP(w, launcherRequest(b.session, body))
	if want != 200 {
		checkResponse(t, w, want, "")
		return
	}
	if w.Code != want || w.Body.String() != body+"\n" || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("incorrect launcher acknowledgment: code=%d body=%q", w.Code, w.Body.String())
	}
}

func checkLauncherHealth(t *testing.T, b *bridge, want string, headers ...string) {
	t.Helper()
	r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	for _, value := range headers {
		r.Header.Add("X-InkBot-Launcher", value)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var data map[string]json.RawMessage
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &data) != nil || string(data["launcher"]) != want || strings.Contains(w.Body.String(), "private-fixture") {
		t.Fatalf("unexpected launcher or private data in health: code=%d got=%q want=%q", w.Code, string(data["launcher"]), want)
	}
}

func TestLauncherPersistenceAndRollbackSafety(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	demo := &bridge{session: "demo-session", demo: true}

	// Header gate: older panels without X-InkBot-Launcher: 1 never see the field.
	checkLauncherHealth(t, demo, "")
	checkLauncherHealth(t, demo, "", "true")
	checkLauncherHealth(t, demo, "", "2")
	checkLauncherHealth(t, demo, "", "1", "1")
	// Default OFF (strict fail-open: launcher remains always visible).
	checkLauncherHealth(t, demo, launcherDefault, "1")
	config := filepath.Join(home, ".config")
	if _, err := os.Lstat(config); !os.IsNotExist(err) {
		t.Fatal("health created settings")
	}

	// Save layout first and verify launcher preference lives independently,
	// preserving layout.go's exact 3-field canonical file for rollbacks.
	checkLayoutPost(t, demo, layoutBottom, 200)
	layoutPath := filepath.Join(config, "inkbot-layout", "settings.json")
	layoutBefore, err := readPrivateProfile(layoutPath)
	if err != nil || string(layoutBefore) != layoutBottom+"\n" {
		t.Fatalf("unexpected baseline layout: %v %q", err, string(layoutBefore))
	}

	checkLauncherPost(t, demo, launcherOn, 200)
	dir := filepath.Join(config, "inkbot-launcher")
	path := filepath.Join(dir, "settings.json")
	old, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer old.Close()
	info, err := old.Stat()
	if err != nil || !privateProfileFile(info) || checkProfileDir(dir, false, true) != nil {
		t.Fatal("launcher settings not private")
	}

	// Layout file must remain byte-for-byte canonical for older bridges/clients.
	layoutAfter, err := readPrivateProfile(layoutPath)
	if err != nil || string(layoutAfter) != layoutBottom+"\n" {
		t.Fatalf("launcher save modified layout schema: %v %q", err, string(layoutAfter))
	}
	if _, ok := decodeLayout(layoutAfter); !ok {
		t.Fatal("layout no longer decodes under strict 3-field schema")
	}
	// Older client requesting only X-InkBot-Layout: 1 sees only layout, no launcher.
	r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	r.Header.Set("X-InkBot-Layout", "1")
	w := httptest.NewRecorder()
	demo.ServeHTTP(w, r)
	var health map[string]json.RawMessage
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil {
		t.Fatal("failed health check for legacy layout client")
	}
	if string(health["layout"]) != layoutBottom {
		t.Fatalf("unexpected layout for legacy client: %q", string(health["layout"]))
	}
	if _, hasLauncher := health["launcher"]; hasLauncher {
		t.Fatal("leaked launcher field to legacy client without X-InkBot-Launcher")
	}

	// Persists across provider switch and restart without contacting any provider.
	live := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) { t.Fatal("launcher contacted provider"); return nil, nil })
	live.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("launcher performed web search")
		return nil, nil
	}
	checkLauncherHealth(t, live, launcherOn, "1")
	checkLauncherHealth(t, live, "")
	w = httptest.NewRecorder()
	live.ServeHTTP(w, launcherRequest(demo.session, launcherDefault))
	checkResponse(t, w, 409, "")
	checkLauncherHealth(t, live, launcherOn, "1")

	// Atomic replacement: old open fd keeps prior value, new inode gets new value.
	checkLauncherPost(t, live, launcherDefault, 200)
	data, err := io.ReadAll(old)
	if err != nil || string(data) != launcherOn+"\n" {
		t.Fatal("overwrote prior launcher settings in place")
	}
	current, err := os.Lstat(path)
	if err != nil || os.SameFile(info, current) || !privateProfileFile(current) {
		t.Fatal("not a private atomic replacement")
	}
	if data, err = readPrivateProfile(path); err != nil || string(data) != launcherDefault+"\n" {
		t.Fatal("unexpected launcher record")
	}
	checkLauncherPost(t, live, launcherOn, 200)
	checkLauncherHealth(t, &bridge{session: "restart"}, launcherOn, "1")
	if files, err := os.ReadDir(dir); err != nil || len(files) != 1 || files[0].Name() != "settings.json" {
		t.Fatal("unexpected launcher artifacts")
	}
}

func TestLauncherRequestGuards(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	b := &bridge{session: "current", demo: true}
	for _, bad := range []string{
		`{}`,
		`{"hideWithToolbar":null}`,
		`{"hideWithToolbar":"true"}`,
		`{"hideWithToolbar":"false"}`,
		`{"hideWithToolbar":1}`,
		`{"hideWithToolbar":0}`,
		`{"hideWithToolbar":[]}`,
		`{"hideWithToolbar":{}}`,
		`{"HideWithToolbar":true}`,
		`{"hideWithToolbar":true,"hideWithToo\u006cbar":false}`,
		`{"session":"current","hideWithToolbar":true}`,
		`{"hideWithToolbar":true,"path":"private-fixture"}`,
		`{"hideWithToolbar":true,"dock":"side"}`,
		launcherOn + `{}`,
		launcherOn + "\xff",
	} {
		checkLauncherPost(t, b, bad, 400)
	}
	checkLauncherPost(t, b, launcherOn+strings.Repeat(" ", 512), 413)
	for _, tc := range []struct {
		mutate func(*http.Request)
		code   int
	}{
		{func(r *http.Request) { r.Method = http.MethodGet }, 405},
		{func(r *http.Request) { r.Method = http.MethodPut }, 405},
		{func(r *http.Request) { r.RemoteAddr = "192.0.2.1:123" }, 403},
		{func(r *http.Request) { r.Host = "wrong.invalid" }, 403},
		{func(r *http.Request) { r.Header.Set("Origin", "http://127.0.0.1:47831") }, 403},
		{func(r *http.Request) { r.Header.Set("Origin", "") }, 403},
		{func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "same-origin") }, 403},
		{func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "") }, 403},
		{func(r *http.Request) { r.URL.RawQuery = "hideWithToolbar=1" }, 403},
		{func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{func(r *http.Request) { r.Header.Add("Content-Type", "application/json") }, 415},
	} {
		r := launcherRequest(b.session, launcherOn)
		tc.mutate(r)
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, launcherRequest("", launcherOn))
	checkResponse(t, w, 400, "")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	b.ServeHTTP(httptest.NewRecorder(), launcherRequest(b.session, launcherOn).WithContext(ctx))
	if _, err := os.Lstat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
		t.Fatal("rejected input wrote state")
	}
}

func TestLauncherBusy(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "launcher", demo: true}
	b.active.Store(&activeChat{})
	checkLauncherPost(t, b, launcherOn, 423)
	b.active.Store(nil)
	b.updates = &updateManager{state: "installing"}
	checkLauncherPost(t, b, launcherOn, 423)
	b.updates = nil
	if !b.launcher.beginSave() {
		t.Fatal("could not start a launcher save")
	}
	checkLauncherPost(t, b, launcherOn, 423)
	checkLauncherHealth(t, b, launcherDefault, "1")
	checkResponse(t, post(b, textChat), 200, "Offline demo") // a save never claims the chat slot
	b.launcher.endSave()
	checkLauncherHealth(t, b, launcherDefault, "1")
	checkLauncherPost(t, b, launcherOn, 200)
	checkLauncherHealth(t, b, launcherOn, "1")
}

func TestLauncherRejectsUnsafeSettings(t *testing.T) {
	for _, fault := range []string{
		"linked-dir", "symlink", "hardlink", "mode", "private-dir",
		"invalid-json", "wrong-type", "null", "duplicate", "missing-lf", "crlf", "extra", "oversized",
	} {
		t.Run(fault, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			b := &bridge{session: "launcher", demo: true}
			checkLauncherPost(t, b, launcherOn, 200)
			dir := filepath.Join(home, ".config", "inkbot-launcher")
			path := filepath.Join(dir, "settings.json")
			var err error
			switch fault {
			case "linked-dir":
				if err = os.Rename(dir, dir+".old"); err == nil {
					err = os.Symlink(dir+".old", dir)
				}
			case "symlink":
				if err = os.Rename(path, path+".old"); err == nil {
					err = os.Symlink(path+".old", path)
				}
			case "hardlink":
				err = os.Link(path, path+".linked")
			case "mode":
				err = os.Chmod(path, 0644)
			case "private-dir":
				err = os.Chmod(dir, 0755)
			case "invalid-json":
				err = os.WriteFile(path, []byte("{broken\n"), 0600)
			case "wrong-type":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":"true"}`+"\n"), 0600)
			case "null":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":null}`+"\n"), 0600)
			case "duplicate":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":false,"hideWithToolbar":true}`+"\n"), 0600)
			case "missing-lf":
				err = os.WriteFile(path, []byte(launcherOn), 0600)
			case "crlf":
				err = os.WriteFile(path, []byte(launcherOn+"\r\n"), 0600)
			case "extra":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":true,"private-fixture":true}`+"\n"), 0600)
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
			// Always fail open (false) on any corrupt/unsafe record, and never
			// overwrite a foreign/unsafe file.
			checkLauncherHealth(t, b, launcherDefault, "1")
			checkLauncherPost(t, b, launcherDefault, 503)
			if now, err := os.Lstat(path); err != nil || !os.SameFile(old, now) {
				t.Fatal("unsafe or foreign launcher setting overwritten")
			}
		})
	}
}

func TestLauncherConcurrentHealth(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "launcher", demo: true}
	checkLauncherPost(t, b, launcherOn, 200)
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 60 {
				p := b.launcher.current()
				if p != (launcherPreference{HideWithToolbar: false}) && p != (launcherPreference{HideWithToolbar: true}) {
					t.Error("unexpected launcher preference during atomic replacement")
					return
				}
			}
		}()
	}
	for range 6 {
		checkLauncherPost(t, b, launcherDefault, 200)
		checkLauncherPost(t, b, launcherOn, 200)
	}
	wg.Wait()
	checkLauncherHealth(t, b, launcherOn, "1")
}
