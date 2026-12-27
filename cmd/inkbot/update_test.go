package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// All operations are local recorders. No production installer, system manager,
// release host, provider, or actual tablet paths are used by these tests.
type fakeUpdater struct {
	dir, result, provider              string
	now                                time.Time
	release                            releaseInfo
	checks, stages, discards, installs atomic.Int32
	checkErr, stageErr, installErr     error
}

func updaterFixture(t *testing.T) *fakeUpdater {
	t.Helper()
	f := &fakeUpdater{dir: t.TempDir(), now: time.Unix(1800000000, 0).UTC(),
		release: releaseInfo{Version: "2.1.0", Notes: "テスト release", SHA256: strings.Repeat("a", 64), Bytes: 123456}}
	if err := os.Chmod(f.dir, 0700); err != nil {
		t.Fatal(err)
	}
	return f
}

func (f *fakeUpdater) backend() updateBackend {
	return updateBackend{
		now:    func() time.Time { return f.now },
		result: func() string { return f.result },
		check: func(ctx context.Context) (releaseInfo, error) {
			f.checks.Add(1)
			if _, ok := ctx.Deadline(); !ok {
				return releaseInfo{}, errors.New("missing deadline")
			}
			return f.release, f.checkErr
		},
		stage: func(ctx context.Context, rel releaseInfo) (updateCandidate, error) {
			f.stages.Add(1)
			if _, ok := ctx.Deadline(); !ok || rel != f.release {
				return nil, errors.New("wrong or unbounded download")
			}
			return f, f.stageErr
		},
	}
}

func (f *fakeUpdater) discard() { f.discards.Add(1) }
func (f *fakeUpdater) install(ctx context.Context, provider string) error {
	f.installs.Add(1)
	f.provider = provider
	if _, ok := ctx.Deadline(); !ok {
		return errors.New("missing deadline")
	}
	return f.installErr
}

func (f *fakeUpdater) bridge(t *testing.T, demo bool) *bridge {
	t.Helper()
	b := &bridge{session: randomHex(16), demo: demo, updates: newUpdateManager(f.dir, f.backend())}
	if b.updates == nil {
		t.Fatal("manager unavailable")
	}
	t.Cleanup(b.updates.close)
	return b
}

func updaterRequest(data string) *http.Request {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/update", strings.NewReader(data))
	r.RemoteAddr = "127.0.0.1:50000"
	r.Header.Set("Content-Type", "application/json; charset=utf-8")
	return r
}

func updatePost(b *bridge, action string, args ...string) *httptest.ResponseRecorder {
	fields := map[string]string{"session": b.session, "action": action}
	if len(args) > 0 {
		fields["version"] = args[0]
	}
	if len(args) > 1 {
		fields["ticket"] = args[1]
	}
	data, _ := json.Marshal(fields)
	w := httptest.NewRecorder()
	b.ServeHTTP(w, updaterRequest(string(data)))
	return w
}

func updateCall(t *testing.T, b *bridge, action string, args ...string) updateStatus {
	t.Helper()
	w := updatePost(b, action, args...)
	var info updateStatus
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" || json.Unmarshal(w.Body.Bytes(), &info) != nil || info.Current != appVersion ||
		(info.State == "ready") != validRequestID(info.Ticket) || (info.State != "ready" && info.Ticket != "") {
		t.Fatalf("bad %s response: %d %s", action, w.Code, w.Body)
	}
	for _, private := range []string{"PRIVATE", b.session, strings.Repeat("a", 64), "https://", "settings.json"} {
		if strings.Contains(w.Body.String(), private) {
			t.Fatalf("private detail in %s result", action)
		}
	}
	return info
}

func updateSettled(t *testing.T, b *bridge) updateStatus {
	t.Helper()
	b.updates.workers.Wait()
	return updateCall(t, b, "status")
}

