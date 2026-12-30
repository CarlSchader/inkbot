package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"syscall"
)

const vellumApp = updateHome + "/.vellum/share/inkbot"

// This guard allows only the tablet service's selector to change. It never
// enrolls an installation or grants self-update privileges to Vellum.
type connectionInstall struct {
	updateTarget
	base    string // physical directory, not an alias supplied by a client
	syncDir func(string) bool
}

func localConnectionInstall() (connectionInstall, bool) {
	if !historyTablet() {
		return connectionInstall{}, false
	}
	exe, err := os.Executable()
	if err != nil || exe != updateApp+"/inkbot" && exe != vellumApp+"/inkbot" {
		return connectionInstall{}, false
	}
	running, err := os.Stat("/proc/self/exe")
	installed, lookup := os.Lstat(exe)
	if err != nil || lookup != nil || !os.SameFile(running, installed) {
		return connectionInstall{}, false
	}
	arch := "arm64"
	if runtime.GOARCH == "arm" {
		arch = "armv7"
	}
	return connectionInstall{updateTarget{"/", arch, tabletUpdateSystem(arch)}, filepath.Dir(exe), updateSyncDir}, true
}

func (t connectionInstall) selector(provider string) (string, string) {
	if provider == "anthropic" {
		return updateHome + "/.config/inkbot.env", ""
	}
	for _, f := range updateFlags {
		if provider == f.name {
			return t.base + "/" + f.name + ".env", "INKBOT_FLAGS=" + f.flags + "\n"
		}
	}
	return "", ""
}

func (t connectionInstall) flagsOK(target, flags string) bool {
	// Claude's private settings are validated separately. Never open that
	// environment file as a generic selector or copy it to an app directory.
	if flags == "" {
		return target == updateHome+"/.config/inkbot.env"
	}
	mode := os.FileMode(0600)
	if t.base == vellumApp && target == vellumApp+"/demo.env" {
		mode = 0644
	}
	return string(updateRead(t.path(target), mode, 64)) == flags
}

func (t connectionInstall) mode(provider string) os.FileInfo {
	target, flags := t.selector(provider)
	path := t.base + "/mode.env"
	st, err := os.Lstat(t.path(path))
	if err != nil || st.Mode()&os.ModeSymlink == 0 || !t.link(path, target) || !t.flagsOK(target, flags) {
		return nil
	}
	owner := st.Sys().(*syscall.Stat_t)
	if owner.Uid != uint32(os.Geteuid()) || owner.Nlink != 1 {
		return nil
	}
	return st
}

// Static capability check: Vellum may still be pinning the QMD and systemd
// may still be activating the service. No systemctl calls on boot or health.
func (t connectionInstall) layout(provider string) os.FileInfo {
	for _, dir := range []string{updateHome, "/run/systemd/system"} {
		if !updateDir(t.path(dir), false) {
			return nil
		}
	}
	serviceMode := os.FileMode(0600)
	switch t.base {
	case updateApp:
		if !updateDir(t.path(updateApp), true) || !updateAbsent(t.path(vellumApp)) {
			return nil
		}
	case vellumApp:
		for _, dir := range []string{updateHome + "/.vellum", updateHome + "/.vellum/share", vellumApp} {
			if !updateDir(t.path(dir), false) {
				return nil
			}
		}
		if !t.link(updateApp, vellumApp) || !updateAbsent(t.path(vellumApp+"/"+updateMarker)) {
			return nil
		}
		serviceMode = 0644
	default:
		return nil
	}
	exeMode := os.FileMode(0700)
	if t.base == vellumApp {
		exeMode = 0755
	}
	exe, err := updateOpen(t.path(t.base+"/inkbot"), exeMode, 20<<20)
	if err != nil {
		return nil
	}
	exe.Close()
	if !t.link(updateUnit, t.base+"/inkbot.service") || updateHash(t.path(t.base+"/inkbot.service"), serviceMode, 4096) != updateServiceHash {
		return nil
	}
	return t.mode(provider)
}

