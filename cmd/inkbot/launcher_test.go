package main

import (
	"bytes"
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
	launcherDefault   = `{"hideWithToolbar":false}`
	launcherOn        = `{"hideWithToolbar":true}`
	launcherV2Default = `{"hideWithToolbar":false,"placement":"corner"}`
	launcherV2Hide    = `{"hideWithToolbar":true,"placement":"corner"}`
	launcherV2Rail    = `{"hideWithToolbar":true,"placement":"rail"}`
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
		t.Fatalf("incorrect launcher acknowledgment: code=%d body=%q want=%q", w.Code, w.Body.String(), body+"\n")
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

// Simulate the exact strict v0.17.0-v0.19.0 1-field decoder to verify rollback safety.
func decodeLegacyV17Launcher(data []byte) (launcherPreferenceV1, bool) {
	var p launcherPreferenceV1
	raw, _ := json.Marshal(p)
	if json.Unmarshal(data, &p) != nil {
		return launcherPreferenceV1{}, false
	}
	raw, _ = json.Marshal(p)
	raw = append(raw, '\n')
	if !bytes.Equal(data, raw) {
		return launcherPreferenceV1{}, false
	}
	return p, true
}

func TestLauncherPersistenceAndRollbackSafety(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	demo := &bridge{session: "demo-session", demo: true}

	// Header gate: older panels without X-InkBot-Launcher: 1|2 never see the field.
	checkLauncherHealth(t, demo, "")
	checkLauncherHealth(t, demo, "", "true")
	checkLauncherHealth(t, demo, "", "3")
	checkLauncherHealth(t, demo, "", "1", "1")
	checkLauncherHealth(t, demo, "", "2", "2")
	checkLauncherHealth(t, demo, "", "1", "2")
	// Default OFF (strict fail-open: launcher remains always visible in top-right corner).
	checkLauncherHealth(t, demo, launcherDefault, "1")
	checkLauncherHealth(t, demo, launcherV2Default, "2")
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

	// Legacy v1 POST saves exact v1 canonical encoding on disk.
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
	if data, err := readPrivateProfile(path); err != nil || string(data) != launcherOn+"\n" {
		t.Fatalf("unexpected v1 on-disk record: %v %q", err, string(data))
	} else if legacy, ok := decodeLegacyV17Launcher(data); !ok || !legacy.HideWithToolbar {
		t.Fatalf("v1 corner hide record broke v0.17.0 rollback decoder: ok=%v %+v", ok, legacy)
	}
	checkLauncherHealth(t, demo, launcherOn, "1")
	checkLauncherHealth(t, demo, launcherV2Hide, "2")

	// v2 POST with "rail" persists canonical 2-field encoding; v1 health still
	// emits exact 1-field shape, and v0.17.0 rollback decoder fails open cleanly.
	checkLauncherPost(t, demo, launcherV2Rail, 200)
	railDisk, err := readPrivateProfile(path)
	if err != nil || string(railDisk) != launcherV2Rail+"\n" {
		t.Fatalf("unexpected rail on-disk record: %v %q", err, string(railDisk))
	}
	if legacy, ok := decodeLegacyV17Launcher(railDisk); ok || legacy.HideWithToolbar {
		t.Fatalf("v0.17.0 rollback must fail open on newer rail record, got ok=%v %+v", ok, legacy)
	}
	checkLauncherHealth(t, demo, launcherOn, "1")
	checkLauncherHealth(t, demo, launcherV2Rail, "2")

	// Switching back from "rail" to v2 corner restores byte-identical v1 file on disk
	// so rollbacks remain seamless for corner users.
	checkLauncherPost(t, demo, launcherV2Default, 200)
	cornerDisk, err := readPrivateProfile(path)
	if err != nil || string(cornerDisk) != launcherDefault+"\n" {
		t.Fatalf("v2 corner default should write canonical v1 bytes, got: %v %q", err, string(cornerDisk))
	}
	if legacy, ok := decodeLegacyV17Launcher(cornerDisk); !ok || legacy.HideWithToolbar {
		t.Fatalf("restored corner record failed v0.17.0 rollback decoder: ok=%v %+v", ok, legacy)
	}
	checkLauncherPost(t, demo, launcherV2Hide, 200)
	if data, err := readPrivateProfile(path); err != nil || string(data) != launcherOn+"\n" {
		t.Fatalf("v2 corner hide should write canonical v1 bytes, got: %v %q", err, string(data))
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
	checkLauncherPost(t, demo, launcherV2Rail, 200)
	live := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) { t.Fatal("launcher contacted provider"); return nil, nil })
	live.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("launcher performed web search")
		return nil, nil
	}
	checkLauncherHealth(t, live, launcherOn, "1")
	checkLauncherHealth(t, live, launcherV2Rail, "2")
	checkLauncherHealth(t, live, "")
	w = httptest.NewRecorder()
	live.ServeHTTP(w, launcherRequest(demo.session, launcherV2Default))
	checkResponse(t, w, 409, "")
	checkLauncherHealth(t, live, launcherV2Rail, "2")

	// Atomic replacement: old open fd keeps prior value, new inode gets new value.
	// Legacy v1 client POST can also cleanly replace a v2 rail setting.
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
	checkLauncherPost(t, live, launcherV2Rail, 200)
	checkLauncherHealth(t, &bridge{session: "restart"}, launcherV2Rail, "2")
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
		`{"placement":"rail"}`,
		`{"hideWithToolbar":false,"placement":"rail"}`,
		`{"hideWithToolbar":true,"placement":""}`,
		`{"hideWithToolbar":true,"placement":null}`,
		`{"hideWithToolbar":true,"placement":"left"}`,
		`{"hideWithToolbar":true,"placement":"top"}`,
		`{"hideWithToolbar":true,"placement":1}`,
		`{"hideWithToolbar":true,"placement":"rail","extra":true}`,
		launcherOn + `{}`,
		launcherOn + "\xff",
	} {
		checkLauncherPost(t, b, bad, 400)
	}
	checkLauncherPost(t, b, launcherV2Rail+strings.Repeat(" ", 512), 413)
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
		r := launcherRequest(b.session, launcherV2Rail)
		tc.mutate(r)
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, launcherRequest("", launcherV2Rail))
	checkResponse(t, w, 400, "")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	b.ServeHTTP(httptest.NewRecorder(), launcherRequest(b.session, launcherV2Rail).WithContext(ctx))
	if _, err := os.Lstat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
		t.Fatal("rejected input wrote state")
	}
}

