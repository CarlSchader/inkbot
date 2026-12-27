package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// A disposable tree and service/process model only. Every service command,
// wait, download and health call is intercepted. Directory exchanges and
// on-disk validation (including the XOVI maps) are the production operations.
type updateFixtureHost struct {
	t                   *testing.T
	target              updateTarget
	old                 updateInventory
	uiPID, token, fault string
	running             bool
	actions             []string
}

func (f *updateFixtureHost) put(path string, b []byte, mode os.FileMode) {
	f.t.Helper()
	path = f.target.path(path)
	updateMust(f.t, os.MkdirAll(filepath.Dir(path), 0700))
	updateMust(f.t, os.WriteFile(path, b, mode))
}
func (f *updateFixtureHost) link(path, dst string) {
	f.t.Helper()
	path = f.target.path(path)
	updateMust(f.t, os.MkdirAll(filepath.Dir(path), 0700))
	updateMust(f.t, os.Symlink(dst, path))
}
func newUpdateFixture(t *testing.T, arch string, files map[string][]byte) *updateFixtureHost {
	t.Helper()
	f := &updateFixtureHost{t: t, running: true, uiPID: "11112222"}
	f.target = updateTarget{root: t.TempDir(), arch: arch}
	f.target.system = updateSystem{command: f.command, pause: func(context.Context, time.Duration) bool { return true }, health: f.health}
	model := "reMarkable Ferrari"
	if arch == "armv7" {
		model = "reMarkable 2.0"
	}
	fw := "3.28.0.172"
	f.put("/etc/os-release", []byte("IMG_VERSION=\""+fw+"\"\n"), 0644)
	f.put("/sys/devices/soc0/machine", []byte(model+"\n"), 0644)
	f.put(updateQRR+"/hashtab", []byte("\x00\x00\x00\x0a"+fw+"\x00/qml/device/view/documentview/DocumentView.qml"), 0600)
	f.link(updateQRR+"/inkbot.qmd", updateApp+"/inkbot.qmd")
	f.link(updateUnit, updateApp+"/inkbot.service")
	f.link(updateDrop+"/extensions.d", updateXovi+"/extensions.d")
	f.link(updateDrop+"/exthome", updateXovi+"/exthome")
	f.put(updateDrop+"/00-xovi.conf", []byte("[Service]\nEnvironment=\"LD_PRELOAD=/home/root/xovi/xovi.so\"\nEnvironment=\"XOVI_ROOT=/home/root/xovi/services/xochitl.service/\"\n"), 0600)
	f.put(updateDrop+"/qt-resource-rebuilder.conf", []byte("[Service]\nEnvironment=\"QML_DISABLE_DISK_CACHE=1\"\nEnvironment=\"QML_XHR_ALLOW_FILE_WRITE=1\"\nEnvironment=\"QML_XHR_ALLOW_FILE_READ=1\"\n"), 0644)
	f.put("/proc/self/mountinfo", []byte("1 2 3 4 "+updateDrop+" rw - tmpfs tmpfs rw\n"), 0600)
	var maps string
	for _, path := range []string{updateXovi + "/xovi.so", updateXovi + "/extensions.d/qt-resource-rebuilder.so"} {
		f.put(path, []byte("synthetic "+path), 0755)
		st, err := os.Lstat(f.target.path(path))
		updateMust(t, err)
		stat := st.Sys().(*syscall.Stat_t)
		maps += fmt.Sprintf("0000-0001 r-xp 00000000 %s %d %s\n", updateDevice(stat), stat.Ino, path)
	}
	f.target.system.loaderHash = updateHash(f.target.path(updateXovi+"/xovi.so"), 0, 512)
	f.target.system.qrrHash = updateHash(f.target.path(updateXovi+"/extensions.d/qt-resource-rebuilder.so"), 0, 512)
	for _, pid := range []string{f.uiPID, "11113333"} {
		f.link("/proc/"+pid+"/exe", "/usr/bin/xochitl")
		f.put("/proc/"+pid+"/maps", []byte(maps), 0600)
	}
	f.link("/proc/"+strconv.Itoa(os.Getpid())+"/exe", updateApp+"/inkbot")
	for _, name := range updateFiles {
		key := name
		if name == "inkbot" || name == "inkbot-pdf" {
			key += "-" + arch
		}
		data := files[key]
		if len(data) == 0 {
			t.Fatal("missing release member", key)
		}
		if name == "inkbot.qmd" {
			data = append([]byte("VERSION \""+fw+"\"\n"), data...)
		}
		mode, _ := updateFileSpec(name)
		f.put(updateApp+"/"+name, data, mode)
	}
	app := f.target.path(updateApp)
	old := updateInventory{Provider: "chatgpt", Firmware: fw, Selectors: 31, UnitTime: time.Unix(1700000000, 123456789).UnixNano()}
	if arch == "armv7" {
		old.Provider = "anthropic"
	} // the target need not exist: never read the key
	updateMust(t, old.applySelectors(app))
	old.Digest = payloadDigest(app, fw)
	f.put(updateApp+"/"+updateMarker, []byte(appVersion+" "+old.Digest+"\n"), 0600)
	updateMust(t, os.MkdirAll(f.target.path(updateReceipt), 0700))
	f.old = old
	if got, err := f.target.preflight(context.Background(), false); err != nil || got != old {
		t.Fatalf("bad fixture: %v", err)
	}
	return f
}
func (f *updateFixtureHost) command(_ context.Context, path string, args ...string) (string, error) {
	if path == updateRun {
		cmd := strings.Join(args, " ")
		if !strings.HasSuffix(cmd, " /home/root/inkbot/inkbot update-job") || !strings.Contains(cmd, "--unit=inkbot-update.service") || !strings.Contains(cmd, "--property=RuntimeMaxSec=") || strings.Contains(cmd, "--wait") {
			f.t.Fatal("unexpected dispatch")
		}
		for _, a := range args {
			if pin, ok := strings.CutPrefix(a, "--setenv=INKBOT_UPDATE="); ok {
				f.token = pin
			}
		}
		if f.fault == "dispatch" {
			return "", context.DeadlineExceeded
		}
		return "", nil
	}
	if path != updateCtl || len(args) < 2 {
		f.t.Fatal("unexpected command")
	}
	pid := strconv.Itoa(os.Getpid())
	if args[0] == "show" {
		if args[2] == "--property=LoadState" {
			if f.fault == "setup" && args[1] == "inkbot-setup.service" || args[1] == updateJobUnit && f.token != "" {
				return "loaded", nil
			}
			return "not-found", nil
		}
		if args[2] == "--property=MainPID" && args[1] == updateJobUnit && f.token != "" {
			return pid, nil
		}
		if args[2] != "--all" || args[3] != "--property=ActiveState,MainPID,NRestarts,NeedDaemonReload,FragmentPath,DropInPaths" {
			f.t.Fatal("unexpected properties")
		}
		unit, paths := updateUnit, ""
		if args[1] == notebookUnit {
			pid, unit, paths = f.uiPID, "/usr/lib/systemd/system/xochitl.service", updateDrop+"/00-xovi.conf "+updateDrop+"/qt-resource-rebuilder.conf /usr/lib/systemd/system/xochitl.service.d/xochitl-service-override.conf"
		} else if !f.running {
			return "ActiveState=inactive", nil
		}
		if f.fault == "override" {
			paths += " /another.conf"
		}
		return "MainPID=" + pid + "\nNRestarts=0\nActiveState=active\nFragmentPath=" + unit + "\nDropInPaths=" + paths + "\nNeedDaemonReload=no", nil
	}
	event := strings.Join(args, " ")
	f.actions = append(f.actions, event)
	switch event {
	case "stop inkbot.service":
		f.running = false
	case "start inkbot.service":
		f.running = true
	case "restart xochitl.service":
		if f.fault == "ui" {
			return "", errUpdateInstall
		}
		if f.fault != "stale-pid" {
			f.uiPID = "11113333"
		}
	default:
		f.t.Fatal("unexpected action")
	}
	return "", nil
}
func (f *updateFixtureHost) health(_ context.Context, version, provider string) bool {
	if !f.running || provider != f.old.Provider {
		f.t.Fatal("mode mismatch")
	}
	app, err := inspectUpdateApp(f.target.path(updateApp), version, f.old.Firmware)
	if err != nil || app.Provider != provider || app.UnitTime != f.old.UnitTime || app.Selectors != f.old.Selectors {
		return false
	}
	return version == appVersion || f.fault != "health"
}
func (f *updateFixtureHost) stage(files map[string][]byte) *stagedUpdate {
	f.t.Helper()
	prior := files["ui/Updates.qml"]
	files["ui/Updates.qml"] = append([]byte("// synthetic next version\n"), prior...)
	r, download := updateSource(updateTar(f.t, files, ""))
	files["ui/Updates.qml"] = prior
	s, err := f.target.prepare(context.Background(), r, download)
	updateMust(f.t, err)
	return s
}