func TestUpdateLifecycleAndPrivateSettings(t *testing.T) {
	f := updaterFixture(t)
	f.result = "rolled-back"
	b := f.bridge(t, false)
	if s := updateCall(t, b, "status"); s.State != "idle" || !s.Automatic || s.Notify || f.checks.Load() != 0 {
		t.Fatal("status started a check")
	}
	if s := updateCall(t, b, "open"); s.State != "checking" {
		t.Fatal("open didn't start an asynchronous check")
	}
	s := updateSettled(t, b)
	if s.State != "available" || !s.Notify || s.Latest != f.release.Version || s.Notes != f.release.Notes || s.Bytes != f.release.Bytes || !strings.Contains(s.LastResult, "restored") {
		t.Fatalf("wrong offer: %+v", s)
	}
	if updateCall(t, b, "later").Notify || updateCall(t, b, "open").Notify || f.checks.Load() != 1 || f.stages.Load() != 0 || f.installs.Load() != 0 {
		t.Fatal("Later repeated a check, nag or download")
	}
	b.updates.close()
	path := filepath.Join(f.dir, "settings.json")
	st, err := os.Stat(path)
	if err != nil || !privateProfileFile(st) {
		t.Fatal("settings are not a private regular file")
	}
	raw, err := os.ReadFile(path)
	if err != nil || strings.Contains(string(raw), f.release.Notes) || strings.Contains(string(raw), f.release.SHA256) || strings.Contains(string(raw), b.session) {
		t.Fatal("stored private/transient update data")
	}
	f.now = f.now.Add(updateInterval - time.Second)
	b = f.bridge(t, false)
	if s := updateCall(t, b, "open"); s.State != "idle" || f.checks.Load() != 1 {
		t.Fatal("lost the cooldown on restart")
	}
	updateCall(t, b, "check")
	if s := updateSettled(t, b); s.State != "available" || s.Notify || f.checks.Load() != 2 {
		t.Fatal("manual check unavailable or Later lost")
	}
	f.now = f.now.Add(updateInterval)
	f.release.Version = "2.10.0"
	updateCall(t, b, "open")
	if s := updateSettled(t, b); !s.Notify || s.Latest != f.release.Version || f.checks.Load() != 3 {
		t.Fatal("did not offer the next version after 24 hours")
	}
	updateCall(t, b, "disable")
	b.updates.close()
	f.now = f.now.Add(2 * updateInterval)
	b = f.bridge(t, false)
	if s := updateCall(t, b, "open"); s.Automatic || s.Notify || f.checks.Load() != 3 {
		t.Fatal("automatic preference not persistent")
	}
	updateCall(t, b, "check")
	if s := updateSettled(t, b); s.State != "available" || s.Notify || f.checks.Load() != 4 {
		t.Fatal("manual check while automatic checks disabled failed")
	}
	updateCall(t, b, "enable")
	updateCall(t, b, "open")
	if f.checks.Load() != 4 {
		t.Fatal("toggle contacted GitHub or manual check did not start cooldown")
	}
	for _, v := range []string{appVersion, "0.5.0"} {
		f.release.Version = v
		updateCall(t, b, "check")
		if s := updateSettled(t, b); s.State != "current" || s.Latest != "" || s.Notify {
			t.Fatal("offered current/older release")
		}
	}
}

func TestUpdateDemoAndFailedCheckCooldown(t *testing.T) {
	f := updaterFixture(t)
	f.checkErr = errors.New("PRIVATE signed URL https://example.invalid")
	f.result = "PRIVATE unknown job outcome"
	b := f.bridge(t, true)
	for range 3 {
		if s := updateCall(t, b, "open"); s.Automatic || s.Notify || s.State != "idle" || s.LastResult != "" {
			t.Fatal("demo automatic check or raw outcome")
		}
	}
	if f.checks.Load() != 0 {
		t.Fatal("demo connected without explicit consent")
	}
	for _, action := range []string{"disable", "enable"} {
		checkResponse(t, updatePost(b, action), 403, "demo")
	}
	updateCall(t, b, "check")
	if s := updateSettled(t, b); s.State != "error" || s.Message == "" || s.Latest != "" || f.checks.Load() != 1 {
		t.Fatal("unexpected check failure")
	}
	b.updates.close()
	b = f.bridge(t, false)
	f.now = f.now.Add(-time.Hour)
	updateCall(t, b, "open")
	f.now = f.now.Add(24 * time.Hour)
	if s := updateCall(t, b, "open"); s.State != "idle" || f.checks.Load() != 1 {
		t.Fatal("failed check/clock rollback bypassed cooldown")
	}
}

func TestUpdateOfferFreshnessAndErrors(t *testing.T) {
	f := updaterFixture(t)
	b := f.bridge(t, false)
	updateCall(t, b, "open")
	s := updateSettled(t, b)
	f.now = f.now.Add(updateInterval)
	checkResponse(t, updatePost(b, "download", s.Latest), 410, "again")
	if v := updateCall(t, b, "status"); v.State != "idle" || v.Notify || v.Latest != "" || f.stages.Load() != 0 || f.checks.Load() != 1 {
		t.Fatal("cached offer outlived the 24h window or status initiated a check")
	}
	for _, known := range []error{errReleaseNetwork, errReleaseLimit, errReleaseFile, errReleaseInvalid, errReleaseStorage} {
		wrapped := fmt.Errorf("PRIVATE transport: %w", known)
		f.checkErr = wrapped
		updateCall(t, b, "check")
		if v := updateSettled(t, b); v.State != "error" || v.Message != known.Error() {
			t.Errorf("missing canonical check failure: %s", v.Message)
		}
		f.checkErr, f.stageErr = nil, wrapped
		updateCall(t, b, "check")
		v := updateSettled(t, b)
		updateCall(t, b, "download", v.Latest)
		if v := updateSettled(t, b); v.State != "error" || v.Message != known.Error() {
			t.Errorf("missing canonical staging failure: %s", v.Message)
		}
	}
	f.release.SHA256 = ""
	updateCall(t, b, "check")
	if v := updateSettled(t, b); v.State != "error" || v.Latest != "" || v.Notify {
		t.Fatal("offered unverified metadata")
	}
}

