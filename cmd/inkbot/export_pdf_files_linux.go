//go:build linux

package main

import (
	"context"
	"errors"
	"net/http"
	"os"
	"runtime"
	"strings"
	"syscall"
	"time"
)

func exportNameUnused(dir *os.File, id string) bool {
	for _, name := range []string{id + ".pdf", id + ".content", id + ".metadata", id} {
		// Probe both non-directory and directory entries without following symlinks.
		fd, err := syscall.Openat(int(dir.Fd()), name, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_NONBLOCK|syscall.O_NOCTTY, 0)
		runtime.KeepAlive(dir)
		if err == nil {
			_ = syscall.Close(fd)
			return false
		}
		if !errors.Is(err, syscall.ENOENT) {
			return false
		}
	}
	return true
}

func createExclusiveExportFile(dir *os.File, name string, data []byte) error {
	if name == "" || name == "." || name == ".." || strings.Contains(name, "/") {
		return os.ErrInvalid
	}
	parent := int(dir.Fd())
	fd, err := syscall.Openat(parent, name, syscall.O_CREAT|syscall.O_EXCL|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_WRONLY, 0600)
	runtime.KeepAlive(dir)
	if err != nil {
		return err
	}
	f := os.NewFile(uintptr(fd), name)
	_, writeErr := f.Write(data)
	var syncErr error
	if writeErr == nil {
		syncErr = f.Sync()
	}
	info, statErr := f.Stat()
	closeErr := f.Close()
	if writeErr != nil || syncErr != nil || closeErr != nil || statErr != nil ||
		!info.Mode().IsRegular() || info.Sys().(*syscall.Stat_t).Nlink != 1 {
		_ = syscall.Unlinkat(parent, name)
		runtime.KeepAlive(dir)
		return os.ErrInvalid
	}
	return nil
}

// Atomically create a brand-new standalone PDF document in the xochitl store
// using O_CREAT|O_EXCL. Never modifies or overwrites any existing document.
func commitExportPDF(ctx context.Context, ticket *exportTicket) (string, *problem) {
	if ticket == nil || ctx.Err() != nil || !time.Now().Before(ticket.expires) {
		return "", exportStale
	}
	dir, err := libraryDirectory(ticket.root)
	if err != nil {
		return "", exportUnavailable
	}
	defer dir.Close()
	st, err := dir.Stat()
	if err != nil || !os.SameFile(ticket.owner, st) {
		return "", exportStale
	}
	if ticket.parent != "" {
		label, ok := resolveCollectionPath(ctx, dir, ticket.parent)
		if !ok || label != ticket.folderLabel {
			return "", &problem{http.StatusGone, "Destination folder changed. Preview again before saving."}
		}
	}
	contentData, err := buildXochitlPDFContent(ticket.pages, len(ticket.pdf))
	if err != nil {
		return "", exportUnavailable
	}
	metadataData, err := buildXochitlPDFMetadata(ticket.title, ticket.parent, time.Now())
	if err != nil {
		return "", exportUnavailable
	}

	// Retry only if a fresh random UUIDv4 ever collides with an existing name.
	for attempt := 0; attempt < 3; attempt++ {
		if ctx.Err() != nil {
			return "", exportUnavailable
		}
		id, err := newUUIDv4()
		if err != nil || localUUID(id) != id {
			return "", exportUnavailable
		}
		if !exportNameUnused(dir, id) {
			continue
		}
		var created []string
		cleanup := func() {
			parent := int(dir.Fd())
			for i := len(created) - 1; i >= 0; i-- {
				_ = syscall.Unlinkat(parent, created[i])
			}
			runtime.KeepAlive(dir)
			_ = dir.Sync()
		}
		// Write .pdf and .content first, then .metadata last so xochitl never
		// observes an incomplete document record.
		pdfName := id + ".pdf"
		if err := createExclusiveExportFile(dir, pdfName, ticket.pdf); err != nil {
			if errors.Is(err, syscall.EEXIST) {
				continue
			}
			return "", exportUnavailable
		}
		created = append(created, pdfName)

		contentName := id + ".content"
		if err := createExclusiveExportFile(dir, contentName, contentData); err != nil {
			cleanup()
			if errors.Is(err, syscall.EEXIST) {
				continue
			}
			return "", exportUnavailable
		}
		created = append(created, contentName)

		metaName := id + ".metadata"
		if err := createExclusiveExportFile(dir, metaName, metadataData); err != nil {
			cleanup()
			if errors.Is(err, syscall.EEXIST) {
				continue
			}
			return "", exportUnavailable
		}
		created = append(created, metaName)

		if err := dir.Sync(); err != nil {
			cleanup()
			return "", exportUnavailable
		}
		return id, nil
	}
	return "", exportUnavailable
}
