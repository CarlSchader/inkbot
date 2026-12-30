package main

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"syscall"
	"time"
)

const (
	updateHome        = "/home/root"
	updateApp         = updateHome + "/inkbot"
	updateUnit        = "/run/systemd/system/inkbot.service"
	updateXovi        = updateHome + "/xovi"
	updateQRR         = updateXovi + "/exthome/qt-resource-rebuilder"
	updateDrop        = "/etc/systemd/system/xochitl.service.d"
	updateMarker      = ".inkbot-install"
	updateServiceHash = "cd2a3b10c75c338b255b90c1f3d2989f26843991c8e3dcc9587d7481bd83e7b3"
	updatePatchHash   = "b0b2a4fdae288f2d3c4a2714c591160811506b4369d054cef01b82918e14fbba"
)

var (
	errUpdateInstall = errors.New("InkBot could not verify a supported standalone installation")
	firmwareVersion  = regexp.MustCompile(`^3\.(2[4-9]|30)\.[0-9]+\.[0-9]+$`)
	// Match installer/build.sh, including the LF after each lowercase digest.
	updateFiles = []string{"inkbot", "inkbot-pdf", "inkbot.sh", "inkbot.service", "LICENSE", "inkbot.qmd",
		"ui/ChatOverlay.qml", "ui/DocumentAccess.qml", "ui/InkPad.qml", "ui/KeyButton.qml", "ui/PageContext.qml",
		"ui/RmShot.qml", "ui/TextKeyboard.qml", "ui/Transcript.qml", "ui/Updates.qml"}
	updateFlags = []struct{ name, flags string }{
		{"demo", "-demo"}, {"chatgpt", "-chatgpt"}, {"openai", "-provider openai"},
		{"openrouter", "-provider openrouter"}, {"custom", "-provider custom"},
	}
)

// All paths and commands are fixed in the production constructor. Tests use a
// disposable root with fake services; no command or HTTP flag can set either.
type updateTarget struct {
	root, arch string
	system     updateSystem
}

func (t updateTarget) path(path string) string { return filepath.Join(t.root, path) }
func (t updateTarget) backup() string          { return t.path(updateHome + "/.inkbot-previous-" + appVersion) }
func (t updateTarget) link(path, target string) bool {
	got, err := os.Readlink(t.path(path))
	return err == nil && got == target
}
func updateAbsent(path string) bool            { _, err := os.Lstat(path); return os.IsNotExist(err) }
func updateDir(path string, private bool) bool { return checkProfileDir(path, false, private) == nil }

// Only descend through checked directories. Reject FIFOs, hard links, owners
// other than the effective user and unexpected modes before reading any bytes.
func updateOpen(path string, mode os.FileMode, limit int64) (*os.File, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK|syscall.O_NOCTTY, 0)
	if err != nil {
		return nil, errUpdateInstall
	}
	info, err := f.Stat()
	if err == nil && info.Mode().IsRegular() && info.Size() > 0 && info.Size() <= limit {
		st := info.Sys().(*syscall.Stat_t)
		if st.Uid == uint32(os.Geteuid()) && st.Nlink == 1 && info.Mode()&0022 == 0 &&
			info.Mode() == info.Mode().Perm() && (mode == 0 || info.Mode() == mode) {
			return f, nil
		}
	}
	f.Close()
	return nil, errUpdateInstall
}

func updateRead(path string, mode os.FileMode, limit int64) []byte {
	f, err := updateOpen(path, mode, limit)
	if err != nil {
		return nil
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || int64(len(b)) > limit {
		return nil
	}
	return b
}
func updateHash(path string, mode os.FileMode, limit int64) string {
	f, err := updateOpen(path, mode, limit)
	if err != nil {
		return ""
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, limit+1))
	if err != nil || n > limit || n == 0 {
		return ""
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}
func updateCount(path string, n int) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	names, err := f.Readdirnames(n + 1)
	return err == nil && len(names) == n
}

