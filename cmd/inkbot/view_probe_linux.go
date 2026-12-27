package main

import (
	"bufio"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
)

// Only the tested Paper Pro firmware and matching, actually mapped plugins.
// An older rm-shot may silently ignore the crop and write a full screenshot.
const extensions = "/home/root/xovi/extensions.d/"

var viewPluginHashes = map[string]string{
	// rmitchellscott/rm-shot v1.2.0 (upstream and Vellum filenames).
	"rm-shot.so":         "1526fb4a0582c26801afc2861eeafd651286ef0f23bbdb372700dd025f66f786",
	"rm-shot-aarch64.so": "1526fb4a0582c26801afc2861eeafd651286ef0f23bbdb372700dd025f66f786",
	// asivery/rm-xovi-extensions v19-23052026.
	"framebuffer-spy.so":     "0a999dffbcb4026b59d6626a15360ef9388747448fdeeb97e4dab155425e3e1e",
	"xovi-message-broker.so": "61c0c7b0d4e2c7623147a87c63d6a4aaec868019e67fb0e1bdb1fcb215f6e155",
}

func newViewServer() *viewServer {
	if runtime.GOARCH != "arm64" || os.Geteuid() != 0 {
		return nil
	}
	machine, _ := os.ReadFile("/sys/devices/soc0/machine")
	release, _ := os.ReadFile("/etc/os-release")
	if !verifiedTablet(string(machine), string(release)) || !privateRun() {
		return nil
	}
	return &viewServer{base: "/run", probe: activePlugins, ttl: viewTTL}
}

func verifiedTablet(machine, release string) bool {
	if strings.TrimSpace(machine) != "reMarkable Ferrari" {
		return false
	}
	fields := make(map[string]string)
	for _, line := range strings.Split(release, "\n") {
		if key, value, ok := strings.Cut(line, "="); ok {
			fields[key] = strings.Trim(value, `"`)
		}
	}
	return fields["ID"] == "codex" && fields["IMG_VERSION"] == "3.27.1.0"
}

func privateRun() bool {
	const tmpfs = 0x01021994
	info, err := os.Lstat("/run")
	var fs syscall.Statfs_t
	return err == nil && info.IsDir() && info.Sys().(*syscall.Stat_t).Uid == 0 &&
		info.Mode().Perm()&0022 == 0 && syscall.Statfs("/run", &fs) == nil && fs.Type == tmpfs
}

// The bridge may start before XOVI. Recheck on use, don't trust a stale
// startup result or a newer file installed over the running extension.
func activePlugins() string {
	if _, err := os.Lstat(extensions + "rm-shot.so"); err != nil {
		if _, err := os.Lstat(extensions + "rm-shot-aarch64.so"); err != nil {
			return ""
		}
	}
	if !privateRun() {
		return ""
	}
	var proc string
	entries, _ := filepath.Glob("/proc/[0-9]*/exe")
	for _, exe := range entries {
		if target, _ := os.Readlink(exe); target == "/usr/bin/xochitl" {
			if proc != "" {
				return ""
			}
			proc = filepath.Dir(exe)
		}
	}
	if proc == "" {
		return ""
	}
	maps, err := os.Open(proc + "/maps")
	if err != nil {
		return ""
	}
	defer maps.Close()
	if !verifiedPlugins(maps, extensions, viewPluginHashes) {
		return ""
	}
	return proc
}

func verifiedPlugins(maps io.Reader, dir string, pins map[string]string) bool {
	var shot, spy, broker bool
	s := bufio.NewScanner(maps)
	for s.Scan() {
		line := s.Text()
		if !strings.Contains(line, "rm-shot") && !strings.Contains(line, "framebuffer-spy") && !strings.Contains(line, "xovi-message-broker") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) != 6 { // in particular, reject a "(deleted)" mapping
			return false
		}
		if !strings.Contains(fields[1], "x") {
			continue
		}
		name := filepath.Base(fields[5])
		path := filepath.Join(dir, name)
		if fields[5] != path || pins[name] == "" || !samePlugin(path, fields[3], fields[4], pins[name]) {
			return false
		}
		switch name {
		case "rm-shot.so", "rm-shot-aarch64.so":
			if shot {
				return false
			}
			shot = true
		case "framebuffer-spy.so":
			spy = true
		case "xovi-message-broker.so":
			broker = true
		}
	}
	return s.Err() == nil && shot && spy && broker
}

func samePlugin(path, device, inode, digest string) bool {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0022 != 0 || info.Size() > 4<<20 {
		return false
	}
	stat := info.Sys().(*syscall.Stat_t)
	// Linux dev_t packs the high bits of each number separately.
	d := uint64(stat.Dev)
	major := (d>>8)&0xfff | (d>>32)&0xfffff000
	minor := d&0xff | (d>>12)&0xffffff00
	if fmt.Sprintf("%02x:%02x", major, minor) != device || strconv.FormatUint(uint64(stat.Ino), 10) != inode {
		return false
	}
	h := sha256.New()
	_, err = io.Copy(h, io.LimitReader(f, (4<<20)+1))
	return err == nil && fmt.Sprintf("%x", h.Sum(nil)) == digest
}
