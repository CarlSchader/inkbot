package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestConnectionInstallGuards(t *testing.T) {
	for _, fault := range []string{"foreign unit", "modified unit", "changed provider", "unknown flags", "another setup", "active job", "stopped", "drop-in", "stale firmware", "wrong CPU", "app alias", "managed marker", "wrong managed path", "modified QMD", "writable app", "writable program", "damaged history", "linked key", "foreign target"} {
		t.Run(fault, func(t *testing.T) {
			c, f := connectionFixture(t, "arm64", fault == "managed marker" || fault == "wrong managed path")
			connectionSettings(t)
			old := c.current
			choice := connectionChoice(t, c, "openai")
			base := c.install.base
			path := f.target.path
			flags := base + "/openai.env"
			switch fault {
			case "foreign unit":
				updateMust(t, os.Remove(path(updateUnit)))
				f.link(updateUnit, "/another.service")
			case "modified unit":
				f.put(base+"/inkbot.service", []byte("not our unit"), 0600)
			case "changed provider":
				updateMust(t, os.Remove(path(base+"/mode.env")))
				f.link(base+"/mode.env", updateHome+"/.config/inkbot.env")
			case "unknown flags":
				f.put(flags, []byte("INKBOT_FLAGS=-provider custom\n"), 0600)
			case "another setup":
				f.fault = "setup"
			case "active job":
				f.token = "job"
			case "stopped":
				f.running = false
			case "drop-in":
				f.fault = "override"
			case "stale firmware":
				f.put("/etc/os-release", []byte("IMG_VERSION=3.30.0.120"), 0600)
			case "wrong CPU":
				f.put("/sys/devices/soc0/machine", []byte("reMarkable 2.0"), 0600)
			case "app alias":
				f.put(vellumApp+"/inkbot", []byte("collision"), 0700)
			case "managed marker":
				f.put(vellumApp+"/"+updateMarker, []byte("unexpected"), 0600)
			case "wrong managed path":
				updateMust(t, os.Remove(path(updateApp)))
				f.link(updateApp, "/elsewhere")
			case "modified QMD":
				f.put(base+"/inkbot.qmd", []byte("VERSION \"3.28.0.172\"\nunknown"), 0600)
			case "writable app":
				updateMust(t, os.Chmod(path(base), 0777))
			case "writable program":
				updateMust(t, os.Chmod(path(base+"/inkbot"), 0777))
			case "damaged history":
				updateMust(t, os.Chmod(old.history.path, 0755))
			case "linked key":
				key, err := providerProfilePath("openai", false)
				updateMust(t, err)
				updateMust(t, os.Link(key, key+".linked"))
			case "foreign target":
				f.link(flags, "/not-a-selector")
			}
			before, err := os.Lstat(path(base + "/mode.env"))
			updateMust(t, err)
			_, issue := c.confirm(context.Background(), old.session, choice.Ticket)
			after, err := os.Lstat(path(base + "/mode.env"))
			updateMust(t, err)
			if issue == nil || c.current != old || old.history.closed || !os.SameFile(before, after) || len(f.actions) != 0 {
				t.Fatal("unsafe switch or old mode damaged")
			}
			if fault == "foreign target" && !f.target.link(flags, "/not-a-selector") {
				t.Fatal("foreign link changed")
			}
		})
	}
}

func TestConnectionSelectorFailure(t *testing.T) {
	c, f := connectionFixture(t, "armv7", false)
	path := f.target.path
	mode := path(updateApp + "/mode.env")
	before := c.install.mode("demo")
	// Cancellation after staging must not leave an optional flag or touch mode.
	accepted := func() bool { return true }
	if c.install.switchMode(before, "demo", "openrouter", func() bool { return false }, accepted) != selectorUnchanged || !os.SameFile(before, c.install.mode("demo")) || !updateAbsent(path(updateApp+"/openrouter.env")) {
		t.Fatal("failed selector change was not isolated")
	}
	// A changed selector at commit is not a file for the application to repair.
	if c.install.switchMode(before, "demo", "openai", func() bool {
		updateMust(t, os.Rename(mode, mode+".old"))
		updateMust(t, os.WriteFile(mode, []byte("user file"), 0600))
		return true
	}, accepted) != selectorUnchanged {
		t.Fatal("concurrent replacement accepted")
	}
	b, err := os.ReadFile(mode)
	if err != nil || string(b) != "user file" {
		t.Fatal("replacement overwritten")
	}
	if matches, _ := filepath.Glob(path(updateHome + "/.inkbot-mode-*")); len(matches) != 0 {
		t.Fatal("unexpected stage left")
	}
}

