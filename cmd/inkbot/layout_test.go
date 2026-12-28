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
	layoutDefault = `{"dock":"side","side":0,"bottom":0}`
	layoutBottom  = `{"dock":"bottom","side":1,"bottom":9999}`
	layoutSide    = `{"dock":"side","side":6025,"bottom":3340}`
)

func layoutRequest(session, layout string) *http.Request {
	body := `{"session":"` + session + `",` + strings.TrimPrefix(layout, "{")
	r := httptest.NewRequest(http.MethodPost, "http://"+listenAddr+"/v1/layout", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.RemoteAddr = "127.0.0.1:5678"
	return r
}

func checkLayoutPost(t *testing.T, b *bridge, layout string, want int) {
	t.Helper()
	w := httptest.NewRecorder()
	b.ServeHTTP(w, layoutRequest(b.session, layout))
	if want != 200 {
		checkResponse(t, w, want, "")
		return
	}
	if w.Code != want || w.Body.String() != layout+"\n" || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("incorrect layout acknowledgment")
	}
}

func checkLayoutHealth(t *testing.T, b *bridge, want string, headers ...string) {
	t.Helper()
	r := httptest.NewRequest(http.MethodGet, "http://"+listenAddr+"/health", nil)
	for _, value := range headers {
		r.Header.Add("X-InkBot-Layout", value)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var data map[string]json.RawMessage
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &data) != nil || string(data["layout"]) != want || strings.Contains(w.Body.String(), "private-fixture") {
		t.Fatal("unexpected layout or private data in health")
	}
}

func TestLayoutPersistence(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	demo := &bridge{session: "demo-session", demo: true}
	checkLayoutHealth(t, demo, "")
	checkLayoutHealth(t, demo, "", "true")
	checkLayoutHealth(t, demo, "", "1", "1")
	checkLayoutHealth(t, demo, layoutDefault, "1")
	config := filepath.Join(home, ".config")
	if _, err := os.Lstat(config); !os.IsNotExist(err) {
		t.Fatal("health created settings")
	}
	checkLayoutPost(t, demo, layoutBottom, 200)
	dir := filepath.Join(config, "inkbot-layout")
	path := filepath.Join(dir, "settings.json")
	old, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer old.Close()
	info, err := old.Stat()
	if err != nil || !privateProfileFile(info) || checkProfileDir(dir, false, true) != nil {
		t.Fatal("layout settings not private")
	}
	live := streamBridge(t, "custom", func(*http.Request) (*http.Response, error) { t.Fatal("layout contacted provider"); return nil, nil })
	live.search = func(context.Context, string, string) ([]webResult, error) {
		t.Fatal("layout performed web search")
		return nil, nil
	}
	checkLayoutHealth(t, live, layoutBottom, "1") // no document tools, new provider and session
	checkLayoutHealth(t, live, "")
	w := httptest.NewRecorder()
	live.ServeHTTP(w, layoutRequest(demo.session, layoutSide))
	checkResponse(t, w, 409, "")
	checkLayoutHealth(t, live, layoutBottom, "1")
	checkLayoutPost(t, live, layoutSide, 200)
	data, err := io.ReadAll(old)
	if err != nil || string(data) != layoutBottom+"\n" {
		t.Fatal("overwrote prior settings in place")
	}
	current, err := os.Lstat(path)
	if err != nil || os.SameFile(info, current) || !privateProfileFile(current) {
		t.Fatal("not a private atomic replacement")
	}
	if data, err = readPrivateProfile(path); err != nil || string(data) != layoutSide+"\n" {
		t.Fatal("unexpected layout record")
	}
	checkLayoutHealth(t, &bridge{session: "restart"}, layoutSide, "1")
	checkLayoutPost(t, demo, layoutDefault, 200)
	checkLayoutHealth(t, live, layoutDefault, "1")
	if entries, err := os.ReadDir(config); err != nil || len(entries) != 1 || entries[0].Name() != "inkbot-layout" {
		t.Fatal("changed unrelated settings/history")
	}
	if files, err := os.ReadDir(dir); err != nil || len(files) != 1 || files[0].Name() != "settings.json" {
		t.Fatal("unexpected layout artifacts")
	}
}

