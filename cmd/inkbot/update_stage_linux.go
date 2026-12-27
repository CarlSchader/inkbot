package main

import (
	"archive/tar"
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"debug/elf"
	"encoding/json"
	"errors"
	"io"
	"os"
	"regexp"
	"sync"
	"syscall"
	"unicode/utf8"
)

var updateHex = regexp.MustCompile(`^[a-f0-9]{64}$`)

// Only non-secret, independently checked fields enter the handoff record.
// There are no paths, commands, URLs or credentials in it.
type updatePlan struct {
	Version, Archive, Candidate string
	Bytes                       int64
	Original                    updateInventory
	Device, Inode               uint64
}

type stagedUpdate struct {
	updateTarget
	plan    updatePlan
	id      string
	owner   os.FileInfo
	mu      sync.Mutex
	claimed bool
	sealed  bool
}

func (s *stagedUpdate) dir() string { return s.path(updateHome + "/.inkbot-update-" + s.id) }
func (s *stagedUpdate) owned() bool {
	st, err := os.Lstat(s.dir())
	if err != nil || s.owner == nil || !os.SameFile(s.owner, st) || !updateDir(s.path(updateHome), false) || !updateDir(s.dir(), true) || !s.updateMountsOK(false) {
		return false
	}
	stat := st.Sys().(*syscall.Stat_t)
	return s.plan.Inode == 0 || (s.plan.Inode == uint64(stat.Ino) && s.plan.Device == uint64(stat.Dev))
}

// A partial stage never left the creating process. Once verified, recheck
// all remaining members before removing even an abandoned handoff.
func (s *stagedUpdate) intact() bool {
	if !s.archiveOK() {
		return false
	}
	count := 1
	if !updateAbsent(s.dir() + "/candidate") {
		if !s.candidateOK() {
			return false
		}
		count++
	}
	if path := s.dir() + "/approval.tmp"; !updateAbsent(path) {
		expected, err := json.Marshal(s.plan)
		if err != nil || !bytes.Equal(updateRead(path, 0600, 2048), expected) {
			return false
		}
		count++
	}
	return updateCount(s.dir(), count)
}

func (s *stagedUpdate) discard() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.claimed && s.owned() && (!s.sealed || s.intact()) {
		// Never recursively delete an unexpected file, mounted directory or
		// foreign installation. The stage does not contain credentials.
		dir := s.dir()
		for _, n := range []string{"archive", "probe", "approval.tmp", "approval"} {
			os.Remove(dir + "/" + n)
		}
		app := dir + "/candidate"
		if updateDir(app, true) {
			if updateDir(app+"/ui", true) {
				for _, name := range updateFiles[6:] {
					os.Remove(app + "/" + name)
				}
				os.Remove(app + "/ui")
			}
			for _, name := range updateFiles[:6] {
				os.Remove(app + "/" + name)
			}
			for _, item := range updateFlags {
				os.Remove(app + "/" + item.name + ".env")
			}
			os.Remove(app + "/mode.env")
			os.Remove(app + "/" + updateMarker)
			os.Remove(app)
		}
		os.Remove(dir)
	}
}

func updateFileSpec(name string) (os.FileMode, int64) {
	switch name {
	case "inkbot":
		return 0700, 20 << 20
	case "inkbot-pdf":
		return 0700, 1 << 20
	case "inkbot.sh":
		return 0700, 128 << 10
	case "inkbot.qmd", "inkbot.service":
		return 0600, 4096
	default:
		return 0600, 512 << 10
	}
}
func writeUpdateFile(path string, data []byte) error {
	return updateWrite(path, 0600, func(w io.Writer) error { _, err := w.Write(data); return err })
}
func updateWrite(path string, mode os.FileMode, fill func(io.Writer) error) error {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return errReleaseStorage
	}
	err = fill(f)
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if public := publicReleaseError(err); public != nil {
		return public
	}
	if closeErr != nil || errors.Is(err, syscall.ENOSPC) || errors.Is(err, syscall.EDQUOT) || errors.Is(err, syscall.EIO) {
		return errReleaseStorage
	}
	if err != nil {
		return errUpdateInstall
	}
	return nil
}

