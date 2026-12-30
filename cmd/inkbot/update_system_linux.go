package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	updateCtl     = "/usr/bin/systemctl"
	updateRun     = "/usr/bin/systemd-run"
	updateJobUnit = "inkbot-update.service"
	bridgeUnit    = "inkbot.service"
	notebookUnit  = "xochitl.service"
)

type updateSystem struct {
	command             func(context.Context, string, ...string) (string, error)
	health              func(context.Context, string, string) bool
	pause               func(context.Context, time.Duration) bool
	loaderHash, qrrHash string
}

func tabletUpdateSystem(arch string) updateSystem {
	s := updateSystem{command: runUpdateCommand, health: checkUpdateHealth, pause: func(ctx context.Context, d time.Duration) bool {
		select {
		case <-ctx.Done():
			return false
		case <-time.After(d):
			return true
		}
	}}
	// Active libraries from the two official v19-23052026 archives. No XOVI
	// script, install hook or candidate executable runs as part of preflight.
	s.loaderHash = "d4df820c25c634c511de11067279d8310fa4f656dc52bd4540db6beac4ffd446"
	s.qrrHash = "6726f561557406f36347e43fc2b44a88deef4fb273d2ece88f48f427dad8800f"
	if arch == "armv7" {
		s.loaderHash = "2878d88da2dcb37dcf5533fa78aeeb5cc933eb8c7e5b9041213a4e135a7fff14"
		s.qrrHash = "d96530ecd74bbe15ed1efc686c125db24578379fc0e0706ec70d4c53a856e0aa"
	}
	return s
}

// No shell and no inherited provider keys, proxy variables or credentials.
func runUpdateCommand(ctx context.Context, path string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.WaitDelay = time.Second
	cmd.Env = []string{"PATH=/usr/sbin:/usr/bin:/sbin:/bin", "HOME=" + updateHome, "LC_ALL=C"}
	cmd.Stderr = io.Discard
	b, err := cmd.Output()
	if err != nil {
		return "", errUpdateInstall
	}
	return strings.TrimSuffix(string(b), "\n"), nil
}

func checkUpdateHealth(ctx context.Context, version, provider string) bool {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", "http://"+listenAddr+"/health", nil)
	if err != nil {
		return false
	}
	req.Header.Set("X-InkBot-Updates", "1")
	client := &http.Client{Transport: &http.Transport{DisableKeepAlives: true, DisableCompression: true, MaxResponseHeaderBytes: 4096}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	r, err := client.Do(req)
	if err != nil {
		return false
	}
	defer r.Body.Close()
	data, err := io.ReadAll(io.LimitReader(r.Body, 4097))
	return err == nil && r.StatusCode == 200 && validUpdateHealth(data, version, provider)
}

func validUpdateHealth(data []byte, version, provider string) bool {
	var info struct {
		OK, Updates       bool
		Demo              *bool
		Version, Provider string
	}
	return len(data) <= 4096 && json.Unmarshal(data, &info) == nil && info.OK && info.Updates &&
		info.Demo != nil && *info.Demo == (provider == "demo") && info.Provider == provider && info.Version == version
}

func (t updateTarget) property(ctx context.Context, unit, field string) string {
	value, err := t.system.command(ctx, updateCtl, "show", unit, "--property="+field, "--value")
	if err != nil {
		return ""
	}
	return value
}

func (t updateTarget) servicePID(ctx context.Context, unit string) string {
	return t.servicePIDAt(ctx, unit, updateApp+"/inkbot")
}

func (t updateTarget) servicePIDAt(ctx context.Context, unit, exe string) string {
	out, err := t.system.command(ctx, updateCtl, "show", unit, "--all", "--property=ActiveState,MainPID,NRestarts,NeedDaemonReload,FragmentPath,DropInPaths")
	if err != nil {
		return ""
	}
	p := make(map[string]string)
	for _, line := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(line, "=")
		if _, found := p[k]; !ok || found {
			return ""
		}
		p[k] = v
	}
	pid := p["MainPID"]
	n, err := strconv.Atoi(pid)
	paths, found := p["DropInPaths"]
	if err != nil || n <= 1 || strconv.Itoa(n) != pid || !found || p["ActiveState"] != "active" || p["NRestarts"] != "0" || p["NeedDaemonReload"] != "no" {
		return ""
	}
	if unit == bridgeUnit {
		if p["FragmentPath"] != updateUnit || paths != "" {
			return ""
		}
	} else {
		if p["FragmentPath"] != "/usr/lib/systemd/system/xochitl.service" && p["FragmentPath"] != "/lib/systemd/system/xochitl.service" {
			return ""
		}
		paths = strings.TrimSuffix(paths, " /usr/lib/systemd/system/xochitl.service.d/xochitl-service-override.conf")
		if paths != updateDrop+"/00-xovi.conf "+updateDrop+"/qt-resource-rebuilder.conf" {
			return ""
		}
		exe = "/usr/bin/xochitl"
	}
	if !t.link("/proc/"+pid+"/exe", exe) {
		return ""
	}
	return pid
}

