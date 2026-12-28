package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"regexp"
	"strings"
	"syscall"
	"unicode/utf8"
)

const historyPending = ".pending-"

var (
	historyFilename    = regexp.MustCompile(`^[a-f0-9]{64}\.json$`)
	errHistoryFile     = errors.New("unsafe or unrecognized history file")
	historyUnavailable = &problem{503, "Could not access local history. Check storage, permissions and free space."}
	historyFull        = &problem{507, "Local history is full. Copy unsaved replies before starting a new chat or freeing space."}
)

func (m *historyMessages) UnmarshalJSON(raw []byte) error {
	if err := decodeList(raw, (*[]message)(m), 2*historyPairs); err != nil {
		return err
	}
	if *m == nil {
		*m = historyMessages{} // the disabled marker must round-trip as [], not null
	}
	return nil
}

// Checksum binds a canonical record to its opaque filename and detects
// corruption or a misplaced file. It is not encryption or authentication.
func historyChecksum(name string, body []byte) string {
	h := sha256.New()
	io.WriteString(h, name)
	h.Write(body)
	return hex.EncodeToString(h.Sum(nil))
}

func encodeHistory(name string, thread historyThread) ([]byte, error) {
	body, err := json.Marshal(thread)
	if err != nil {
		return nil, errHistoryFile
	}
	return json.Marshal(struct {
		Format   string          `json:"format"`
		Checksum string          `json:"checksum"`
		Thread   json.RawMessage `json:"thread"`
	}{"inkbot-history-v1", historyChecksum(name, body), body})
}

func decodeHistoryFile(name string, raw []byte) (historyThread, error) {
	var file struct {
		Thread historyThread `json:"thread"`
	}
	if !utf8.Valid(raw) || json.Unmarshal(raw, &file) != nil {
		return historyThread{}, errHistoryFile
	}
	t := file.Thread
	if !validRequestID(t.Revision) || t.Messages == nil || t.Remember != (len(t.Messages) > 0) || !validHistoryContent(t.Messages) {
		return historyThread{}, errHistoryFile
	}
	// Exact reconstruction also rejects extra fields, duplicates and unknown
	// layouts. They must never be silently overwritten or purged.
	canonical, err := encodeHistory(name, t)
	if err != nil || !bytes.Equal(canonical, raw) {
		return historyThread{}, errHistoryFile
	}
	return t, nil
}

func lockHistory(path string, owner os.FileInfo) (*os.File, error) {
	dir, err := libraryDirectory(path)
	if err != nil {
		return nil, err
	}
	info, err := dir.Stat()
	if err != nil || info.Mode() != os.ModeDir|0700 || info.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) ||
		(owner != nil && !os.SameFile(owner, info)) || syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		dir.Close()
		return nil, errHistoryFile
	}
	return dir, nil
}

func openHistory(dir *os.File, name string) (*os.File, os.FileInfo, error) {
	if !historyFilename.MatchString(strings.TrimPrefix(name, historyPending)) {
		return nil, nil, errHistoryFile
	}
	f, err := libraryChild(dir, name, false)
	if err != nil {
		return nil, nil, err
	}
	st, err := f.Stat()
	if err != nil || !privateProfileFile(st) || st.Size() > historyThreadBytes {
		f.Close()
		return nil, nil, errHistoryFile
	}
	return f, st, nil
}

func readHistoryCollection(dir *os.File, name string) (historyCollection, os.FileInfo, error) {
	f, st, err := openHistory(dir, name)
	if err != nil {
		return historyCollection{}, nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, st.Size()+1))
	if err != nil || int64(len(data)) != st.Size() {
		return historyCollection{}, nil, errHistoryFile
	}
	collection, err := decodeCollection(strings.TrimPrefix(name, historyPending), data, st.ModTime().UnixMilli())
	return collection, st, err
}

func unchangedHistory(dir *os.File, name string, old os.FileInfo) bool {
	f, info, err := openHistory(dir, name)
	if err != nil {
		return old == nil && errors.Is(err, syscall.ENOENT)
	}
	f.Close()
	return old != nil && os.SameFile(old, info) && old.Size() == info.Size() && old.ModTime().Equal(info.ModTime())
}

// An interrupted replacement must never be replayed. With the directory
// locked, discard only a complete, checksum-bound orphan for this thread.
// Preserve an unrecognizable partial write for manual review; its presence
// must not prevent normal use of another document.
func recoverHistory(dir *os.File, name string) bool {
	pending := historyPending + name
	_, st, err := readHistoryCollection(dir, pending)
	if errors.Is(err, syscall.ENOENT) {
		return true
	}
	return err == nil && unchangedHistory(dir, pending, st) && syscall.Unlinkat(int(dir.Fd()), pending) == nil && dir.Sync() == nil
}

// Only stat neighboring records; never read another chat to calculate space.
// No cross-document eviction, even when a different provider fills the store.
func historyRoom(dir *os.File, name string, projected int64) *problem {
	names, err := dir.Readdirnames(historyMaxFiles + 1)
	if err != nil && err != io.EOF {
		return historyUnavailable
	}
	if len(names) > historyMaxFiles {
		return historyFull
	}
	count := 1
	for _, entry := range names {
		if entry == name {
			continue
		}
		f, info, err := openHistory(dir, entry)
		if err != nil {
			return historyUnavailable
		}
		f.Close()
		count++
		projected += info.Size()
		if count > historyMaxFiles || projected > historyTotalBytes {
			return historyFull
		}
	}
	return nil
}

