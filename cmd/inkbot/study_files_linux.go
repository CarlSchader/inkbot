//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"syscall"
	"unicode/utf8"
)

const studyPending = ".pending-"

var (
	errStudyFile     = errors.New("unsafe or unrecognized study file")
	studyUnavailable = &problem{503, "Could not access local study storage. Check permissions and free space."}
	studyFull        = &problem{507, "Local study storage is full. Clear an older study deck first."}
)

func encodeStudyDeck(name string, deck studyDeck) ([]byte, error) {
	body, err := json.Marshal(deck)
	if err != nil {
		return nil, errStudyFile
	}
	return json.Marshal(struct {
		Format   string          `json:"format"`
		Checksum string          `json:"checksum"`
		Deck     json.RawMessage `json:"deck"`
	}{"inkbot-study-v1", historyChecksum(name, body), body})
}

func decodeStudyDeck(name string, raw []byte) (studyDeck, error) {
	var file struct {
		Deck studyDeck `json:"deck"`
	}
	if !bytes.HasPrefix(raw, []byte(`{"format":"inkbot-study-v1",`)) || !utf8.Valid(raw) || json.Unmarshal(raw, &file) != nil {
		return studyDeck{}, errStudyFile
	}
	if !validStudyDeck(file.Deck) {
		return studyDeck{}, errStudyFile
	}
	canonical, err := encodeStudyDeck(name, file.Deck)
	if err != nil || !bytes.Equal(canonical, raw) {
		return studyDeck{}, errStudyFile
	}
	return file.Deck, nil
}

func openStudyFile(dir *os.File, name string) (*os.File, os.FileInfo, error) {
	if !historyFilename.MatchString(strings.TrimPrefix(name, studyPending)) {
		return nil, nil, errStudyFile
	}
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return nil, nil, err
	}
	st, err := f.Stat()
	if err != nil || !privateProfileFile(st) || st.Size() > studyDeckBytes {
		f.Close()
		return nil, nil, errStudyFile
	}
	return f, st, nil
}

func readStudyFile(dir *os.File, name string) (studyDeck, os.FileInfo, error) {
	f, st, err := openStudyFile(dir, name)
	if err != nil {
		return studyDeck{}, nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, st.Size()+1))
	if err != nil || int64(len(data)) != st.Size() {
		return studyDeck{}, nil, errStudyFile
	}
	deck, err := decodeStudyDeck(strings.TrimPrefix(name, studyPending), data)
	return deck, st, err
}

func unchangedStudy(dir *os.File, name string, old os.FileInfo) bool {
	f, info, err := openStudyFile(dir, name)
	if err != nil {
		return old == nil && errors.Is(err, syscall.ENOENT)
	}
	f.Close()
	return old != nil && os.SameFile(old, info) && old.Size() == info.Size() && old.ModTime().Equal(info.ModTime())
}

func recoverStudy(dir *os.File, name string) bool {
	pending := studyPending + name
	_, st, err := readStudyFile(dir, pending)
	if errors.Is(err, syscall.ENOENT) {
		return true
	}
	return err == nil && unchangedStudy(dir, pending, st) && syscall.Unlinkat(int(dir.Fd()), pending) == nil && dir.Sync() == nil
}

func studyRoom(dir *os.File, name string, projected int64) *problem {
	names, err := dir.Readdirnames(studyMaxFiles + 1)
	if err != nil && err != io.EOF {
		return studyUnavailable
	}
	if len(names) > studyMaxFiles {
		return studyFull
	}
	count := 1
	for _, entry := range names {
		if entry == name {
			continue
		}
		f, info, err := openStudyFile(dir, entry)
		if err != nil {
			return studyUnavailable
		}
		f.Close()
		count++
		projected += info.Size()
		if count > studyMaxFiles || projected > studyTotalBytes {
			return studyFull
		}
	}
	return nil
}

func replaceStudy(dir *os.File, name string, old os.FileInfo, data []byte) error {
	parent := int(dir.Fd())
	pending := studyPending + name
	fd, err := syscall.Openat(parent, pending, syscall.O_EXCL|syscall.O_CREAT|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_WRONLY, 0600)
	if err != nil {
		return errStudyFile
	}
	f := os.NewFile(uintptr(fd), pending)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	info, statErr := f.Stat()
	closeErr := f.Close()
	if statErr != nil || !privateProfileFile(info) || !unchangedStudy(dir, pending, info) {
		return errStudyFile
	}
	if err != nil || closeErr != nil || !unchangedStudy(dir, name, old) || syscall.Renameat(parent, pending, parent, name) != nil {
		syscall.Unlinkat(parent, pending)
		return errStudyFile
	}
	return dir.Sync()
}

