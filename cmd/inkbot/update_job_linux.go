package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"os/signal"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

const updateReceipt = updateHome + "/.config/inkbot-updates"

func knownResult(b []byte) bool {
	switch string(b) {
	case "pending\n", "installed\n", "rolled-back\n", "failed\n", "manual\n":
		return true
	}
	return false
}
func (t updateTarget) receiptDir() bool {
	return updateDir(t.path(updateHome), false) && updateDir(t.path(updateHome+"/.config"), false) && updateDir(t.path(updateReceipt), true)
}
func (t updateTarget) record(value string) bool {
	data := []byte(value + "\n")
	dir := t.path(updateReceipt)
	return knownResult(data) && t.receiptDir() && savePrivateProfile(dir+"/result", data, knownResult) == nil && updateSyncDir(dir)
}
func (t updateTarget) result() string {
	if !t.receiptDir() {
		return ""
	}
	file := t.path(updateReceipt + "/result")
	data := updateRead(file, 0600, 32)
	if !knownResult(data) {
		return ""
	}
	if string(data) == "pending\n" {
		// An interrupted job is never reported as verified. Allow enough time
		// for the transient unit and its bounded rollback before flagging it.
		if st, err := os.Lstat(file); err == nil && time.Since(st.ModTime()) > 4*time.Minute {
			return "manual"
		}
		return ""
	}
	return strings.TrimSuffix(string(data), "\n")
}
func updateResult() string {
	t, err := localUpdateTarget()
	if err != nil {
		return ""
	}
	return t.result()
}
func updateSyncDir(dir string) bool {
	f, err := os.Open(dir)
	if err != nil {
		return false
	}
	defer f.Close()
	return f.Sync() == nil
}

// Repeat authority checks after the potentially long download and again in
// the independent job. Bind the complete prepared payload to the in-memory
// approval; a substituted marker or self-consistent replacement tree fails.
func (s *stagedUpdate) ready(ctx context.Context, job bool) bool {
	if ctx.Err() != nil || !s.owned() || !updateCount(s.dir(), 2) || !newerVersion(s.plan.Version, appVersion) ||
		!updateHex.MatchString(s.plan.Archive) || !s.archiveOK() || !s.candidateOK() {
		return false
	}
	old, err := s.preflight(ctx, job)
	return err == nil && old == s.plan.Original
}

// systemd-run returns when the trusted *current* executable is running. It
// must not wait for the unit to exit: that unit will stop this very bridge.
// A dispatched job cannot act until the parent atomically grants permission.
// Thus even a dispatch timeout followed by a late start cannot install.
func (s *stagedUpdate) install(ctx context.Context, provider string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.claimed || provider != s.plan.Original.Provider || !s.ready(ctx, false) {
		return errUpdateInstall
	}
	data, err := json.Marshal(s.plan)
	dir := s.dir()
	if err != nil || writeUpdateFile(dir+"/approval.tmp", data) != nil || !updateSyncDir(dir+"/candidate/ui") || !updateSyncDir(dir+"/candidate") || !updateSyncDir(dir) || !s.record("pending") {
		return errUpdateInstall
	}
	pin := fmt.Sprintf("%s:%x", s.id, sha256.Sum256(data))
	_, err = s.system.command(ctx, updateRun, "--quiet", "--collect", "--unit="+updateJobUnit, "--property=Type=exec",
		"--property=RuntimeMaxSec=160", "--property=TimeoutStopSec=45", "--property=KillMode=control-group",
		"--property=StandardOutput=null", "--property=StandardError=null", "--property=LimitCORE=0",
		"--setenv=HOME="+updateHome, "--setenv=INKBOT_UPDATE="+pin, updateApp+"/inkbot", "update-job")
	if err != nil || ctx.Err() != nil || !s.owned() || updateRename(dir+"/approval.tmp", dir+"/approval", renameNew) != nil {
		s.record("failed")
		return errUpdateInstall
	}
	s.claimed = true
	return nil
}

var updateID = regexp.MustCompile(`^[0-9a-f]{32}$`)

func runUpdateJob() error {
	t, err := localUpdateTarget()
	if err != nil {
		return errUpdateInstall
	}
	stop, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	ctx, limit := context.WithTimeout(stop, 105*time.Second)
	defer limit()
	return t.job(ctx, os.Getenv("INKBOT_UPDATE"))
}

func (t updateTarget) job(ctx context.Context, token string) error {
	id, pin, ok := strings.Cut(token, ":")
	if !ok || !updateID.MatchString(id) || !updateHex.MatchString(pin) || t.property(ctx, updateJobUnit, "MainPID") != strconv.Itoa(os.Getpid()) {
		return errUpdateInstall
	}
	s := stagedUpdate{updateTarget: t, id: id}
	s.owner, _ = os.Lstat(s.dir())
	file := s.dir() + "/approval"
	for i := 0; i < 80 && updateAbsent(file); i++ {
		if !s.owned() || !t.system.pause(ctx, 200*time.Millisecond) {
			return errUpdateInstall
		}
	}
	if !s.owned() {
		return errUpdateInstall
	}
	data := updateRead(file, 0600, 2048)
	if data == nil || fmt.Sprintf("%x", sha256.Sum256(data)) != pin || json.Unmarshal(data, &s.plan) != nil || s.plan.Inode == 0 || !s.owned() || os.Remove(file) != nil {
		return errUpdateInstall
	}
	s.sealed = true
	defer s.discard()
	canonical, err := json.Marshal(s.plan)
	if err != nil || !bytes.Equal(data, canonical) || !s.ready(ctx, true) {
		t.record("failed")
		return errUpdateInstall
	}
	result := s.replace(ctx)
	if !t.record(result) || result != "installed" {
		return errUpdateInstall
	}
	return nil
}