func testUpdateTransition(t *testing.T, arch string, files map[string][]byte, fault string) {
	t.Helper()
	ctx := context.Background()
	f := newUpdateFixture(t, arch, files)
	s := f.stage(files)
	f.fault = fault
	if !s.record("rolled-back") || s.install(ctx, "demo") == nil {
		t.Fatal("accepted provider change")
	}
	updateMust(t, s.install(ctx, f.old.Provider))
	s.discard()
	if !s.owned() || f.target.result() != "" || len(f.actions) != 0 || s.install(ctx, f.old.Provider) == nil {
		t.Fatal("invalid handoff")
	}
	err := f.target.job(ctx, f.token)
	result := f.target.result()
	if !f.running || !updateAbsent(s.dir()) {
		t.Fatal("could not complete update job")
	}
	if fault == "" {
		if err != nil || result != "installed" || len(f.actions) != 3 {
			t.Fatalf("install failed: %v, %s, %v", err, result, f.actions)
		}
		prior, err := inspectUpdateApp(f.target.backup(), appVersion, f.old.Firmware)
		updateMust(t, err)
		if prior != f.old {
			t.Fatal("changed backup")
		}
		if f.target.job(ctx, f.token) == nil || len(f.actions) != 3 {
			t.Fatal("replayed update")
		}
		return
	}
	want, steps := "manual", 5
	if fault == "health" {
		want, steps = "rolled-back", 4
	}
	if err == nil || result != want || len(f.actions) != steps || !updateAbsent(f.target.backup()) {
		t.Fatalf("bad rollback: %s %v", result, f.actions)
	}
	prior, err := f.target.tablet()
	updateMust(t, err)
	if prior != f.old {
		t.Fatal("changed original")
	}
}
func TestUpdateExchange(t *testing.T) {
	for _, arch := range []string{"arm64", "armv7"} {
		for _, fault := range []string{"", "health", "ui", "stale-pid"} {
			t.Run(arch+"/"+fault, func(t *testing.T) { testUpdateTransition(t, arch, updateFixture(t), fault) })
		}
	}
}
func TestUpdateGuards(t *testing.T) {
	for _, fault := range []string{"tamper", "mode", "foreign", "version", "link", "hardlink", "mapping", "duplicate-map", "other-map", "wrong-table", "wrong-plugin", "firmware", "managed", "override", "setup", "backup"} {
		t.Run(fault, func(t *testing.T) {
			f := newUpdateFixture(t, "arm64", updateFixture(t))
			s := f.target
			app := s.path(updateApp)
			switch fault {
			case "tamper":
				f.put(updateApp+"/inkbot", []byte("tamper"), 0700)
			case "mode":
				updateMust(t, os.Chmod(app+"/ui", 0777))
			case "foreign":
				f.put(updateApp+"/unexpected", []byte("x"), 0600)
			case "version":
				f.put(updateApp+"/"+updateMarker, []byte(fixtureVersion+" "+f.old.Digest+"\n"), 0600)
			case "link":
				updateMust(t, os.Remove(app+"/mode.env"))
				f.link(updateApp+"/mode.env", "/other")
			case "hardlink":
				updateMust(t, os.Link(app+"/inkbot", s.path("/other")))
			case "mapping":
				f.put("/proc/"+f.uiPID+"/maps", []byte("missing"), 0600)
			case "duplicate-map", "other-map":
				maps := "/proc/" + f.uiPID + "/maps"
				b, err := os.ReadFile(s.path(maps))
				updateMust(t, err)
				extra := b
				if fault == "other-map" {
					extra = []byte("0000-0001 r-xp 00000000 00:00 42 /foreign/xovi.so\n")
				}
				f.put(maps, append(b, extra...), 0600)
			case "wrong-table", "wrong-plugin":
				file := updateQRR + "/hashtab"
				if fault == "wrong-plugin" {
					file = updateXovi + "/extensions.d/qt-resource-rebuilder.so"
				}
				updateMust(t, os.Rename(s.path(file), s.path(file+".unexpected")))
				if _, err := s.tablet(); err == nil {
					t.Fatal("eligible for automatic checks")
				}
			case "firmware":
				f.put("/etc/os-release", []byte("IMG_VERSION=3.29.1.2"), 0644)
			case "managed":
				f.link(updateHome+"/.vellum/share/inkbot", updateApp)
			case "backup":
				updateMust(t, os.Mkdir(s.backup(), 0700))
			default:
				f.fault = fault
			}
			if _, err := s.preflight(context.Background(), false); err == nil {
				t.Fatal("unsafe install accepted")
			}
		})
	}
}