func (s *studyStore) loadDeck(ctx context.Context, docID string) (*studyDeck, *problem) {
	if s.closed || ctx.Err() != nil {
		return nil, studyUnavailable
	}
	dir, err := lockHistory(s.path, s.owner)
	if err != nil {
		return nil, studyUnavailable
	}
	defer dir.Close()
	name := historyDigest(s.scope, docID) + ".json"
	if pending, err := libraryChild(dir, studyPending+name, false); !errors.Is(err, os.ErrNotExist) {
		if pending != nil {
			pending.Close()
		}
		return nil, &problem{503, "An interrupted study save needs review. Check private study storage."}
	}
	deck, _, err := readStudyFile(dir, name)
	if errors.Is(err, syscall.ENOENT) {
		return nil, nil
	}
	if err != nil {
		return nil, studyUnavailable
	}
	return &deck, nil
}

func (s *studyStore) saveDeck(ctx context.Context, docID string, deck studyDeck) *problem {
	if s.closed || ctx.Err() != nil {
		return studyUnavailable
	}
	if !validStudyDeck(deck) {
		return studyUnavailable
	}
	dir, err := lockHistory(s.path, s.owner)
	if err != nil {
		return studyUnavailable
	}
	defer dir.Close()
	name := historyDigest(s.scope, docID) + ".json"
	if !recoverStudy(dir, name) {
		return &problem{503, "An interrupted study save needs review. Check private study storage."}
	}
	_, old, err := readStudyFile(dir, name)
	if errors.Is(err, syscall.ENOENT) {
		old = nil
	} else if err != nil {
		return studyUnavailable
	}
	data, err := encodeStudyDeck(name, deck)
	if err != nil || len(data) > studyDeckBytes {
		return studyFull
	}
	if old == nil || int64(len(data)) > old.Size() {
		if issue := studyRoom(dir, name, int64(len(data))); issue != nil {
			return issue
		}
	}
	if ctx.Err() != nil || replaceStudy(dir, name, old, data) != nil {
		return studyUnavailable
	}
	return nil
}

func (s *studyStore) clearDeck(ctx context.Context, docID string) *problem {
	if s.closed || ctx.Err() != nil {
		return studyUnavailable
	}
	dir, err := lockHistory(s.path, s.owner)
	if err != nil {
		return studyUnavailable
	}
	defer dir.Close()
	name := historyDigest(s.scope, docID) + ".json"
	if !recoverStudy(dir, name) {
		return &problem{503, "An interrupted study save needs review. Check private study storage."}
	}
	_, old, err := readStudyFile(dir, name)
	if errors.Is(err, syscall.ENOENT) {
		return nil
	}
	if err != nil {
		return studyUnavailable
	}
	if !unchangedStudy(dir, name, old) || syscall.Unlinkat(int(dir.Fd()), name) != nil || dir.Sync() != nil {
		return studyUnavailable
	}
	return nil
}

func purgeStudy(path string) error {
	if _, err := os.Lstat(path); os.IsNotExist(err) {
		return nil
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errStudyFile
	}
	defer dir.Close()
	names, err := dir.Readdirnames(studyMaxFiles + 2)
	if err != nil && err != io.EOF || len(names) > studyMaxFiles+1 {
		return errStudyFile
	}
	known := make(map[string]os.FileInfo)
	var size, committed int64
	var count int
	for _, name := range names {
		_, st, err := readStudyFile(dir, name)
		if err != nil {
			return errStudyFile
		}
		size += st.Size()
		if !strings.HasPrefix(name, studyPending) {
			committed += st.Size()
			count++
		}
		if size > studyTotalBytes+studyDeckBytes || committed > studyTotalBytes || count > studyMaxFiles {
			return errStudyFile
		}
		known[name] = st
	}
	for name, st := range known {
		if !unchangedStudy(dir, name, st) || syscall.Unlinkat(int(dir.Fd()), name) != nil {
			return errStudyFile
		}
	}
	owner, err := dir.Stat()
	current, lookup := os.Lstat(path)
	if err != nil || lookup != nil || !os.SameFile(owner, current) || dir.Sync() != nil {
		return errStudyFile
	}
	return syscall.Rmdir(path)
}