func TestUpdateHTTPBoundary(t *testing.T) {
	f := updaterFixture(t)
	b := f.bridge(t, true)
	for _, supported := range []bool{false, true} {
		manager := b.updates
		if !supported {
			b.updates = nil
			checkResponse(t, updatePost(b, "check"), 403, "not available")
		}
		for _, header := range []string{"", "0", "1"} {
			r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
			if header != "" {
				r.Header.Set("X-InkBot-Updates", header)
			}
			w := httptest.NewRecorder()
			b.ServeHTTP(w, r)
			var got map[string]any
			if json.Unmarshal(w.Body.Bytes(), &got) != nil || (header == "1" && (got["version"] != appVersion || got["updates"] != supported)) ||
				(header != "1" && (got["version"] != nil || got["updates"] != nil)) {
				t.Fatal("update health fields not correctly gated")
			}
		}
		b.updates = manager
	}
	good := `{"session":"` + b.session + `","action":"check"}`
	for _, tc := range []struct {
		name   string
		change func(*http.Request)
		status int
	}{
		{"GET", func(r *http.Request) { r.Method = "GET" }, 405},
		{"Origin", func(r *http.Request) { r.Header.Set("Origin", "null") }, 403},
		{"browser", func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "same-site") }, 403},
		{"external", func(r *http.Request) { r.RemoteAddr = "192.0.2.1:3020" }, 403},
		{"wrong host", func(r *http.Request) { r.Host = "example.invalid:47831" }, 403},
		{"query", func(r *http.Request) { r.URL.RawQuery = "url=PRIVATE" }, 403},
		{"wrong MIME", func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := updaterRequest(good)
			tc.change(r)
			w := httptest.NewRecorder()
			b.ServeHTTP(w, r)
			checkResponse(t, w, tc.status, "")
		})
	}
	for _, extra := range []string{`{}`, `null`, good + `{}`, strings.Replace(good, b.session, "", 1),
		strings.Replace(good, "{", `{"action":"check",`, 1), strings.Replace(good, "{", `{"url":"PRIVATE",`, 1),
		strings.Replace(good, "{", `{"optional":null,`, 1), strings.Replace(good, `"check"`, `"install"`, 1),
		strings.Replace(good, "check", "download", 1), strings.Replace(good, "check", "PRIVATE", 1)} {
		w := httptest.NewRecorder()
		b.ServeHTTP(w, updaterRequest(extra))
		checkResponse(t, w, 400, "Invalid")
		if strings.Contains(w.Body.String(), "PRIVATE") {
			t.Fatal("request field returned in an error")
		}
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, updaterRequest(strings.Replace(good, b.session, "wrong", 1)))
	checkResponse(t, w, 409, "changed")
	w = httptest.NewRecorder()
	b.ServeHTTP(w, updaterRequest(good+strings.Repeat(" ", 1024)))
	checkResponse(t, w, 413, "size")
	checkResponse(t, updatePost(b, "install", f.release.Version, "../PRIVATE"), 400, "Invalid")
	checkResponse(t, updatePost(b, "download", appVersion), 400, "Invalid")
	checkResponse(t, updatePost(b, "download", f.release.Version), 410, "again")
	if f.checks.Load()+f.stages.Load()+f.installs.Load() != 0 {
		t.Fatal("health/preflight initiated update work")
	}
}

