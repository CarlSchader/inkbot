//go:build linux

package main

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

func semanticSupportedOS() bool { return true }

func semanticDirPath(create bool) (string, error) {
	config, err := profileConfigDir(create)
	if err != nil {
		return "", err
	}
	dir := filepath.Join(config, semanticDirName)
	return dir, checkProfileDir(dir, create, true)
}

func openSemanticFile(dir *os.File, name string, maxSize int64) (*os.File, os.FileInfo, error) {
	base := strings.TrimPrefix(name, semanticPending)
	if base != semanticSettingsFile && base != semanticIndexFile {
		return nil, nil, errSemanticFile
	}
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return nil, nil, err
	}
	st, err := f.Stat()
	if err != nil || !privateProfileFile(st) || st.Size() > maxSize {
		f.Close()
		return nil, nil, errSemanticFile
	}
	return f, st, nil
}

func readSemanticRaw(dir *os.File, name string, maxSize int64) ([]byte, os.FileInfo, error) {
	f, st, err := openSemanticFile(dir, name, maxSize)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, st.Size()+1))
	if err != nil || int64(len(data)) != st.Size() {
		return nil, nil, errSemanticFile
	}
	return data, st, nil
}

func unchangedSemantic(dir *os.File, name string, maxSize int64, old os.FileInfo) bool {
	f, info, err := openSemanticFile(dir, name, maxSize)
	if err != nil {
		return old == nil && errors.Is(err, syscall.ENOENT)
	}
	f.Close()
	return old != nil && os.SameFile(old, info) && old.Size() == info.Size() && old.ModTime().Equal(info.ModTime())
}

func recoverSemanticPending(dir *os.File, name string, maxSize int64, valid func([]byte) bool) bool {
	pending := semanticPending + name
	data, st, err := readSemanticRaw(dir, pending, maxSize)
	if errors.Is(err, syscall.ENOENT) {
		return true
	}
	return err == nil && valid(data) && unchangedSemantic(dir, pending, maxSize, st) &&
		syscall.Unlinkat(int(dir.Fd()), pending) == nil && dir.Sync() == nil
}

func replaceSemanticFile(dir *os.File, name string, maxSize int64, old os.FileInfo, data []byte) error {
	parent := int(dir.Fd())
	pending := semanticPending + name
	fd, err := syscall.Openat(parent, pending, syscall.O_EXCL|syscall.O_CREAT|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_WRONLY, 0600)
	if err != nil {
		return errSemanticFile
	}
	f := os.NewFile(uintptr(fd), pending)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	info, statErr := f.Stat()
	closeErr := f.Close()
	if statErr != nil || !privateProfileFile(info) || !unchangedSemantic(dir, pending, maxSize, info) {
		return errSemanticFile
	}
	if err != nil || closeErr != nil || !unchangedSemantic(dir, name, maxSize, old) || syscall.Renameat(parent, pending, parent, name) != nil {
		syscall.Unlinkat(parent, pending)
		return errSemanticFile
	}
	return dir.Sync()
}

func readSemanticSettingsFile() (semanticSettings, bool, error) {
	path, err := semanticDirPath(false)
	if errors.Is(err, errProfileMissing) {
		return semanticSettings{}, false, errProfileMissing
	}
	if err != nil {
		return semanticSettings{}, false, errSemanticStorage
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return semanticSettings{}, false, errSemanticStorage
	}
	defer dir.Close()
	data, _, err := readSemanticRaw(dir, semanticSettingsFile, semanticMaxSettingsBytes)
	if errors.Is(err, syscall.ENOENT) {
		return semanticSettings{}, false, errProfileMissing
	}
	if err != nil {
		return semanticSettings{}, false, errSemanticFile
	}
	st, err := decodeSemanticSettings(data)
	if err != nil {
		return semanticSettings{}, false, err
	}
	return st, true, nil
}

func writeSemanticSettingsFile(st semanticSettings) error {
	data, err := encodeSemanticSettings(st)
	if err != nil {
		return err
	}
	path, err := semanticDirPath(true)
	if err != nil {
		return errSemanticStorage
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errSemanticStorage
	}
	defer dir.Close()
	if !recoverSemanticPending(dir, semanticSettingsFile, semanticMaxSettingsBytes, func(raw []byte) bool {
		_, err := decodeSemanticSettings(raw)
		return err == nil
	}) {
		return errSemanticFile
	}
	oldRaw, old, err := readSemanticRaw(dir, semanticSettingsFile, semanticMaxSettingsBytes)
	if errors.Is(err, syscall.ENOENT) {
		old = nil
	} else if err != nil {
		return errSemanticFile
	} else if _, decErr := decodeSemanticSettings(oldRaw); decErr != nil {
		return errSemanticFile
	}
	return replaceSemanticFile(dir, semanticSettingsFile, semanticMaxSettingsBytes, old, data)
}