func (t updateTarget) action(ctx context.Context, action, unit string) bool {
	_, err := t.system.command(ctx, updateCtl, action, unit)
	return err == nil
}
func (t updateTarget) stableBridge(ctx context.Context, version, provider string) bool {
	for i := 0; i < 10 && ctx.Err() == nil; i++ {
		pid := t.servicePID(ctx, bridgeUnit)
		if pid != "" && t.system.health(ctx, version, provider) {
			return t.system.pause(ctx, 2*time.Second) && pid == t.servicePID(ctx, bridgeUnit) && t.system.health(ctx, version, provider)
		}
		if !t.system.pause(ctx, time.Second) {
			break
		}
	}
	return false
}
func (s *stagedUpdate) verifyUI(ctx context.Context, previous string) bool {
	for i := 0; i < 12 && ctx.Err() == nil; i++ {
		pid := s.servicePID(ctx, notebookUnit)
		if pid != "" && pid != previous && s.checkRuntime(pid, s.plan.Original.Firmware) {
			return s.system.pause(ctx, 8*time.Second) && pid == s.servicePID(ctx, notebookUnit) &&
				s.checkRuntime(pid, s.plan.Original.Firmware) && s.stableBridge(ctx, s.plan.Version, s.plan.Original.Provider)
		}
		if !s.system.pause(ctx, time.Second) {
			break
		}
	}
	return false
}

// Reserve a new backup name, then exchange both trees in a single syscall.
// The old service and QMD links always resolve to a complete installation.
// All rollback work has a separate deadline, even after cancellation.
func (s *stagedUpdate) replace(ctx context.Context) string {
	app, backup, candidate := s.path(updateApp), s.backup(), s.dir()+"/candidate"
	old := s.plan.Original
	ui := s.servicePID(ctx, notebookUnit)
	if ui == "" || ctx.Err() != nil || updateRename(candidate, backup, renameNew) != nil {
		return "failed"
	}
	swapped, restarted := false, false
	if s.action(ctx, "stop", bridgeUnit) && ctx.Err() == nil && updateRename(app, backup, renameExchange) == nil {
		swapped = true
		want := old
		want.Digest = s.plan.Candidate
		got, err := inspectUpdateApp(app, s.plan.Version, old.Firmware)
		if err == nil && got == want && updateSyncDir(s.path(updateHome)) && s.action(ctx, "start", bridgeUnit) && s.stableBridge(ctx, s.plan.Version, old.Provider) &&
			ui == s.servicePID(ctx, notebookUnit) && s.checkRuntime(ui, old.Firmware) {
			restarted = true
			if s.action(ctx, "restart", notebookUnit) && s.verifyUI(ctx, ui) {
				return "installed"
			}
		}
	}
	recovery, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	if swapped {
		original, err := inspectUpdateApp(backup, appVersion, old.Firmware)
		if err != nil || original != old || !s.action(recovery, "stop", bridgeUnit) || updateRename(app, backup, renameExchange) != nil {
			return "manual"
		}
	}
	removed := updateRename(backup, candidate, renameNew) == nil && updateSyncDir(s.path(updateHome))
	if !s.action(recovery, "start", bridgeUnit) || !s.stableBridge(recovery, appVersion, old.Provider) || !removed || restarted {
		// The GUI may still be displaying the failed version. Never force a
		// second restart: let the user review and return to stock manually.
		return "manual"
	}
	if swapped {
		return "rolled-back"
	}
	return "failed"
}

// Go's frozen syscall package lacks SYS_RENAMEAT2 on arm and amd64. Use
// Linux UAPI numbers only for tablet targets and the native Linux test host.
// No two-rename or overwrite fallback when the kernel/filesystem refuses.
const (
	renameNew      = 1
	renameExchange = 2
)

func updateRename(old, new string, flags uintptr) error {
	var nr uintptr
	switch runtime.GOARCH {
	case "arm64":
		nr = 276
	case "arm":
		nr = 382
	case "amd64":
		nr = 316
	default:
		return errUpdateInstall
	}
	a, err := syscall.BytePtrFromString(old)
	if err != nil {
		return err
	}
	b, err := syscall.BytePtrFromString(new)
	if err != nil {
		return err
	}
	const cwd = ^uintptr(99) // AT_FDCWD (-100)
	_, _, e := syscall.Syscall6(nr, cwd, uintptr(unsafe.Pointer(a)), cwd, uintptr(unsafe.Pointer(b)), flags, 0)
	if e != 0 {
		return e
	}
	return nil
}