// Require the real installation and active unit on explicit review and
// again before switching. Never execute a helper or restart the notebook UI.
func (t connectionInstall) verify(ctx context.Context, provider string) os.FileInfo {
	mode := t.layout(provider)
	if mode == nil {
		return nil
	}
	for _, dir := range []string{updateXovi, updateXovi + "/exthome", updateQRR} {
		if !updateDir(t.path(dir), false) {
			return nil
		}
	}
	firmware := t.tabletFirmware()
	qmd := t.base + "/inkbot.qmd"
	patch, ok := bytes.CutPrefix(updateRead(t.path(qmd), 0600, 4096), []byte("VERSION \""+firmware+"\"\n"))
	if firmware == "" || !ok || fmt.Sprintf("%x", sha256.Sum256(patch)) != updatePatchHash || !t.link(updateQRR+"/inkbot.qmd", qmd) ||
		t.servicePIDAt(ctx, bridgeUnit, t.base+"/inkbot") != strconv.Itoa(os.Getpid()) ||
		t.property(ctx, updateJobUnit, "LoadState") != "not-found" || t.property(ctx, "inkbot-setup.service", "LoadState") != "not-found" {
		return nil
	}
	return mode
}

type selectorOutcome int

const (
	selectorUnchanged selectorOutcome = iota
	selectorCommitted
	selectorUncertain
)

// Stage outside the strictly inventoried app. Only constant non-secret flags
// may be created. Never truncate an existing selector or follow its symlinks.
func (t connectionInstall) switchMode(before os.FileInfo, from, to string, ready, matches func() bool) (result selectorOutcome) {
	target, flags := t.selector(to)
	if target == "" || before == nil {
		return selectorUnchanged
	}
	base := t.path(t.base)
	tmp, err := os.MkdirTemp(filepath.Dir(base), ".inkbot-mode-")
	if err != nil {
		return selectorUnchanged
	}
	defer os.Remove(tmp)
	stage := tmp + "/mode.env"
	if os.Symlink(target, stage) != nil {
		return selectorUnchanged
	}
	proposed, err := os.Lstat(stage)
	if err != nil {
		return selectorUnchanged
	}
	// Never unlink a competing file if a race prevented a safe rollback.
	defer func() {
		st, err := os.Lstat(stage)
		if err == nil && (os.SameFile(proposed, st) || result == selectorCommitted && os.SameFile(before, st)) {
			os.Remove(stage)
		}
	}()
	if flags != "" && to != "demo" && updateAbsent(t.path(target)) {
		defer os.Remove(tmp + "/flags")
		if writeUpdateFile(tmp+"/flags", []byte(flags)) != nil {
			return selectorUnchanged
		}
		generated, err := os.Lstat(tmp + "/flags")
		if err != nil || updateRename(tmp+"/flags", t.path(target), renameNew) != nil {
			return selectorUnchanged
		}
		defer func() {
			st, err := os.Lstat(t.path(target))
			if result == selectorUnchanged && err == nil && os.SameFile(generated, st) && !t.link(t.base+"/mode.env", target) {
				os.Remove(t.path(target))
			}
		}()
	}
	if !t.syncDir(base) || !ready() || !t.flagsOK(target, flags) || !os.SameFile(before, t.mode(from)) {
		return selectorUnchanged
	}
	// Exchange requires the original mode to still exist. A competing setup
	// or deletion must never be repaired by a blind rename over its result.
	mode := base + "/mode.env"
	if updateRename(stage, mode, renameExchange) != nil {
		return selectorUnchanged
	}
	old, err := os.Lstat(stage)
	// Recheck the target after sync, not the request deadline: a lost
	// acknowledgement alone must never reverse a valid durable selection.
	if err == nil && os.SameFile(old, before) && t.syncDir(base) && matches() && os.SameFile(proposed, t.mode(to)) {
		return selectorCommitted
	}
	// Reverse only our own change. If a competing writer took over or the
	// restored selector is not durable, neither connection may accept work.
	if st, err := os.Lstat(mode); err == nil && os.SameFile(proposed, st) &&
		updateRename(stage, mode, renameExchange) == nil && t.syncDir(base) && os.SameFile(before, t.mode(from)) {
		return selectorUnchanged
	}
	return selectorUncertain
}