func readSemanticIndexFile() (*semanticIndex, error) {
	path, err := semanticDirPath(false)
	if errors.Is(err, errProfileMissing) {
		return nil, errProfileMissing
	}
	if err != nil {
		return nil, errSemanticStorage
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return nil, errSemanticStorage
	}
	defer dir.Close()
	data, _, err := readSemanticRaw(dir, semanticIndexFile, semanticMaxIndexBytes)
	if errors.Is(err, syscall.ENOENT) {
		return nil, errProfileMissing
	}
	if err != nil {
		return nil, errSemanticFile
	}
	return decodeSemanticIndex(semanticIndexFile, data)
}

func writeSemanticIndexFile(idx *semanticIndex) error {
	data, err := encodeSemanticIndex(semanticIndexFile, idx)
	if err != nil {
		return err
	}
	path, err := semanticDirPath(true)
	if err != nil {
		return errSemanticStorage
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errSemanticStorage
	}
	defer dir.Close()
	if !recoverSemanticPending(dir, semanticIndexFile, semanticMaxIndexBytes, func(raw []byte) bool {
		_, err := decodeSemanticIndex(semanticIndexFile, raw)
		return err == nil
	}) {
		return errSemanticFile
	}
	oldRaw, old, err := readSemanticRaw(dir, semanticIndexFile, semanticMaxIndexBytes)
	if errors.Is(err, syscall.ENOENT) {
		old = nil
	} else if err != nil {
		return errSemanticFile
	} else if _, decErr := decodeSemanticIndex(semanticIndexFile, oldRaw); decErr != nil {
		return errSemanticFile
	}
	return replaceSemanticFile(dir, semanticIndexFile, semanticMaxIndexBytes, old, data)
}

func deleteSemanticIndexFile() error {
	path, err := semanticDirPath(false)
	if errors.Is(err, errProfileMissing) {
		return nil
	}
	if err != nil {
		return errSemanticStorage
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errSemanticStorage
	}
	defer dir.Close()
	if !recoverSemanticPending(dir, semanticIndexFile, semanticMaxIndexBytes, func(raw []byte) bool {
		_, err := decodeSemanticIndex(semanticIndexFile, raw)
		return err == nil
	}) {
		return errSemanticFile
	}
	oldRaw, old, err := readSemanticRaw(dir, semanticIndexFile, semanticMaxIndexBytes)
	if errors.Is(err, syscall.ENOENT) {
		return nil
	}
	if err != nil {
		return errSemanticFile
	}
	if _, decErr := decodeSemanticIndex(semanticIndexFile, oldRaw); decErr != nil {
		return errSemanticFile
	}
	if !unchangedSemantic(dir, semanticIndexFile, semanticMaxIndexBytes, old) ||
		syscall.Unlinkat(int(dir.Fd()), semanticIndexFile) != nil || dir.Sync() != nil {
		return errSemanticFile
	}
	return nil
}

// Validate every recognized file in ~/.config/inkbot-semantic before removing any file.
func purgeSemantic(path string) error {
	if _, err := os.Lstat(path); os.IsNotExist(err) {
		return nil
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errSemanticFile
	}
	defer dir.Close()
	names, err := dir.Readdirnames(8)
	if (err != nil && err != io.EOF) || len(names) > 4 {
		return errSemanticFile
	}
	type knownFile struct {
		info    os.FileInfo
		maxSize int64
	}
	known := make(map[string]knownFile, len(names))
	for _, name := range names {
		base := strings.TrimPrefix(name, semanticPending)
		switch base {
		case semanticSettingsFile:
			raw, st, err := readSemanticRaw(dir, name, semanticMaxSettingsBytes)
			if err != nil {
				return errSemanticFile
			}
			if _, err := decodeSemanticSettings(raw); err != nil {
				return errSemanticFile
			}
			known[name] = knownFile{info: st, maxSize: semanticMaxSettingsBytes}
		case semanticIndexFile:
			raw, st, err := readSemanticRaw(dir, name, semanticMaxIndexBytes)
			if err != nil {
				return errSemanticFile
			}
			if _, err := decodeSemanticIndex(semanticIndexFile, raw); err != nil {
				return errSemanticFile
			}
			known[name] = knownFile{info: st, maxSize: semanticMaxIndexBytes}
		default:
			return errSemanticFile
		}
	}
	for name, kf := range known {
		if !unchangedSemantic(dir, name, kf.maxSize, kf.info) || syscall.Unlinkat(int(dir.Fd()), name) != nil {
			return errSemanticFile
		}
	}
	owner, err := dir.Stat()
	current, lookup := os.Lstat(path)
	if err != nil || lookup != nil || !os.SameFile(owner, current) || dir.Sync() != nil {
		return errSemanticFile
	}
	return syscall.Rmdir(path)
}
