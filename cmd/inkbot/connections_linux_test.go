package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// Disposable HOME, synthetic app and intercepted service manager only. No
// account, model, token or update requests, not even to a test HTTP server.
func connectionFixture(t *testing.T, arch string, managed bool) (*connectionSwitch, *updateFixtureHost) {
	t.Helper()
	f := newUpdateFixture(t, arch, updateFixture(t))
	base := updateApp
	path := f.target.path
	t.Setenv("HOME", path(updateHome))
	t.Setenv("ANTHROPIC_API_KEY", "wrong-environment")
	if _, ok := localConnectionInstall(); ok {
		t.Fatal("unmanaged executable or test HOME enabled switching")
	}
	if managed {
		base = vellumApp
		updateMust(t, os.MkdirAll(filepath.Dir(path(base)), 0700))
		updateMust(t, os.Rename(path(updateApp), path(base)))
		f.link(updateApp, base)
		updateMust(t, os.Remove(path(base+"/"+updateMarker)))
		for file, mode := range map[string]os.FileMode{"inkbot": 0755, "inkbot.service": 0644, "demo.env": 0644} {
			updateMust(t, os.Chmod(path(base+"/"+file), mode))
		}
		for link, name := range map[string]string{updateUnit: "inkbot.service", updateQRR + "/inkbot.qmd": "inkbot.qmd", "/proc/" + strconv.Itoa(os.Getpid()) + "/exe": "inkbot"} {
			updateMust(t, os.Remove(path(link)))
			f.link(link, base+"/"+name)
		}
	}
	updateMust(t, os.Remove(path(base+"/mode.env")))
	f.link(base+"/mode.env", base+"/demo.env")
	// Like a new demo-only installation, none of the optional flags exist.
	for _, f := range updateFlags[1:] {
		updateMust(t, os.Remove(path(base+"/"+f.name+".env")))
	}
	dir := path(updateHome + "/.config/" + historyDirName)
	updateMust(t, os.Mkdir(dir, 0700))
	b := threadBridge(t, dir, &bridge{demo: true, search: searchExa})
	return &connectionSwitch{current: b, install: connectionInstall{f.target, base, updateSyncDir}}, f
}

func connectionPlan(t *testing.T, generation string) {
	t.Helper()
	dir, err := configDir()
	updateMust(t, err)
	s, err := openPlanStore(dir, true)
	updateMust(t, err)
	defer s.dir.Close()
	s.Accounts = []registration{{ClientID: "private-id", Subject: "private-sub", Email: "private@example.invalid"}}
	s.Active, s.Generation, s.Model = "private-id", generation, "gpt-5"
	// Expired but refreshable: a review/switch must not try to refresh it.
	s.Tokens = &planTokens{Access: "private-access", Refresh: "private-refresh", ID: "private-token", Scope: planScope, Expires: 1}
	updateMust(t, s.save())
}

func connectionSettings(t *testing.T) {
	t.Helper()
	updateMust(t, saveSetupProfile("live", providerSettings{APIKey: "private-claude"}))
	updateMust(t, saveProviderProfile("openai", providerSettings{APIKey: "private-openai", Model: "gpt-5", Tools: true}))
	updateMust(t, saveProviderProfile("openrouter", providerSettings{APIKey: "private-router", Model: "example/model:free", Tools: true}))
	updateMust(t, saveProviderProfile("custom", providerSettings{APIKey: "private-custom", Model: "qwen3", BaseURL: "http://127.0.0.1:19832/private-service", AllowHTTP: true, DisableStreaming: true}))
	connectionPlan(t, "private-generation")
}

func connectionChoice(t *testing.T, c *connectionSwitch, provider string) connectionReview {
	t.Helper()
	r, issue := c.review(context.Background(), c.current.session, provider)
	if issue != nil || r.Provider != provider || !validRequestID(r.Ticket) {
		t.Fatalf("review of %s failed: %v", provider, issue)
	}
	data, err := json.Marshal(r)
	if err != nil || strings.Contains(string(data), "private") || strings.Contains(string(data), "wrong-environment") || strings.Contains(string(data), "chat/completions") {
		t.Fatal("review disclosed non-public data")
	}
	return r
}

