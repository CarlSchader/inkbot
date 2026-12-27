package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"debug/elf"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// Synthetic ELF headers only: none of the test payloads are ever executed.
func updateFixtureELF(arch string, helper bool) []byte {
	b := make([]byte, 512)
	le := binary.LittleEndian
	put := func(i int, n uint32) { le.PutUint32(b[i:], n) }
	copy(b, "\x7fELF\x01\x01\x01")
	b[16] = byte(elf.ET_EXEC)
	if helper {
		b[16] = byte(elf.ET_DYN)
	}
	put(20, 1)
	put(24, 256)
	count := byte(1)
	if helper {
		count = 3
	}
	loader := "/lib/ld-linux-armhf.so.3\x00"
	if arch == "arm64" {
		loader = "/lib/ld-linux-aarch64.so.1\x00"
	}
	copy(b[400:], loader)
	if arch == "armv7" {
		b[18] = byte(elf.EM_ARM)
		put(28, 52)
		b[40], b[42], b[44] = 52, 32, count
		put(52, 1)
		put(68, 512)
		put(72, 512)
		put(76, 5)
		put(84, 2)
		put(116, 3)
		put(120, 400)
		put(132, uint32(len(loader)))
	} else {
		b[4], b[18] = 2, byte(elf.EM_AARCH64)
		put(32, 64)
		b[52], b[54], b[56] = 64, 56, count
		put(64, 1)
		put(68, 5)
		put(96, 512)
		put(104, 512)
		put(120, 2)
		put(176, 3)
		put(184, 400)
		put(208, uint32(len(loader)))
	}
	return b
}