func TestUpdateStateFailsClosed(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	if localUpdateManager() != nil {
		t.Fatal("enabled in-app updates from a test executable")
	}
	if entries, err := os.ReadDir(home); err != nil || len(entries) != 0 {
		t.Fatal("unsupported installation created tablet state")
	}
	for _, kind := range []string{"symlink", "hardlink", "public", "unsafe directory", "malformed", "duplicate", "oversize"} {
		t.Run(kind, func(t *testing.T) {
			f := updaterFixture(t)
			path := filepath.Join(f.dir, "settings.json")
			data, _ := json.Marshal(updateSettings{Automatic: false})
			if err := os.WriteFile(path, data, 0600); err != nil {
				t.Fatal(err)
			}
			var err error
			switch kind {
			case "symlink":
				err = os.Rename(path, path+".original")
				if err == nil {
					err = os.Symlink(path+".original", path)
				}
			case "hardlink":
				err = os.Link(path, path+".linked")
			case "public":
				err = os.Chmod(path, 0644)
			case "unsafe directory":
				err = os.Chmod(f.dir, 0755)
			case "malformed":
				err = os.WriteFile(path, []byte(`{"automatic":null}`), 0600)
			case "duplicate":
				err = os.WriteFile(path, []byte(strings.Replace(string(data), "{", `{"automatic":true,`, 1)), 0600)
			case "oversize":
				err = os.WriteFile(path, append(data, []byte(strings.Repeat(" ", 1<<15))...), 0600)
			}
			if err != nil || newUpdateManager(f.dir, f.backend()) != nil {
				t.Fatalf("state not safely rejected: %v", err)
			}
		})
	}
	f := updaterFixture(t)
	old, current := f.bridge(t, false), f.bridge(t, false)
	updateCall(t, current, "disable")
	if s := updateCall(t, old, "open"); s.State != "error" || f.checks.Load() != 0 {
		t.Fatal("stale manager overwrote an externally changed preference")
	}
	if state, ok := loadUpdateSettings(f.dir); !ok || state.Automatic {
		t.Fatal("off switch lost")
	}
}

func TestUpdateConcurrentOpensAndDisable(t *testing.T) {
	f := updaterFixture(t)
	backend := f.backend()
	started := make(chan struct{})
	backend.check = func(ctx context.Context) (releaseInfo, error) {
		if f.checks.Add(1) == 1 {
			close(started)
		}
		<-ctx.Done()
		return f.release, nil // canceled operation must not publish its late result
	}
	b := &bridge{session: randomHex(16), updates: newUpdateManager(f.dir, backend)}
	defer b.updates.close()
	var wg sync.WaitGroup
	for range 24 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if w := updatePost(b, "open"); w.Code != 200 || !strings.Contains(w.Body.String(), `"state":"checking"`) {
				t.Error("open did not coalesce")
			}
		}()
	}
	wg.Wait()
	<-started
	if s, ok := loadUpdateSettings(f.dir); !ok || !s.Checked.Equal(f.now) {
		t.Fatal("attempt was not recorded before network started")
	}
	updateCall(t, b, "disable")
	if s := updateSettled(t, b); s.Automatic || s.State != "idle" || s.Notify || f.checks.Load() != 1 {
		t.Fatal("disable failed to cancel the single automatic check")
	}
}

func prepareFakeUpdate(t *testing.T, b *bridge) updateStatus {
	t.Helper()
	updateCall(t, b, "check")
	s := updateSettled(t, b)
	if s.State != "available" || updateCall(t, b, "download", s.Latest).State != "downloading" {
		t.Fatal("check did not produce an actionable offer")
	}
	s = updateSettled(t, b)
	if s.State != "ready" {
		t.Fatalf("not ready: %+v", s)
	}
	return s
}

func TestUpdateDownloadCancelFailureAndExpiry(t *testing.T) {
	f := updaterFixture(t)
	backend := f.backend()
	started := make(chan struct{})
	backend.stage = func(ctx context.Context, rel releaseInfo) (updateCandidate, error) {
		close(started)
		<-ctx.Done()
		return f, nil // cancellation won even though a candidate was produced
	}
	b := &bridge{session: randomHex(16), updates: newUpdateManager(f.dir, backend)}
	defer b.updates.close()
	updateCall(t, b, "open")
	s := updateSettled(t, b)
	checkResponse(t, updatePost(b, "download", "9.9.9"), 410, "again")
	updateCall(t, b, "download", s.Latest)
	<-started
	checkResponse(t, updatePost(b, "check"), 423, "first")
	updateCall(t, b, "cancel")
	if s := updateSettled(t, b); s.State != "available" || s.Ticket != "" || f.discards.Load() != 1 {
		t.Fatal("late canceled download escaped cleanup")
	}
	b.updates.close()
	b = f.bridge(t, false)
	f.stageErr = errors.New("PRIVATE staging path")
	updateCall(t, b, "check")
	s = updateSettled(t, b)
	updateCall(t, b, "download", s.Latest)
	if s := updateSettled(t, b); s.State != "error" || s.Message == "" || f.discards.Load() != 2 {
		t.Fatal("partial download retained")
	}
	f.stageErr = nil
	s = prepareFakeUpdate(t, b)
	if updateCall(t, b, "cancel").State != "available" || f.discards.Load() != 3 {
		t.Fatal("prepared update retained after cancellation")
	}
	checkResponse(t, updatePost(b, "install", s.Latest, s.Ticket), 410, "again")
	next := prepareFakeUpdate(t, b)
	if next.Ticket == s.Ticket {
		t.Fatal("ticket reused")
	}
	checkResponse(t, updatePost(b, "install", s.Latest, s.Ticket), 410, "again")
	checkResponse(t, updatePost(b, "install", "3.0.0", next.Ticket), 410, "again")
	f.now = f.now.Add(updateTicketTTL)
	checkResponse(t, updatePost(b, "install", next.Latest, next.Ticket), 410, "again")
	if s := updateCall(t, b, "status"); s.State != "available" || s.Ticket != "" || f.installs.Load() != 0 || f.discards.Load() != 4 {
		t.Fatal("expired ticket still actionable")
	}
	prepareFakeUpdate(t, b)
	b.updates.close()
	if f.discards.Load() != 5 {
		t.Fatal("prepared files left on bridge shutdown")
	}
}