func TestLauncherBusy(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "launcher", demo: true}
	b.active.Store(&activeChat{})
	checkLauncherPost(t, b, launcherV2Rail, 423)
	b.active.Store(nil)
	b.updates = &updateManager{state: "installing"}
	checkLauncherPost(t, b, launcherV2Rail, 423)
	b.updates = nil
	if !b.launcher.beginSave() {
		t.Fatal("could not start a launcher save")
	}
	checkLauncherPost(t, b, launcherV2Rail, 423)
	checkLauncherHealth(t, b, launcherDefault, "1")
	checkLauncherHealth(t, b, launcherV2Default, "2")
	checkResponse(t, post(b, textChat), 200, "Offline demo") // a save never claims the chat slot
	b.launcher.endSave()
	checkLauncherHealth(t, b, launcherV2Default, "2")
	checkLauncherPost(t, b, launcherV2Rail, 200)
	checkLauncherHealth(t, b, launcherV2Rail, "2")
}

func TestLauncherRejectsUnsafeSettings(t *testing.T) {
	for _, fault := range []string{
		"linked-dir", "symlink", "hardlink", "mode", "private-dir",
		"invalid-json", "wrong-type", "null", "duplicate", "missing-lf", "crlf", "extra", "oversized",
		"noncanonical-corner", "rail-without-hide", "bad-placement",
	} {
		t.Run(fault, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			b := &bridge{session: "launcher", demo: true}
			checkLauncherPost(t, b, launcherV2Rail, 200)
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
				err = os.WriteFile(path, []byte(launcherV2Rail), 0600)
			case "crlf":
				err = os.WriteFile(path, []byte(launcherV2Rail+"\r\n"), 0600)
			case "extra":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":true,"placement":"rail","private-fixture":true}`+"\n"), 0600)
			case "oversized":
				err = os.WriteFile(path, []byte(strings.Repeat(" ", maxProfileBytes+1)), 0600)
			case "noncanonical-corner":
				err = os.WriteFile(path, []byte(launcherV2Hide+"\n"), 0600)
			case "rail-without-hide":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":false,"placement":"rail"}`+"\n"), 0600)
			case "bad-placement":
				err = os.WriteFile(path, []byte(`{"hideWithToolbar":true,"placement":"left"}`+"\n"), 0600)
			}
			if err != nil {
				t.Fatal(err)
			}
			old, err := os.Lstat(path)
			if err != nil {
				t.Fatal(err)
			}
			// Always fail open (corner, always visible) on any corrupt/unsafe record,
			// and never overwrite a foreign/unsafe file.
			checkLauncherHealth(t, b, launcherDefault, "1")
			checkLauncherHealth(t, b, launcherV2Default, "2")
			checkLauncherPost(t, b, launcherV2Default, 503)
			if now, err := os.Lstat(path); err != nil || !os.SameFile(old, now) {
				t.Fatal("unsafe or foreign launcher setting overwritten")
			}
		})
	}
}

func TestLauncherConcurrentHealth(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "launcher", demo: true}
	checkLauncherPost(t, b, launcherV2Rail, 200)
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 60 {
				p := b.launcher.current()
				if p != (launcherPreference{HideWithToolbar: false}) &&
					p != (launcherPreference{HideWithToolbar: true}) &&
					p != (launcherPreference{HideWithToolbar: true, Placement: launcherPlacementRail}) {
					t.Error("unexpected launcher preference during atomic replacement")
					return
				}
			}
		}()
	}
	for range 6 {
		checkLauncherPost(t, b, launcherV2Default, 200)
		checkLauncherPost(t, b, launcherV2Hide, 200)
		checkLauncherPost(t, b, launcherV2Rail, 200)
	}
	wg.Wait()
	checkLauncherHealth(t, b, launcherV2Rail, "2")
	checkLauncherHealth(t, b, launcherOn, "1")
}