func TestUpdateApproval(t *testing.T) {
	for _, fault := range []string{"dispatch", "cancel", "archive", "candidate", "late", "pin", "backup", "mounted", "moved"} {
		t.Run(fault, func(t *testing.T) {
			files := updateFixture(t)
			f := newUpdateFixture(t, "arm64", files)
			s := f.stage(files)
			ctx := context.Background()
			if fault == "cancel" {
				s.discard()
				if s.install(ctx, f.old.Provider) == nil || !updateAbsent(s.dir()) {
					t.Fatal("stale stage")
				}
				return
			}
			f.fault = fault
			err := s.install(ctx, f.old.Provider)
			if fault == "dispatch" {
				if err == nil {
					t.Fatal("ambiguous handoff")
				}
				s.discard()
			} else {
				updateMust(t, err)
			}
			switch fault {
			case "archive":
				updateMust(t, os.WriteFile(s.dir()+"/archive", []byte("tampered"), 0600))
			case "candidate":
				app := s.dir() + "/candidate"
				updateMust(t, os.WriteFile(app+"/ui/Updates.qml", []byte("tampered"), 0600))
				updateMust(t, os.WriteFile(app+"/"+updateMarker, []byte(s.plan.Version+" "+payloadDigest(app, f.old.Firmware)+"\n"), 0600))
			case "mounted":
				f.put("/proc/self/mountinfo", []byte("1 2 3 4 /home/root/.inkbot-update-"+s.id+"/candidate/ui rw - tmpfs tmpfs rw\n"), 0600)
			case "moved":
				replaced := s.dir() + ".old"
				updateMust(t, os.Rename(s.dir(), replaced))
				updateMust(t, os.Mkdir(s.dir(), 0700))
				for _, name := range []string{"archive", "approval", "candidate"} {
					updateMust(t, os.Rename(replaced+"/"+name, s.dir()+"/"+name))
				}
			case "late":
				f.fault = "override"
			case "pin":
				f.token = s.id + ":" + fmt.Sprintf("%x", sha256.Sum256(nil))
			case "backup":
				updateMust(t, os.Mkdir(s.backup(), 0700))
			}
			if f.target.job(ctx, f.token) == nil || len(f.actions) != 0 {
				t.Fatal("unapproved replacement")
			}
			if fault == "late" || fault == "backup" || fault == "dispatch" {
				if !updateAbsent(s.dir()) {
					t.Fatal("orphaned verified stage")
				}
			} else if updateAbsent(s.dir() + "/archive") {
				t.Fatal("unexpected cleanup of changed stage")
			}
		})
	}
}
func TestUpdateHealthGuard(t *testing.T) {
	// Exercise the production header and response in memory, with no listener.
	server := &bridge{demo: true, session: "private-test-session", updates: &updateManager{}}
	r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
	r.Header.Set("X-InkBot-Updates", "1")
	w := httptest.NewRecorder()
	server.ServeHTTP(w, r)
	if w.Code != 200 || !validUpdateHealth(w.Body.Bytes(), appVersion, "demo") {
		t.Fatal("expected demo health")
	}
	if validUpdateHealth(w.Body.Bytes(), fixtureVersion, "demo") || validUpdateHealth(w.Body.Bytes(), appVersion, "chatgpt") {
		t.Fatal("wrong version or provider accepted")
	}
	live := `{"ok":true,"updates":true,"version":"` + fixtureVersion + `","demo":false,"provider":"custom","streaming":true}`
	if !validUpdateHealth([]byte(live), fixtureVersion, "custom") {
		t.Fatal("expected custom health")
	}
	for _, bad := range []string{strings.Replace(live, "false", "true", 1), strings.ReplaceAll(live, "true", "false"), strings.Replace(live, "custom", "openai", 1), strings.Replace(live, "updates", "unexpected", 1), live + "{}", live + strings.Repeat(" ", 4096)} {
		if validUpdateHealth([]byte(bad), fixtureVersion, "custom") {
			t.Fatal("unsafe health")
		}
	}
}