func stageUpdate(ctx context.Context, rel releaseInfo) (*stagedUpdate, error) {
	t, err := localUpdateTarget()
	if err != nil {
		return nil, err
	}
	return t.prepare(ctx, rel, downloadRelease)
}
func (t updateTarget) prepare(ctx context.Context, rel releaseInfo, download func(context.Context, releaseInfo, io.Writer) error) (*stagedUpdate, error) {
	if !newerVersion(rel.Version, appVersion) || !updateHex.MatchString(rel.SHA256) || rel.Bytes <= 0 || rel.Bytes > maxReleaseBytes || ctx.Err() != nil {
		return nil, errUpdateInstall
	}
	old, err := t.preflight(ctx, false)
	if err != nil {
		return nil, errUpdateInstall
	}
	s := &stagedUpdate{updateTarget: t, id: randomHex(16), plan: updatePlan{Version: rel.Version, Archive: rel.SHA256, Bytes: rel.Bytes, Original: old}}
	if os.Mkdir(s.dir(), 0700) != nil {
		return nil, errReleaseStorage
	}
	s.owner, err = os.Lstat(s.dir())
	if err != nil || !s.owned() {
		return nil, errUpdateInstall
	}
	stat := s.owner.Sys().(*syscall.Stat_t)
	s.plan.Device, s.plan.Inode = uint64(stat.Dev), uint64(stat.Ino)
	err = updateWrite(s.dir()+"/archive", 0600, func(w io.Writer) error { return download(ctx, rel, w) })
	if err == nil && !s.archiveOK() {
		err = errReleaseFile
	}
	if err == nil {
		err = s.unpack(ctx)
	}
	if err != nil || ctx.Err() != nil {
		s.discard()
		if public := publicReleaseError(err); public != nil {
			return nil, public
		}
		return nil, errUpdateInstall
	}
	s.sealed = true
	return s, nil
}

func (s *stagedUpdate) archiveOK() bool {
	p := s.dir() + "/archive"
	st, err := os.Lstat(p)
	return err == nil && st.Size() == s.plan.Bytes && s.plan.Bytes > 0 && s.plan.Bytes <= maxReleaseBytes && updateHash(p, 0600, s.plan.Bytes) == s.plan.Archive
}