func TestConnectionsSaved(t *testing.T) {
	ctx := context.Background()
	for _, arch := range []string{"armv7", "arm64"} {
		for _, managed := range []bool{false, true} {
			t.Run(arch+"/managed="+strconv.FormatBool(managed), func(t *testing.T) {
				c, f := connectionFixture(t, arch, managed)
				connectionSettings(t)
				planPath := settingsFile("chatgpt")
				initial := c.current
				threadCall(t, initial, historyDocA, "append", loadThread(t, initial, historyDocA).Revision, threadPair("demo only"))
				initial.web.off = true
				initial.access.last = &documentAccess{Images: true}
				for _, want := range []connectionLabel{
					{Provider: "openai", Model: "gpt-5", Tools: true},
					{Provider: "chatgpt", Model: "gpt-5", Tools: true},
					{Provider: "openrouter", Model: "example/model:free", Tools: true},
					{Provider: "anthropic", Model: "claude-sonnet-4-6", Tools: true},
					{Provider: "custom", Model: "qwen3", Authority: "127.0.0.1:19832", HTTP: true},
					{Provider: "demo"},
				} {
					old := c.current
					r := connectionChoice(t, c, want.Provider)
					if r.connectionLabel != want || old != c.current || c.install.mode(old.provider()) == nil {
						t.Fatal("unexpected review or premature switch")
					}
					session, issue := c.confirm(ctx, old.session, r.Ticket)
					b := c.current
					if issue != nil || session == old.session || !validRequestID(session) || b.session != session || b.provider() != want.Provider || !b.switched || !old.history.closed || c.pending != nil {
						t.Fatalf("switch to %s failed: %v", want.Provider, issue)
					}
					if _, failure := c.confirm(ctx, old.session, r.Ticket); failure != connectionStale {
						t.Fatal("old session accepted")
					}
					if c.install.verify(ctx, b.provider()) == nil || !runningConnectionMatches(b) || !b.web.off || (b.webCapable() && b.webPreference() != webOff) || b.access.current() != (documentAccess{Images: true}) {
						t.Fatal("lost opt-out or durable selector")
					}
					if b.provider() == "anthropic" && b.api.key != "private-claude" {
						t.Fatal("used ambient Claude key")
					}
					if b.provider() == "custom" && (b.completions.profile.Tools || !b.completions.profile.DisableStreaming) {
						t.Fatal("changed profile settings")
					}
					prior := loadThread(t, b, historyDocA)
					if b.demo && len(prior.Messages) != 2 || !b.demo && len(prior.Messages) != 0 {
						t.Fatal("history crossed a profile boundary")
					}
					if !b.demo {
						threadCall(t, b, historyDocA, "disable", prior.Revision, nil)
					}
					// The unchanged updater must accept only the standalone layout.
					inv, err := f.target.preflight(ctx, false)
					if managed && (err == nil || f.target.servicePID(ctx, bridgeUnit) != "") || !managed && (err != nil || inv.Provider != b.provider()) {
						t.Fatal("wrong OTA eligibility")
					}
				}
				if !os.SameFile(planPath, settingsFile("chatgpt")) || len(f.actions) != 0 {
					t.Fatal("unexpected grant write or service action")
				}
			})
		}
	}
}

func TestConnectionsChallenges(t *testing.T) {
	ctx := context.Background()
	c, f := connectionFixture(t, "arm64", false)
	old := c.current
	for _, bad := range []string{"", "live", "../../other", "demo", "openai", "chatgpt", "anthropic", "custom"} {
		if _, issue := c.review(ctx, old.session, bad); issue == nil || c.pending != nil {
			t.Fatal("unexpected choice", bad)
		}
	}
	connectionSettings(t)
	first := connectionChoice(t, c, "openai")
	second := connectionChoice(t, c, "custom")
	if c.cancel(old.session, first.Ticket) != connectionExpired || c.cancel("stale", second.Ticket) != connectionStale || c.cancel(old.session, second.Ticket) != nil {
		t.Fatal("stale-tab cancellation")
	}
	if _, issue := c.confirm(ctx, old.session, second.Ticket); issue != connectionExpired {
		t.Fatal("canceled choice accepted")
	}
	choice := connectionChoice(t, c, "openai")
	c.pending.expires = time.Now().Add(-time.Second)
	if _, issue := c.confirm(ctx, old.session, choice.Ticket); issue != connectionExpired {
		t.Fatal("expired choice accepted")
	}
	choice = connectionChoice(t, c, "chatgpt")
	connectionPlan(t, "other-generation")
	if _, issue := c.confirm(ctx, old.session, choice.Ticket); issue != connectionStale {
		t.Fatal("changed grant accepted")
	}
	choice = connectionChoice(t, c, "openai")
	updateMust(t, saveProviderProfile("openai", providerSettings{APIKey: "changed-key", Model: "gpt-5", Tools: true}))
	if _, issue := c.confirm(ctx, old.session, choice.Ticket); issue != connectionStale {
		t.Fatal("changed key accepted")
	}
	if _, issue := c.confirm(ctx, old.session, choice.Ticket); issue != connectionExpired {
		t.Fatal("failed ticket reusable")
	}
	choice = connectionChoice(t, c, "openai")
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, issue := c.confirm(canceled, old.session, choice.Ticket); issue == nil {
		t.Fatal("disconnected choice accepted")
	}
	if old != c.current || c.current.switched || c.install.mode("demo") == nil || !updateAbsent(f.target.path(updateApp+"/openai.env")) {
		t.Fatal("cancellation changed installation")
	}
}