func (t updateTarget) checkRuntime(uiPID, fw string) bool {
	if uiPID == "" || !updateDir(t.path(updateDrop), false) || !updateCount(t.path(updateDrop), 4) ||
		!t.link(updateDrop+"/extensions.d", updateXovi+"/extensions.d") || !t.link(updateDrop+"/exthome", updateXovi+"/exthome") ||
		updateHash(t.path(updateDrop+"/00-xovi.conf"), 0, 512) != "709b65cd44766e98763e00577bfbe7d8f36f55c0f34894bfdbf0663d56b12a7a" ||
		updateHash(t.path(updateDrop+"/qt-resource-rebuilder.conf"), 0, 512) != "6036f7776f8775529f94056fafe066ff373f5aa6bca39633bfd4dabfc1552ffd" {
		return false
	}
	return t.updateMountsOK(true) && t.updateTableOK(fw) && t.updateMappings(uiPID)
}

// Never swap, consume or clean a mounted installation, backup, stage or
// nested path. A stock UI does not have the transient drop-in tmpfs yet.
func (t updateTarget) updateMountsOK(active bool) bool {
	mounts, err := os.ReadFile(t.path("/proc/self/mountinfo"))
	if err != nil {
		return false
	}
	mounted := false
	for _, line := range strings.Split(string(mounts), "\n") {
		f := strings.Fields(line)
		if len(f) < 5 {
			continue
		}
		if active && f[4] == updateDrop {
			if mounted || !strings.Contains(line, " - tmpfs ") {
				return false
			}
			mounted = true
		}
		if f[4] == updateApp || strings.HasPrefix(f[4], updateApp+"/") || strings.HasPrefix(f[4], updateHome+"/.inkbot-update-") || strings.HasPrefix(f[4], updateHome+"/.inkbot-previous-"+appVersion) {
			return false
		}
	}
	return len(mounts) > 0 && (!active || mounted)
}

func (t updateTarget) updateTableOK(fw string) bool {
	table := updateRead(t.path(updateQRR+"/hashtab"), 0, 16<<20)
	key := append(binary.BigEndian.AppendUint32(nil, uint32(len(fw))), fw...)
	return bytes.Contains(table[:min(128, len(table))], key) && bytes.Contains(table, []byte("/qml/device/view/documentview/DocumentView.qml"))
}

func updateDevice(st *syscall.Stat_t) string {
	d := uint64(st.Dev)
	major := (d>>8)&0xfff | (d>>32)&0xfffff000
	minor := d&0xff | (d>>12)&0xffffff00
	return fmt.Sprintf("%02x:%02x", major, minor)
}

func (t updateTarget) updateMappings(uiPID string) bool {
	plugins := map[string]string{updateXovi + "/xovi.so": t.system.loaderHash, updateXovi + "/extensions.d/qt-resource-rebuilder.so": t.system.qrrHash}
	maps, err := os.ReadFile(t.path("/proc/" + uiPID + "/maps"))
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(maps), "\n") {
		if !strings.Contains(line, "/xovi.so") && !strings.Contains(line, "/qt-resource-rebuilder.so") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) != 6 {
			return false
		}
		if !strings.Contains(fields[1], "x") {
			continue
		}
		name := fields[5]
		pin, known := plugins[name]
		if !known || updateHash(t.path(name), 0, 16<<20) != pin {
			return false
		}
		info, err := os.Lstat(t.path(name))
		if err != nil || fields[3] != updateDevice(info.Sys().(*syscall.Stat_t)) || fields[4] != strconv.FormatUint(uint64(info.Sys().(*syscall.Stat_t).Ino), 10) {
			return false
		}
		delete(plugins, name)
	}
	return len(plugins) == 0
}

func (t updateTarget) preflight(ctx context.Context, job bool) (updateInventory, error) {
	old, err := t.tablet()
	if err != nil || !updateAbsent(t.backup()) || t.property(ctx, "inkbot-setup.service", "LoadState") != "not-found" {
		return updateInventory{}, errUpdateInstall
	}
	bridge := t.servicePID(ctx, bridgeUnit)
	if bridge == "" {
		return updateInventory{}, errUpdateInstall
	}
	if job {
		if t.property(ctx, updateJobUnit, "MainPID") != strconv.Itoa(os.Getpid()) {
			return updateInventory{}, errUpdateInstall
		}
	} else if bridge != strconv.Itoa(os.Getpid()) || t.property(ctx, updateJobUnit, "LoadState") != "not-found" {
		return updateInventory{}, errUpdateInstall
	}
	if !t.checkRuntime(t.servicePID(ctx, notebookUnit), old.Firmware) {
		return updateInventory{}, errUpdateInstall
	}
	return old, nil
}