// Check the exact service and patch ABI supported by this updater. The header
// is local to the firmware; only the template body enters the release digest.
func payloadDigest(dir, firmware string) string {
	if !updateDir(dir, true) || !updateDir(dir+"/ui", true) || !updateCount(dir+"/ui", len(updateFiles)-6) {
		return ""
	}
	h := sha256.New()
	for _, name := range updateFiles {
		var sum string
		if name == "inkbot.qmd" {
			patch := updateRead(dir+"/"+name, 0600, 4096)
			body, ok := bytes.CutPrefix(patch, []byte("VERSION \""+firmware+"\"\n"))
			if !ok {
				return ""
			}
			sum = fmt.Sprintf("%x", sha256.Sum256(body))
			if sum != updatePatchHash {
				return ""
			}
		} else {
			mode, limit := updateFileSpec(name)
			sum = updateHash(dir+"/"+name, mode, limit)
			if sum == "" || (name == "inkbot.service" && sum != updateServiceHash) {
				return ""
			}
		}
		fmt.Fprintln(h, sum)
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

// The provider is derived from the selector only. Never open the Claude key
// target, ChatGPT authorization, provider profiles, notebooks or service env.
type updateInventory struct {
	Digest, Firmware, Provider string
	Selectors                  uint8
	UnitTime                   int64
}

func inspectUpdateApp(dir, version, firmware string) (updateInventory, error) {
	digest := payloadDigest(dir, firmware)
	if digest == "" || string(updateRead(dir+"/"+updateMarker, 0600, 128)) != version+" "+digest+"\n" {
		return updateInventory{}, errUpdateInstall
	}
	unit, err := os.Stat(dir + "/inkbot.service")
	if err != nil {
		return updateInventory{}, errUpdateInstall
	}
	state := updateInventory{Digest: digest, Firmware: firmware, UnitTime: unit.ModTime().UnixNano()}
	mode, err := os.Readlink(dir + "/mode.env")
	if err != nil {
		return updateInventory{}, errUpdateInstall
	}
	if mode == updateHome+"/.config/inkbot.env" {
		state.Provider = "anthropic"
	}
	count := 9 // six regular payloads, ui/, marker and mode link
	for i, item := range updateFlags {
		name := item.name + ".env"
		if i > 0 && updateAbsent(dir+"/"+name) {
			continue
		}
		if string(updateRead(dir+"/"+name, 0600, 64)) != "INKBOT_FLAGS="+item.flags+"\n" {
			return updateInventory{}, errUpdateInstall
		}
		state.Selectors |= 1 << i
		count++
		if mode == updateApp+"/"+name {
			state.Provider = item.name
		}
	}
	if state.Provider == "" || !updateCount(dir, count) {
		return updateInventory{}, errUpdateInstall
	}
	return state, nil
}

func (t updateTarget) tabletFirmware() string {
	machine, err := os.ReadFile(t.path("/sys/devices/soc0/machine"))
	if err != nil {
		return ""
	}
	model := strings.TrimSpace(string(machine))
	if !(t.arch == "armv7" && (strings.Contains(model, "reMarkable 1.0") || strings.Contains(model, "reMarkable 2.0")) ||
		t.arch == "arm64" && (strings.Contains(model, "Ferrari") || strings.Contains(model, "Chiappa") || strings.Contains(model, "Tatsu"))) {
		return ""
	}
	release, err := os.ReadFile(t.path("/etc/os-release"))
	if err != nil {
		return ""
	}
	var fw string
	for _, line := range strings.Split(string(release), "\n") {
		if value, found := strings.CutPrefix(line, "IMG_VERSION="); found {
			fw = strings.Trim(value, "\"")
		}
	}
	if !firmwareVersion.MatchString(fw) {
		return ""
	}
	return fw
}

func (t updateTarget) tablet() (updateInventory, error) {
	fw := t.tabletFirmware()
	if fw == "" {
		return updateInventory{}, errUpdateInstall
	}
	for _, path := range []string{updateHome, updateXovi, updateXovi + "/extensions.d", updateXovi + "/exthome", updateQRR, "/run/systemd/system"} {
		if !updateDir(t.path(path), false) {
			return updateInventory{}, errUpdateInstall
		}
	}
	for _, path := range []string{updateHome + "/.vellum/share/inkbot", updateHome + "/.vellum/share/xovi", updateHome + "/rm-agent", updateHome + "/inkcolumn"} {
		if !updateAbsent(t.path(path)) {
			return updateInventory{}, errUpdateInstall
		}
	}
	if !t.link(updateQRR+"/inkbot.qmd", updateApp+"/inkbot.qmd") || !t.link(updateUnit, updateApp+"/inkbot.service") ||
		!updateCount(t.path(updateQRR), 2) || !updateCount(t.path(updateXovi+"/extensions.d"), 1) ||
		!t.updateMountsOK(false) || !t.updateTableOK(fw) ||
		updateHash(t.path(updateXovi+"/xovi.so"), 0, 16<<20) != t.system.loaderHash ||
		updateHash(t.path(updateXovi+"/extensions.d/qt-resource-rebuilder.so"), 0, 16<<20) != t.system.qrrHash {
		return updateInventory{}, errUpdateInstall
	}
	return inspectUpdateApp(t.path(updateApp), appVersion, fw)
}

func localUpdateTarget() (updateTarget, error) {
	if (runtime.GOARCH != "arm" && runtime.GOARCH != "arm64") || os.Geteuid() != 0 || os.Getenv("HOME") != updateHome {
		return updateTarget{}, errUpdateInstall
	}
	exe, err := os.Executable()
	if err != nil || exe != updateApp+"/inkbot" {
		return updateTarget{}, errUpdateInstall
	}
	running, err := os.Stat("/proc/self/exe")
	if err != nil {
		return updateTarget{}, errUpdateInstall
	}
	installed, err := os.Lstat(exe)
	if err != nil || !os.SameFile(running, installed) {
		return updateTarget{}, errUpdateInstall
	}
	arch := "arm64"
	if runtime.GOARCH == "arm" {
		arch = "armv7"
	}
	return updateTarget{"/", arch, tabletUpdateSystem(arch)}, nil
}

// Called only at startup. The bridge can start before the XOVI UI does. Check
// active mappings, service state and collisions later, before any
// package download and again in both halves of the handoff.
func canUpdate() bool {
	t, err := localUpdateTarget()
	if err != nil {
		return false
	}
	_, err = t.tablet()
	return err == nil
}

func (a updateInventory) applySelectors(dir string) error {
	service := dir + "/inkbot.service"
	stamp := time.Unix(0, a.UnitTime)
	if os.Chtimes(service, stamp, stamp) != nil {
		return errUpdateInstall
	}
	mode := updateApp + "/" + a.Provider + ".env"
	if a.Provider == "anthropic" {
		mode = updateHome + "/.config/inkbot.env"
	}
	for i, item := range updateFlags {
		if a.Selectors&(1<<i) != 0 && writeUpdateFile(dir+"/"+item.name+".env", []byte("INKBOT_FLAGS="+item.flags+"\n")) != nil {
			return errUpdateInstall
		}
	}
	return os.Symlink(mode, dir+"/mode.env")
}