func TestUpdateCleanupProtection(t *testing.T) {
	for _, fault := range []string{"mounted", "moved", "extra", "candidate"} {
		t.Run(fault, func(t *testing.T) {
			files := updateFixture(t)
			f := newUpdateFixture(t, "arm64", files)
			s := f.stage(files)
			switch fault {
			case "mounted":
				f.put("/proc/self/mountinfo", []byte("1 2 3 4 /home/root/.inkbot-update-"+s.id+"/candidate rw - tmpfs tmpfs rw\n"), 0600)
			case "moved":
				moved := s.dir() + "-other"
				updateMust(t, os.Rename(s.dir(), moved))
				updateMust(t, os.Mkdir(s.dir(), 0700))
				for _, name := range []string{"archive", "candidate"} {
					updateMust(t, os.Rename(moved+"/"+name, s.dir()+"/"+name))
				}
			case "extra":
				updateMust(t, os.WriteFile(s.dir()+"/unrelated", []byte("present"), 0600))
			case "candidate":
				updateMust(t, os.WriteFile(s.dir()+"/candidate/ui/Updates.qml", []byte("unknown"), 0600))
			}
			s.discard()
			if updateAbsent(s.dir()+"/archive") || updateAbsent(s.dir()+"/candidate/inkbot") {
				t.Fatal("removed untrusted stage files")
			}
		})
	}
}

func TestUpdateNoDownloadOnConflict(t *testing.T) {
	files := updateFixture(t)
	f := newUpdateFixture(t, "arm64", files)
	f.fault = "setup"
	r, _ := updateSource([]byte("never downloaded"))
	_, err := f.target.prepare(context.Background(), r, func(context.Context, releaseInfo, io.Writer) error { t.Fatal("download during setup"); return nil })
	if err == nil {
		t.Fatal("setup overlap")
	}
}
