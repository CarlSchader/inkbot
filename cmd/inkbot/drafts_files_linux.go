//go:build linux

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"
)

const draftsPending = ".pending-"

var (
	errDraftFile      = errors.New("unsafe or unrecognized draft file")
	draftsUnavailable = &problem{503, "Could not access local drafts. Check storage, permissions and free space."}
	draftsFull        = &problem{507, "Draft queue is full (up to 8 per document). Delete an older draft first."}
	draftNotFound     = &problem{404, "Queued draft was not found. Reload drafts."}
)

type draftList []storedDraft

func (v *draftList) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]storedDraft)(v), draftsMaxPerDoc)
}

type draftQueue struct {
	Drafts draftList `json:"drafts"`
}

func encodeDraftQueue(name string, q draftQueue) ([]byte, error) {
	body, err := json.Marshal(q)
	if err != nil {
		return nil, errDraftFile
	}
	return json.Marshal(struct {
		Format   string          `json:"format"`
		Checksum string          `json:"checksum"`
		Queue    json.RawMessage `json:"queue"`
	}{"inkbot-drafts-v1", historyChecksum(name, body), body})
}

func decodeDraftQueue(name string, raw []byte) (draftQueue, error) {
	var file struct {
		Queue draftQueue `json:"queue"`
	}
	if !bytes.HasPrefix(raw, []byte(`{"format":"inkbot-drafts-v1",`)) || !utf8.Valid(raw) || json.Unmarshal(raw, &file) != nil {
		return draftQueue{}, errDraftFile
	}
	q := file.Queue
	if len(q.Drafts) == 0 || len(q.Drafts) > draftsMaxPerDoc {
		return draftQueue{}, errDraftFile
	}
	seen := make(map[string]bool, len(q.Drafts))
	for _, d := range q.Drafts {
		if !validRequestID(d.ID) || seen[d.ID] || validMillis(d.SavedAt) != d.SavedAt || !validDraftContent(d.Text, d.Ink, d.Mode, d.Page) {
			return draftQueue{}, errDraftFile
		}
		seen[d.ID] = true
	}
	canonical, err := encodeDraftQueue(name, q)
	if err != nil || !bytes.Equal(canonical, raw) {
		return draftQueue{}, errDraftFile
	}
	return q, nil
}

func openDraftFile(dir *os.File, name string) (*os.File, os.FileInfo, error) {
	if !historyFilename.MatchString(strings.TrimPrefix(name, draftsPending)) {
		return nil, nil, errDraftFile
	}
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return nil, nil, err
	}
	st, err := f.Stat()
	if err != nil || !privateProfileFile(st) || st.Size() > draftsDocBytes {
		f.Close()
		return nil, nil, errDraftFile
	}
	return f, st, nil
}

func readDraftQueue(dir *os.File, name string) (draftQueue, os.FileInfo, error) {
	f, st, err := openDraftFile(dir, name)
	if err != nil {
		return draftQueue{}, nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, st.Size()+1))
	if err != nil || int64(len(data)) != st.Size() {
		return draftQueue{}, nil, errDraftFile
	}
	q, err := decodeDraftQueue(strings.TrimPrefix(name, draftsPending), data)
	return q, st, err
}

func unchangedDraft(dir *os.File, name string, old os.FileInfo) bool {
	f, info, err := openDraftFile(dir, name)
	if err != nil {
		return old == nil && errors.Is(err, syscall.ENOENT)
	}
	f.Close()
	return old != nil && os.SameFile(old, info) && old.Size() == info.Size() && old.ModTime().Equal(info.ModTime())
}

func recoverDraft(dir *os.File, name string) bool {
	pending := draftsPending + name
	_, st, err := readDraftQueue(dir, pending)
	if errors.Is(err, syscall.ENOENT) {
		return true
	}
	return err == nil && unchangedDraft(dir, pending, st) && syscall.Unlinkat(int(dir.Fd()), pending) == nil && dir.Sync() == nil
}

func draftsRoom(dir *os.File, name string, projected int64) *problem {
	names, err := dir.Readdirnames(draftsMaxFiles + 1)
	if err != nil && err != io.EOF {
		return draftsUnavailable
	}
	if len(names) > draftsMaxFiles {
		return draftsFull
	}
	count := 1
	for _, entry := range names {
		if entry == name {
			continue
		}
		f, info, err := openDraftFile(dir, entry)
		if err != nil {
			return draftsUnavailable
		}
		f.Close()
		count++
		projected += info.Size()
		if count > draftsMaxFiles || projected > draftsTotalBytes {
			return draftsFull
		}
	}
	return nil
}

func replaceDraft(dir *os.File, name string, old os.FileInfo, data []byte) error {
	parent := int(dir.Fd())
	pending := draftsPending + name
	fd, err := syscall.Openat(parent, pending, syscall.O_EXCL|syscall.O_CREAT|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_WRONLY, 0600)
	if err != nil {
		return errDraftFile
	}
	f := os.NewFile(uintptr(fd), pending)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	info, statErr := f.Stat()
	closeErr := f.Close()
	if statErr != nil || !privateProfileFile(info) || !unchangedDraft(dir, pending, info) {
		return errDraftFile
	}
	if err != nil || closeErr != nil || !unchangedDraft(dir, name, old) || syscall.Renameat(parent, pending, parent, name) != nil {
		syscall.Unlinkat(parent, pending)
		return errDraftFile
	}
	return dir.Sync()
}