func TestConnectionsConcurrentConfirmation(t *testing.T) {
	ctx := context.Background()
	c, _ := connectionFixture(t, "armv7", false)
	connectionSettings(t)
	old := c.current
	choice := connectionChoice(t, c, "custom")
	c.mu.RLock()
	_, issue := c.confirm(ctx, old.session, choice.Ticket)
	c.mu.RUnlock()
	if issue != connectionBusy {
		t.Fatal("did not reject concurrent reader")
	}
	old.active.Store(&activeChat{})
	if _, issue := c.review(ctx, old.session, "openai"); issue != connectionBusy {
		t.Fatal("reviewed during send")
	}
	old.active.Store(nil)
	for _, m := range []*updateManager{{state: "installing"}, {closed: true}, {cancel: func() {}}, {candidate: &fakeUpdater{}}} {
		old.updates = m
		if _, issue := c.review(ctx, old.session, "openai"); issue != connectionBusy {
			t.Fatal("reviewed during update")
		}
	}
	old.updates = nil
	var wg sync.WaitGroup
	results := make(chan *problem, 8)
	for range cap(results) {
		wg.Add(1)
		go func() { defer wg.Done(); _, issue := c.confirm(ctx, old.session, choice.Ticket); results <- issue }()
	}
	wg.Wait()
	close(results)
	count := 0
	for issue := range results {
		if issue == nil {
			count++
		} else if issue != connectionBusy && issue != connectionStale {
			t.Fatal("unexpected error")
		}
	}
	if count != 1 || c.current.provider() != "custom" {
		t.Fatal("nonexclusive use")
	}
}

func TestConnectionsReviewAndWebExaAcrossSwitch(t *testing.T) {
	ctx := context.Background()
	c, _ := connectionFixture(t, "arm64", false)
	connectionSettings(t)
	c.current.connections = true
	// Switch to openai first so a saved-content review ticket can be prepared.
	r1 := connectionChoice(t, c, "openai")
	if _, issue := c.confirm(ctx, c.current.session, r1.Ticket); issue != nil {
		t.Fatal(issue)
	}
	first := c.current
	// Fresh live tool-capable profile advertises Exa Web: Choose via X-InkBot-Web: 2.
	req := connectionPost("GET", "/health", "")
	req.Header.Set("X-InkBot-Web", "2")
	out := connectionResponse(t, c, req, 200)
	if out["webEngine"] != webEngine || out["webSearch"] != false || out["webPending"] != true {
		t.Fatalf("unexpected Exa web health after switch: %v", out)
	}
	// Prepare a review ticket on first; canceling a switch must keep it intact.
	ticket := &contextTicket{owner: contextOwner{session: first.session}}
	first.reviews.put(ticket)
	ticketID := ticket.id
	cancelChoice := connectionChoice(t, c, "anthropic")
	if issue := c.cancel(first.session, cancelChoice.Ticket); issue != nil {
		t.Fatal(issue)
	}
	first.reviews.mu.Lock()
	kept := first.reviews.pending != nil && first.reviews.pending.id == ticketID
	first.reviews.mu.Unlock()
	if !kept {
		t.Fatal("canceled switch invalidated active review preview")
	}
	// Confirming a switch must invalidate old review tickets and carry web.off cleanly.
	first.web.off = true
	switchChoice := connectionChoice(t, c, "anthropic")
	if _, issue := c.confirm(ctx, first.session, switchChoice.Ticket); issue != nil {
		t.Fatal(issue)
	}
	if first.reviews.take(ticketID) != nil || c.current.reviews.take(ticketID) != nil {
		t.Fatal("review ticket survived profile switch")
	}
	req = connectionPost("GET", "/health", "")
	req.Header.Set("X-InkBot-Web", "2")
	out = connectionResponse(t, c, req, 200)
	if out["webEngine"] != webEngine || out["webSearch"] != false || out["webPending"] != false || c.current.webPreference() != webOff {
		t.Fatalf("web.off guard not preserved in Exa health after switch: %v", out)
	}
}