// Reject all extensions, directories, links and unexpected modes. Nothing
// chooses an output pathname from a tar header. Check *both* ARM targets.
func (s *stagedUpdate) unpack(ctx context.Context) error {
	dir := s.dir() + "/candidate"
	if os.Mkdir(dir, 0700) != nil || os.Mkdir(dir+"/ui", 0700) != nil {
		return errReleaseStorage
	}
	f, err := updateOpen(s.dir()+"/archive", 0600, maxReleaseBytes)
	if err != nil {
		return errUpdateInstall
	}
	defer f.Close()
	compressed := bufio.NewReader(f)
	gz, err := gzip.NewReader(compressed)
	if err != nil {
		return errUpdateInstall
	}
	defer gz.Close()
	gz.Multistream(false)
	// Limit the whole expanded stream, including headers, padding and data
	// that a tar reader would otherwise silently skip.
	bounded := &io.LimitedReader{R: gz, N: 48 << 20}
	tr := tar.NewReader(bounded)
	type member struct{ name, arch string }
	files := map[string]member{"inkbot-bundle/README.md": {name: "README.md"}}
	for _, name := range updateFiles {
		if name == "inkbot" || name == "inkbot-pdf" {
			for _, arch := range []string{"armv7", "arm64"} {
				files["inkbot-bundle/"+name+"-"+arch] = member{name, arch}
			}
		} else {
			files["inkbot-bundle/"+name] = member{name: name}
		}
	}
	for {
		if ctx.Err() != nil {
			return errUpdateInstall
		}
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return errUpdateInstall
		}
		m, ok := files[h.Name]
		mode, limit := updateFileSpec(m.name)
		archiveMode := int64(0644)
		if mode == 0700 {
			archiveMode = 0755
		}
		if !ok || h.Typeflag != tar.TypeReg || h.Format != tar.FormatUSTAR || h.Linkname != "" || h.Size <= 0 || h.Size > limit || h.Mode != archiveMode {
			return errUpdateInstall
		}
		delete(files, h.Name)
		path := dir + "/" + m.name
		if m.arch != "" {
			if m.arch != s.arch {
				path = s.dir() + "/probe"
			}
			if err := updateWrite(path, mode, func(w io.Writer) error { _, err := io.Copy(w, tr); return err }); err != nil {
				return err
			}
			if !updateELF(path, m.arch, m.name == "inkbot-pdf") {
				return errUpdateInstall
			}
			if m.arch != s.arch && os.Remove(path) != nil {
				return errUpdateInstall
			}
			continue
		}
		b, err := io.ReadAll(tr)
		if err != nil || !utf8.Valid(b) || bytes.IndexByte(b, 0) >= 0 {
			return errUpdateInstall
		}
		switch m.name {
		case "README.md":
			continue
		case "inkbot.sh":
			if !bytes.HasPrefix(b, []byte("#!/bin/sh\n")) {
				return errUpdateInstall
			}
		case "inkbot.qmd":
			b = append([]byte("VERSION \""+s.plan.Original.Firmware+"\"\n"), b...)
		}
		if err := updateWrite(path, mode, func(w io.Writer) error { _, err := w.Write(b); return err }); err != nil {
			return err
		}
	}
	padding, err := io.ReadAll(io.LimitReader(bounded, 10241))
	if err != nil || len(files) != 0 || bounded.N == 0 || len(padding) > 10240 || len(bytes.Trim(padding, "\x00")) != 0 {
		return errUpdateInstall
	}
	if _, err := compressed.Peek(1); err != io.EOF {
		return errUpdateInstall
	}
	if s.plan.Original.applySelectors(dir) != nil {
		return errReleaseStorage
	}
	s.plan.Candidate = payloadDigest(dir, s.plan.Original.Firmware)
	if s.plan.Candidate == "" || s.plan.Candidate == s.plan.Original.Digest {
		return errUpdateInstall
	}
	marker := []byte(s.plan.Version + " " + s.plan.Candidate + "\n")
	if writeUpdateFile(dir+"/"+updateMarker, marker) != nil {
		return errReleaseStorage
	}
	if !s.candidateOK() {
		return errUpdateInstall
	}
	return nil
}

func (s *stagedUpdate) candidateOK() bool {
	want := s.plan.Original
	want.Digest = s.plan.Candidate
	got, err := inspectUpdateApp(s.dir()+"/candidate", s.plan.Version, want.Firmware)
	return err == nil && got == want
}

func updateELF(path, arch string, helper bool) bool {
	f, err := elf.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	class, cpu, loader := elf.ELFCLASS64, elf.EM_AARCH64, "/lib/ld-linux-aarch64.so.1"
	if arch == "armv7" {
		class, cpu, loader = elf.ELFCLASS32, elf.EM_ARM, "/lib/ld-linux-armhf.so.3"
	}
	if f.Class != class || f.Machine != cpu || f.Data != elf.ELFDATA2LSB || f.Entry == 0 || (helper && f.Type != elf.ET_DYN) || (!helper && f.Type != elf.ET_EXEC) {
		return false
	}
	var code, interp, dynamic bool
	for _, p := range f.Progs {
		switch p.Type {
		case elf.PT_LOAD:
			if p.Flags&elf.PF_X != 0 && f.Entry >= p.Vaddr && f.Entry-p.Vaddr < p.Filesz {
				code = true
			}
		case elf.PT_DYNAMIC:
			dynamic = true
		case elf.PT_INTERP:
			b, err := io.ReadAll(io.LimitReader(p.Open(), 128))
			if err != nil || interp || string(b) != loader+"\x00" {
				return false
			}
			interp = true
		}
	}
	return code && interp == helper && dynamic == helper
}