func (s *draftStore) apply(ctx context.Context, req draftRequest) (any, *problem) {
	if s.closed || ctx.Err() != nil {
		return nil, draftsUnavailable
	}
	dir, err := lockHistory(s.path, s.owner)
	if err != nil {
		return nil, draftsUnavailable
	}
	defer dir.Close()
	name := historyDigest(s.scope, req.id) + ".json"
	if req.action != "list" && req.action != "load" {
		if !recoverDraft(dir, name) {
			return nil, &problem{503, "An interrupted draft save needs review. Check private draft storage."}
		}
	} else {
		// Read-only operations never modify or recover interrupted pending files.
		if pending, err := libraryChild(dir, draftsPending+name, false); !errors.Is(err, os.ErrNotExist) {
			if pending != nil {
				pending.Close()
			}
			return nil, &problem{503, "An interrupted draft save needs review. Check private draft storage."}
		}
	}
	q, old, err := readDraftQueue(dir, name)
	if errors.Is(err, syscall.ENOENT) {
		q = draftQueue{}
		old = nil
	} else if err != nil {
		return nil, draftsUnavailable
	}
	switch req.action {
	case "list":
		items := make([]draftSummary, 0, len(q.Drafts))
		for _, d := range q.Drafts {
			items = append(items, d.summary())
		}
		return map[string]any{"count": len(items), "limit": draftsMaxPerDoc, "items": items}, nil
	case "load":
		i := slices.IndexFunc(q.Drafts, func(d storedDraft) bool { return d.ID == req.draftID })
		if i < 0 {
			return nil, draftNotFound
		}
		return map[string]any{"draft": q.Drafts[i].detail()}, nil
	case "save":
		if len(q.Drafts) >= draftsMaxPerDoc {
			return nil, draftsFull
		}
		item := storedDraft{
			ID:      randomHex(16),
			Text:    req.text,
			Ink:     req.ink,
			Mode:    req.mode,
			Page:    req.page,
			SavedAt: validMillis(time.Now().UnixMilli()),
		}
		q.Drafts = append(draftList{item}, q.Drafts...)
		data, err := encodeDraftQueue(name, q)
		if err != nil || len(data) > draftsDocBytes {
			return nil, draftsFull
		}
		if old == nil || int64(len(data)) > old.Size() {
			if issue := draftsRoom(dir, name, int64(len(data))); issue != nil {
				return nil, issue
			}
		}
		if ctx.Err() != nil || replaceDraft(dir, name, old, data) != nil {
			return nil, draftsUnavailable
		}
		return map[string]any{"draft": item.summary(), "count": len(q.Drafts), "limit": draftsMaxPerDoc}, nil
	case "delete":
		i := slices.IndexFunc(q.Drafts, func(d storedDraft) bool { return d.ID == req.draftID })
		if i < 0 {
			return nil, draftNotFound
		}
		q.Drafts = slices.Delete(q.Drafts, i, i+1)
		if len(q.Drafts) == 0 {
			if old != nil && (!unchangedDraft(dir, name, old) || syscall.Unlinkat(int(dir.Fd()), name) != nil || dir.Sync() != nil) {
				return nil, draftsUnavailable
			}
			return map[string]any{"ok": true, "count": 0, "limit": draftsMaxPerDoc}, nil
		}
		data, err := encodeDraftQueue(name, q)
		if err != nil || len(data) > draftsDocBytes || ctx.Err() != nil || replaceDraft(dir, name, old, data) != nil {
			return nil, draftsUnavailable
		}
		return map[string]any{"ok": true, "count": len(q.Drafts), "limit": draftsMaxPerDoc}, nil
	case "clear":
		if old != nil && (!unchangedDraft(dir, name, old) || syscall.Unlinkat(int(dir.Fd()), name) != nil || dir.Sync() != nil) {
			return nil, draftsUnavailable
		}
		return map[string]any{"ok": true, "count": 0, "limit": draftsMaxPerDoc}, nil
	default:
		return nil, draftsUnavailable
	}
}

// Validate every draft record in the bounded directory before removing any file.
func purgeDrafts(path string) error {
	if _, err := os.Lstat(path); os.IsNotExist(err) {
		return nil
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errDraftFile
	}
	defer dir.Close()
	names, err := dir.Readdirnames(draftsMaxFiles + 2)
	if err != nil && err != io.EOF || len(names) > draftsMaxFiles+1 {
		return errDraftFile
	}
	known := make(map[string]os.FileInfo)
	var size, committed int64
	var count int
	for _, name := range names {
		_, st, err := readDraftQueue(dir, name)
		if err != nil {
			return errDraftFile
		}
		size += st.Size()
		if !strings.HasPrefix(name, draftsPending) {
			committed += st.Size()
			count++
		}
		if size > draftsTotalBytes+draftsDocBytes || committed > draftsTotalBytes || count > draftsMaxFiles {
			return errDraftFile
		}
		known[name] = st
	}
	for name, st := range known {
		if !unchangedDraft(dir, name, st) || syscall.Unlinkat(int(dir.Fd()), name) != nil {
			return errDraftFile
		}
	}
	owner, err := dir.Stat()
	current, lookup := os.Lstat(path)
	if err != nil || lookup != nil || !os.SameFile(owner, current) || dir.Sync() != nil {
		return errDraftFile
	}
	return syscall.Rmdir(path)
}