func TestLayoutRequestGuards(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	b := &bridge{session: "current", demo: true}
	for _, bad := range []string{
		`{"dock":"left","side":0,"bottom":0}`, `{"dock":null,"side":0,"bottom":0}`, `{"dock":"side","bottom":0}`,
		`{"dock":"bottom","side":1,"bottom":null}`, `{"side":0,"bottom":0}`, `{"dock":"side","side":1,"Bottom":2}`,
		`{"dock":"side","side":0,"bottom":0,"bo\u0074tom":9876}`, `{"session":"current","dock":"side","side":0,"bottom":0}`,
		`{"dock":"side","side":1,"bottom":1,"path":"private-fixture"}`, layoutBottom + `{}`, layoutBottom + "\xff",
	} {
		checkLayoutPost(t, b, bad, 400)
	}
	for _, bad := range []string{`null`, `true`, `"5"`, `1.0`, `1e3`, `-1`, `-0`, `10000`, `65536`, `18446744073709551616`} {
		checkLayoutPost(t, b, strings.Replace(layoutBottom, `"side":1`, `"side":`+bad, 1), 400)
		checkLayoutPost(t, b, strings.Replace(layoutBottom, `"bottom":9999`, `"bottom":`+bad, 1), 400)
	}
	checkLayoutPost(t, b, layoutBottom+strings.Repeat(" ", 512), 413)
	for _, tc := range []struct {
		mutate func(*http.Request)
		code   int
	}{
		{func(r *http.Request) { r.Method = http.MethodGet }, 405},
		{func(r *http.Request) { r.RemoteAddr = "192.0.2.1:123" }, 403},
		{func(r *http.Request) { r.Host = "wrong.invalid" }, 403},
		{func(r *http.Request) { r.Header.Set("Origin", "") }, 403},
		{func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "") }, 403},
		{func(r *http.Request) { r.URL.RawQuery = "side=7" }, 403},
		{func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{func(r *http.Request) { r.Header.Add("Content-Type", "application/json") }, 415},
	} {
		r := layoutRequest(b.session, layoutBottom)
		tc.mutate(r)
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.code, "")
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, layoutRequest("", layoutSide))
	checkResponse(t, w, 400, "")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	b.ServeHTTP(httptest.NewRecorder(), layoutRequest(b.session, layoutBottom).WithContext(ctx))
	if _, err := os.Lstat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
		t.Fatal("rejected input wrote state")
	}
}

func TestLayoutBusy(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "layout", demo: true}
	b.active.Store(&activeChat{})
	checkLayoutPost(t, b, layoutBottom, 423)
	b.active.Store(nil)
	b.updates = &updateManager{state: "installing"}
	checkLayoutPost(t, b, layoutBottom, 423)
	b.updates = nil
	if !b.layout.beginSave() {
		t.Fatal("could not start a layout save")
	}
	checkLayoutPost(t, b, layoutBottom, 423)
	checkLayoutHealth(t, b, layoutDefault, "1")
	checkResponse(t, post(b, textChat), 200, "Offline demo") // a save never claims the chat slot
	b.layout.endSave()
	checkLayoutHealth(t, b, layoutDefault, "1")
	checkLayoutPost(t, b, layoutSide, 200)
}

func TestLayoutRejectsUnsafeSettings(t *testing.T) {
	for _, fault := range []string{"linked-dir", "symlink", "hardlink", "mode", "private-dir", "invalid", "out-of-range", "duplicate", "missing-lf", "extra", "oversized"} {
		t.Run(fault, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			b := &bridge{session: "layout", demo: true}
			checkLayoutPost(t, b, layoutBottom, 200)
			dir := filepath.Join(home, ".config", "inkbot-layout")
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
			case "invalid":
				err = os.WriteFile(path, []byte(`{"dock":"top","side":0,"bottom":0}`+"\n"), 0600)
			case "out-of-range":
				err = os.WriteFile(path, []byte(strings.Replace(layoutBottom, "9999", "10000", 1)+"\n"), 0600)
			case "duplicate":
				err = os.WriteFile(path, []byte(`{"dock":"bottom","side":0,"side":1,"bottom":9999}`+"\n"), 0600)
			case "missing-lf":
				err = os.WriteFile(path, []byte(layoutBottom), 0600)
			case "extra":
				err = os.WriteFile(path, []byte(strings.Replace(layoutSide, "{", `{"private-fixture":true,`, 1)+"\n"), 0600)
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
			checkLayoutHealth(t, b, layoutDefault, "1")
			checkLayoutPost(t, b, layoutSide, 503)
			if now, err := os.Lstat(path); err != nil || !os.SameFile(old, now) {
				t.Fatal("unsafe or foreign layout overwritten")
			}
		})
	}
}

func TestLayoutConcurrentHealth(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := &bridge{session: "layout", demo: true}
	checkLayoutPost(t, b, layoutBottom, 200)
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 50 {
				l := b.layout.current()
				if l != (panelLayout{"side", 6025, 3340}) && l != (panelLayout{"bottom", 1, 9999}) {
					t.Error("unexpected layout during atomic replacement")
					return
				}
			}
		}()
	}
	for range 5 {
		checkLayoutPost(t, b, layoutSide, 200)
		checkLayoutPost(t, b, layoutBottom, 200)
	}
	wg.Wait()
	checkLayoutHealth(t, b, layoutBottom, "1")
}