func TestConnectionSyncFailure(t *testing.T) {
	for _, fault := range []string{"stage", "commit", "rollback", "changed"} {
		t.Run(fault, func(t *testing.T) {
			ctx := context.Background()
			c, f := connectionFixture(t, "arm64", false)
			connectionSettings(t)
			before := c.install.mode("demo")
			old := c.current
			r := connectionChoice(t, c, "openai")
			calls := 0
			c.install.syncDir = func(base string) bool {
				calls++
				switch calls {
				case 1:
					return fault != "stage"
				case 2:
					if fault == "changed" {
						updateMust(t, os.Rename(base+"/mode.env", base+"/aside"))
						f.link(updateApp+"/mode.env", "/foreign")
					}
					return false
				default:
					return fault != "rollback"
				}
			}
			_, issue := c.confirm(ctx, old.session, r.Ticket)
			uncertain := fault == "rollback" || fault == "changed"
			if issue == nil || c.current != old || old.history.closed || c.quarantined != uncertain {
				t.Fatal("unexpected state after failed sync")
			}
			if fault == "changed" {
				files, _ := filepath.Glob(f.target.path(updateHome + "/.inkbot-mode-*/mode.env"))
				if len(files) != 1 || !f.target.link(updateApp+"/mode.env", "/foreign") {
					t.Fatal("lost displaced mode or overwrote foreign selector")
				}
				if info, _ := os.Lstat(files[0]); !os.SameFile(before, info) {
					t.Fatal("wrong backup")
				}
			} else if !os.SameFile(before, c.install.mode("demo")) {
				t.Fatal("old selector not restored")
			}
			if _, issue := c.review(ctx, old.session, "openrouter"); (issue == connectionUncertain) != uncertain {
				t.Fatal("incorrect recovery guard")
			}
		})
	}
}

func TestConnectionChangeDuringCommit(t *testing.T) {
	for _, fault := range []string{"removed", "replaced", "grant", "disconnected"} {
		t.Run(fault, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			c, _ := connectionFixture(t, "arm64", false)
			connectionSettings(t)
			old, before := c.current, c.install.mode("demo")
			target := "openai"
			if fault == "grant" {
				target = "chatgpt"
			}
			r := connectionChoice(t, c, target)
			calls := 0
			c.install.syncDir = func(dir string) bool {
				calls++
				if calls == 2 {
					if c.install.mode(target) == nil {
						t.Fatal("missed selector exchange")
					}
					switch fault {
					case "removed":
						path, err := providerProfilePath(target, false)
						updateMust(t, err)
						updateMust(t, os.Rename(path, path+".aside"))
					case "replaced":
						updateMust(t, saveProviderProfile(target, providerSettings{APIKey: "new-key", Model: "gpt-5", Tools: true}))
					case "grant":
						connectionPlan(t, "new-grant")
					case "disconnected":
						cancel()
					}
				}
				return updateSyncDir(dir)
			}
			_, issue := c.confirm(ctx, old.session, r.Ticket)
			if fault == "disconnected" {
				if issue != nil || c.current == old || c.install.mode(target) == nil || !runningConnectionMatches(c.current) {
					t.Fatal("lost response undid a committed selection")
				}
			} else if issue == nil || c.current != old || c.quarantined || old.history.closed || !os.SameFile(before, c.install.mode("demo")) || calls != 3 {
				t.Fatal("target changed under an approved selector; old connection not safely restored")
			}
		})
	}
}

func TestConnectionActiveIdentity(t *testing.T) {
	for _, provider := range []string{"chatgpt", "openai", "anthropic"} {
		t.Run(provider, func(t *testing.T) {
			ctx := context.Background()
			c, _ := connectionFixture(t, "arm64", false)
			connectionSettings(t)
			start := connectionChoice(t, c, provider)
			id, issue := c.confirm(ctx, c.current.session, start.Ticket)
			if issue != nil {
				t.Fatal(issue)
			}
			old := c.current
			review := connectionChoice(t, c, "demo")
			switch provider {
			case "chatgpt":
				connectionPlan(t, "replacement")
			case "openai":
				updateMust(t, saveProviderProfile("openai", providerSettings{APIKey: "replacement", Model: "gpt-5", Tools: true}))
			case "anthropic":
				updateMust(t, saveSetupProfile("live", providerSettings{APIKey: "replacement"}))
			}
			if _, issue = c.confirm(ctx, id, review.Ticket); issue == nil || c.current != old || c.install.mode(provider) == nil {
				t.Fatal("switched from stale profile")
			}
		})
	}
}

func TestConnectionLabels(t *testing.T) {
	profileHome(t)
	for _, id := range []string{"private-fake", "example/sk-private", "example/ghp_secret", "owner/../model", "owner/https:secret", "owner/my-private-fake-key", "owner/eyJabc123def456ghi789"} {
		updateMust(t, saveProviderProfile("openrouter", providerSettings{Model: id, APIKey: "private-fake"}))
		if _, label := savedConnection("openrouter"); label.Model != "" {
			t.Fatal("unsafe model disclosed")
		}
	}
	for _, host := range []string{"127.1", "123", "0x7f000001", "xn--spoof.invalid", "sk-test.invalid", "private-fake.invalid", "[::ffff:127.0.0.1]", "model.invalid:00443"} {
		updateMust(t, saveProviderProfile("custom", providerSettings{Model: "gpt-5", APIKey: "private-fake", BaseURL: "https://" + host + "/private"}))
		if b, _ := savedConnection("custom"); b != nil {
			t.Fatal("ambiguous destination accepted")
		}
	}
}