func updateMust(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func updateFixture(t *testing.T) map[string][]byte {
	t.Helper()
	files := map[string][]byte{"README.md": []byte("fixture\n")}
	for _, arch := range []string{"armv7", "arm64"} {
		files["inkbot-"+arch] = updateFixtureELF(arch, false)
		files["inkbot-pdf-"+arch] = updateFixtureELF(arch, true)
	}
	for _, name := range updateFiles[2:] {
		switch name {
		case "inkbot.service", "inkbot.qmd":
			b, err := os.ReadFile("../../tablet/" + name)
			updateMust(t, err)
			files[name] = b
		case "inkbot.sh":
			files[name] = []byte("#!/bin/sh\nexit 1\n")
		default:
			files[name] = []byte("test " + name + "\n")
		}
	}
	return files
}

func updateTar(t *testing.T, files map[string][]byte, fault string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for name, data := range files {
		mode := int64(0644)
		if name == "inkbot.sh" || strings.HasPrefix(name, "inkbot-") {
			mode = 0755
		}
		h := tar.Header{Name: "inkbot-bundle/" + name, Mode: mode, Size: int64(len(data)), Format: tar.FormatUSTAR}
		if name == "README.md" {
			switch fault {
			case "duplicate":
				updateMust(t, tw.WriteHeader(&h))
				_, err := tw.Write(data)
				updateMust(t, err)
			case "traversal":
				h.Name = "inkbot-bundle/../outside"
			case "absolute":
				h.Name = "/inkbot-bundle/README.md"
			case "link":
				h.Typeflag = tar.TypeSymlink
				h.Linkname = "target"
				h.Size = 0
				data = nil
			case "hardlink":
				h.Typeflag = tar.TypeLink
				h.Linkname = "inkbot-bundle/LICENSE"
				h.Size = 0
				data = nil
			case "privileged":
				h.Mode = 04755
			case "missing":
				continue
			case "pax":
				h.Format = tar.FormatPAX
				h.PAXRecords = map[string]string{"note": "unexpected"}
			}
		}
		updateMust(t, tw.WriteHeader(&h))
		_, err := tw.Write(data)
		updateMust(t, err)
	}
	updateMust(t, tw.Close())
	updateMust(t, gz.Close())
	b := buf.Bytes()
	switch fault {
	case "trailing":
		b = append(b, 42)
	case "truncated":
		b = b[:len(b)-4]
	case "checksum":
		b[len(b)-8] ^= 1
	}
	return b
}

func updateSource(data []byte) (releaseInfo, func(context.Context, releaseInfo, io.Writer) error) {
	r := releaseInfo{Version: fixtureVersion, SHA256: fmt.Sprintf("%x", sha256.Sum256(data)), Bytes: int64(len(data))}
	return r, func(_ context.Context, _ releaseInfo, w io.Writer) error { _, err := w.Write(data); return err }
}

func TestUpdateArchiveRejections(t *testing.T) {
	for _, fault := range []string{"duplicate", "absolute", "traversal", "link", "hardlink", "privileged", "missing", "pax", "trailing", "truncated", "checksum", "service", "qmd", "cpu", "loader", "nul", "extra", "size", "mismatch", "stop", "disk", "old"} {
		t.Run(fault, func(t *testing.T) {
			files := updateFixture(t)
			f := newUpdateFixture(t, "arm64", files)
			files["ui/Updates.qml"] = []byte("sample new version")
			switch fault {
			case "service":
				files["inkbot.service"] = []byte("different service")
			case "qmd":
				files["inkbot.qmd"] = []byte("different hook")
			case "cpu":
				files["inkbot-armv7"] = files["inkbot-arm64"]
			case "loader":
				files["inkbot-pdf-arm64"][400] = 0
			case "nul":
				files["ui/InkPad.qml"] = []byte("nothing\x00")
			case "extra":
				files["ui/Extra.qml"] = []byte("surplus")
			case "size":
				files["ui/Updates.qml"] = bytes.Repeat([]byte("a"), 512<<10+1)
			}
			r, dl := updateSource(updateTar(t, files, fault))
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			switch fault {
			case "mismatch":
				r.SHA256 = strings.Repeat("b", 64)
			case "old":
				r.Version = appVersion
			case "disk":
				dl = func(context.Context, releaseInfo, io.Writer) error { return syscall.ENOSPC }
			case "stop":
				dl = func(_ context.Context, _ releaseInfo, w io.Writer) error {
					cancel()
					_, _ = w.Write([]byte("partial"))
					return errors.New("stopped")
				}
			}
			s, err := f.target.prepare(ctx, r, dl)
			if err == nil || s != nil {
				t.Fatal("bad release accepted")
			}
			if fault == "disk" && err != errReleaseStorage || fault == "mismatch" && err != errReleaseFile {
				t.Fatal("wrong user-safe reason", err)
			}
			stages, err := filepath.Glob(f.target.path(updateHome + "/.inkbot-update-*"))
			updateMust(t, err)
			if len(stages) != 0 || len(f.actions) > 0 {
				t.Fatal("left a stage or touched services")
			}
		})
	}
}

func TestUpdateReleaseHandoffErrors(t *testing.T) {
	files := updateFixture(t)
	f := newUpdateFixture(t, "arm64", files)
	rel, _ := updateSource([]byte("not fetched"))
	for _, want := range []error{errReleaseNetwork, errReleaseLimit, errReleaseInvalid, errReleaseFile, errReleaseStorage} {
		_, err := f.target.prepare(context.Background(), rel, func(context.Context, releaseInfo, io.Writer) error { return fmt.Errorf("hidden diagnostic: %w", want) })
		if err != want {
			t.Fatal("did not preserve exactly the safe sentinel")
		}
	}
}

// Optional maintainer check: use the exact Nix archive as the installed
// fixture and a new tar.gz derived from it as the next version. Like the
// tiny fixtures, the release is read as data only; services remain mocked.
func TestUpdateBundle(t *testing.T) {
	name := os.Getenv("INKBOT_TEST_UPDATE_BUNDLE")
	if name == "" {
		t.Skip("set INKBOT_TEST_UPDATE_BUNDLE to exercise the actual release")
	}
	archive, err := os.Open(name)
	updateMust(t, err)
	defer archive.Close()
	gz, err := gzip.NewReader(archive)
	updateMust(t, err)
	defer gz.Close()
	tr := tar.NewReader(io.LimitReader(gz, 48<<20))
	files := map[string][]byte{}
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		updateMust(t, err)
		name, ok := strings.CutPrefix(h.Name, "inkbot-bundle/")
		if !ok || h.Typeflag != tar.TypeReg || files[name] != nil || h.Size <= 0 || h.Size > 20<<20 {
			t.Fatal("invalid fixture archive")
		}
		files[name], err = io.ReadAll(tr)
		updateMust(t, err)
	}
	if len(files) != 18 {
		t.Fatal("unexpected release manifest")
	}
	if _, err := archive.Seek(0, io.SeekStart); err != nil {
		t.Fatal(err)
	}
	wire, err := io.ReadAll(io.LimitReader(archive, maxReleaseBytes+1))
	updateMust(t, err)
	for _, arch := range []string{"arm64", "armv7"} {
		t.Run(arch+"/wire", func(t *testing.T) {
			// Install the unchanged wire artifact over a slightly different old app.
			prior := files["ui/Updates.qml"]
			files["ui/Updates.qml"] = append([]byte("// old fixture\n"), prior...)
			f := newUpdateFixture(t, arch, files)
			files["ui/Updates.qml"] = prior
			ctx := context.Background()
			rel, dl := updateSource(wire)
			s, err := f.target.prepare(ctx, rel, dl)
			updateMust(t, err)
			updateMust(t, s.install(ctx, f.old.Provider))
			updateMust(t, f.target.job(ctx, f.token))
			got, err := os.ReadFile(f.target.path(updateApp + "/ui/Updates.qml"))
			updateMust(t, err)
			if !bytes.Equal(got, prior) || f.target.result() != "installed" {
				t.Fatal("wire artifact not installed")
			}
		})
		for _, fault := range []string{"", "health"} {
			t.Run(arch+"/"+fault, func(t *testing.T) { testUpdateTransition(t, arch, files, fault) })
		}
	}
}