func replaceHistory(dir *os.File, name string, old os.FileInfo, data []byte) error {
	parent := int(dir.Fd())
	pending := historyPending + name
	fd, err := syscall.Openat(parent, pending, syscall.O_EXCL|syscall.O_CREAT|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_WRONLY, 0600)
	if err != nil {
		return errHistoryFile
	}
	f := os.NewFile(uintptr(fd), pending)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	info, statErr := f.Stat()
	closeErr := f.Close()
	if statErr != nil || !privateProfileFile(info) || !unchangedHistory(dir, pending, info) {
		return errHistoryFile
	}
	if err != nil || closeErr != nil || !unchangedHistory(dir, name, old) || syscall.Renameat(parent, pending, parent, name) != nil {
		syscall.Unlinkat(parent, pending)
		return errHistoryFile
	}
	return dir.Sync()
}

func (s *historyStore) emptyRevision(name string, rotate bool) string {
	for i := range s.empty {
		if s.empty[i].name == name {
			if rotate {
				s.empty[i].revision = randomHex(16)
			}
			return s.empty[i].revision
		}
	}
	entry := &s.empty[s.next]
	s.next = (s.next + 1) % len(s.empty)
	entry.name, entry.revision = name, randomHex(16)
	return entry.revision
}

// The bridge holds s.mu and has verified the active profile.
func (s *historyStore) apply(ctx context.Context, q historyRequest) (any, *problem) {
	if s.closed || ctx.Err() != nil {
		return nil, historyUnavailable
	}
	dir, err := lockHistory(s.path, s.owner)
	if err != nil {
		return nil, historyUnavailable
	}
	defer dir.Close()
	if q.browsing {
		return s.browse(ctx, dir, q)
	}
	name := historyDigest(s.scope, q.id) + ".json"
	if !recoverHistory(dir, name) {
		return nil, &problem{503, "An interrupted chat save needs review. Check private history storage."}
	}
	c, old, err := readHistoryCollection(dir, name)
	if errors.Is(err, syscall.ENOENT) {
		c = historyCollection{Remember: true, Revision: s.emptyRevision(name, false), legacy: true}
	} else if err != nil {
		return nil, historyUnavailable
	}
	if q.action == "load" {
		return c.response(q), nil
	}
	if issue := c.change(name, q); issue != nil {
		return nil, issue
	}
	if ctx.Err() != nil {
		return nil, historyUnavailable
	}
	if c.Remember && len(c.Threads) == 0 {
		// No file for a new document, the last deletion or a re-enabled
		// empty collection. A blank active ID alone does not clear old chats.
		if old != nil && (!unchangedHistory(dir, name, old) || syscall.Unlinkat(int(dir.Fd()), name) != nil || dir.Sync() != nil) {
			return nil, historyUnavailable
		}
		c.Revision = s.emptyRevision(name, true)
		return c.response(q), nil
	}
	c.Revision = randomHex(16)
	data, issue := c.bounded(name, q)
	if issue != nil {
		return nil, issue
	}
	if old == nil || int64(len(data)) > old.Size() {
		if issue := historyRoom(dir, name, int64(len(data))); issue != nil {
			return nil, issue
		}
	}
	if ctx.Err() != nil || replaceHistory(dir, name, old, data) != nil {
		return nil, historyUnavailable
	}
	if old == nil {
		s.emptyRevision(name, true)
	}
	return c.response(q), nil
}

// Explicit all-account purge after stopping InkBot. Validate the entire
// bounded directory before removing even one file. Never recurse or use a
// provider configuration to identify a thread from an older account.
func purgeHistory(path string) error {
	if _, err := os.Lstat(path); os.IsNotExist(err) {
		return nil
	}
	dir, err := lockHistory(path, nil)
	if err != nil {
		return errHistoryFile
	}
	defer dir.Close()
	// A crash may leave one temporary replacement beyond the normal quota.
	names, err := dir.Readdirnames(historyMaxFiles + 2)
	if err != nil && err != io.EOF || len(names) > historyMaxFiles+1 {
		return errHistoryFile
	}
	known := make(map[string]os.FileInfo)
	var size, committed int64
	var count int
	for _, name := range names {
		_, st, err := readHistoryCollection(dir, name)
		if err != nil {
			return errHistoryFile
		}
		size += st.Size()
		if !strings.HasPrefix(name, historyPending) {
			committed += st.Size()
			count++
		}
		if size > historyTotalBytes+historyThreadBytes || committed > historyTotalBytes || count > historyMaxFiles {
			return errHistoryFile
		}
		known[name] = st
	}
	for name, st := range known {
		if !unchangedHistory(dir, name, st) || syscall.Unlinkat(int(dir.Fd()), name) != nil {
			return errHistoryFile
		}
	}
	owner, err := dir.Stat()
	current, lookup := os.Lstat(path)
	if err != nil || lookup != nil || !os.SameFile(owner, current) || dir.Sync() != nil {
		return errHistoryFile
	}
	return syscall.Rmdir(path)
}