func TestUpdateInterruptedJobRecovery(t *testing.T) {
	f := updaterFixture(t)
	b := f.bridge(t, true)
	s := prepareFakeUpdate(t, b)
	updateCall(t, b, "install", s.Latest, s.Ticket)
	updateSettled(t, b)
	f.now = f.now.Add(3 * time.Minute)
	checkResponse(t, post(b, textChat), 503, "restarting")
	f.now = f.now.Add(time.Minute)
	checkResponse(t, post(b, textChat), 200, "Offline demo")
	if v := updateCall(t, b, "status"); v.State != "error" || v.LastResult != "" || !strings.Contains(v.Message, "not confirmed") {
		t.Fatal("lost interrupted-job failure or inferred successful installation")
	}
	f.result = "manual"
	if v := updateCall(t, b, "status"); !strings.Contains(v.LastResult, "recovery") {
		t.Fatal("manual recovery required but not shown")
	}
}

func TestUpdateInstallExcludesChatAndReplay(t *testing.T) {
	f := updaterFixture(t)
	b := f.bridge(t, false)
	started, finish := make(chan struct{}), make(chan struct{})
	unblock := sync.OnceFunc(func() { close(finish) })
	defer unblock()
	b.api = newClaudeClient("PRIVATE mock", "mock")
	b.api.http.Transport = responsesTransport(func(*http.Request) (*http.Response, error) {
		close(started)
		<-finish
		return testPlanResponse(200, `{"content":[{"type":"text","text":"done"}]}`), nil
	})
	s := prepareFakeUpdate(t, b)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- post(b, textChat) }()
	<-started
	checkResponse(t, updatePost(b, "install", s.Latest, s.Ticket), 423, "first")
	if updateCall(t, b, "status").Ticket != s.Ticket || f.installs.Load() != 0 {
		t.Fatal("installation interrupted a chat or consumed a refused ticket")
	}
	unblock()
	checkResponse(t, <-done, 200, "done")
	if updateCall(t, b, "install", s.Latest, s.Ticket).State != "installing" {
		t.Fatal("missing handoff state")
	}
	checkResponse(t, post(b, textChat), 503, "restarting")
	checkResponse(t, updatePost(b, "install", s.Latest, s.Ticket), 423, "first")
	checkResponse(t, updatePost(b, "cancel"), 423, "first")
	if v := updateSettled(t, b); v.State != "installing" || f.provider != "anthropic" || f.installs.Load() != 1 || f.discards.Load() != 0 {
		t.Fatal("wrong provider, lost job ownership or duplicated installation")
	}
	f.result = "failed"
	if v := updateCall(t, b, "status"); v.State != "error" || v.LastResult == "" || b.updates.installing() {
		t.Fatal("missed a job failure before bridge restart")
	}
	b.updates.close()
	f.result = "installed"
	b = f.bridge(t, true)
	if s := updateCall(t, b, "status"); !strings.Contains(s.LastResult, "success") || s.State != "idle" {
		t.Fatal("last job receipt lost on restart")
	}
	f.installErr = errors.New("PRIVATE job diagnostic")
	s = prepareFakeUpdate(t, b)
	updateCall(t, b, "install", s.Latest, s.Ticket)
	if s := updateSettled(t, b); s.State != "error" || s.Message == "" || f.provider != "demo" || f.discards.Load() != 1 {
		t.Fatal("failed handoff left installation locked")
	}
	checkResponse(t, post(b, textChat), 200, "Offline demo")
}
