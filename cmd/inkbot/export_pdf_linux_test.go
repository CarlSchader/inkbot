//go:build linux

package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func exportPost(b *bridge, body string, mutate func(*http.Request)) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/export-pdf", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:41234"
	r.Header.Set("Content-Type", "application/json; charset=UTF-8")
	r.Header.Set("X-InkBot-Export", "1")
	if mutate != nil {
		mutate(r)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

type fileSnapshot struct {
	hash  [sha256.Size]byte
	size  int64
	mtime time.Time
}

func snapshotDir(t *testing.T, root string) map[string]fileSnapshot {
	t.Helper()
	out := make(map[string]fileSnapshot)
	err := filepath.Walk(root, func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if info.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		raw, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		out[rel] = fileSnapshot{hash: sha256.Sum256(raw), size: info.Size(), mtime: info.ModTime()}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func assertSnapshotUnchanged(t *testing.T, root string, before map[string]fileSnapshot, allowNew bool) {
	t.Helper()
	after := snapshotDir(t, root)
	if !allowNew && len(after) != len(before) {
		t.Fatalf("unexpected file count change: before=%d after=%d", len(before), len(after))
	}
	for rel, orig := range before {
		cur, ok := after[rel]
		if !ok {
			t.Fatalf("existing file removed: %s", rel)
		}
		if cur.hash != orig.hash || cur.size != orig.size || !cur.mtime.Equal(orig.mtime) {
			t.Fatalf("existing file mutated: %s", rel)
		}
	}
}

func TestExportPDFHealthAndStrictGuards(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	b := &bridge{demo: true, session: randomHex(16)}

	// Without xochitl dir, exportPdf is absent on /health and endpoint rejects.
	r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
	r.Header.Set("X-InkBot-Export", "1")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	var health map[string]any
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil || health["exportPdf"] != nil {
		t.Fatalf("unexpected health without store: %d %s", w.Code, w.Body)
	}
	if w := exportPost(b, `{"session":"`+b.session+`","action":"preview","reply":"Hi"}`, nil); w.Code != 403 {
		t.Fatalf("expected 403 without store, got %d", w.Code)
	}

	// Symlinked xochitl dir must be rejected.
	xochitl := filepath.Join(home, defaultLibraryRoot)
	target := t.TempDir()
	if err := os.MkdirAll(filepath.Dir(xochitl), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, xochitl); err != nil {
		t.Fatal(err)
	}
	w = httptest.NewRecorder()
	b.ServeHTTP(w, r)
	health = nil
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil || health["exportPdf"] != nil {
		t.Fatalf("symlinked store offered exportPdf: %s", w.Body)
	}
	if err := os.Remove(xochitl); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(xochitl, 0700); err != nil {
		t.Fatal(err)
	}

	// Real xochitl dir offers exportPdf in demo mode too.
	w = httptest.NewRecorder()
	b.ServeHTTP(w, r)
	health = nil
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &health) != nil || health["exportPdf"] != true {
		t.Fatalf("expected exportPdf:true in demo mode, got %d %s", w.Code, w.Body)
	}

	validPreview := `{"session":"` + b.session + `","action":"preview","reply":"Hello"}`
	// Header / method / content-type / session guards.
	for _, tc := range []struct {
		name   string
		body   string
		mutate func(*http.Request)
		code   int
	}{
		{"get", validPreview, func(r *http.Request) { r.Method = "GET" }, 405},
		{"no-opt-header", validPreview, func(r *http.Request) { r.Header.Del("X-InkBot-Export") }, 403},
		{"bad-opt-header", validPreview, func(r *http.Request) { r.Header.Set("X-InkBot-Export", "2") }, 403},
		{"origin", validPreview, func(r *http.Request) { r.Header.Set("Origin", "http://127.0.0.1") }, 403},
		{"sec-fetch", validPreview, func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "same-origin") }, 403},
		{"auth", validPreview, func(r *http.Request) { r.Header.Set("Authorization", "Bearer x") }, 403},
		{"cookie", validPreview, func(r *http.Request) { r.Header.Set("Cookie", "a=1") }, 403},
		{"query", validPreview, func(r *http.Request) { r.URL.RawQuery = "a=1" }, 403},
		{"non-loopback", validPreview, func(r *http.Request) { r.RemoteAddr = "192.168.1.5:1234" }, 403},
		{"bad-ct", validPreview, func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") }, 415},
		{"wrong-session", `{"session":"wrong","action":"preview","reply":"Hello"}`, nil, 409},
		{"unknown-field", `{"session":"` + b.session + `","action":"preview","reply":"Hello","extra":1}`, nil, 400},
		{"dup-key", `{"session":"` + b.session + `","action":"preview","reply":"A","reply":"B"}`, nil, 400},
		{"empty-reply", `{"session":"` + b.session + `","action":"preview","reply":"   "}`, nil, 400},
		{"bad-source-id", `{"session":"` + b.session + `","action":"preview","reply":"Hi","sourceDocId":"../etc"}`, nil, 400},
		{"bad-ticket", `{"session":"` + b.session + `","action":"confirm","ticket":"short"}`, nil, 400},
		{"oversized", `{"session":"` + b.session + `","action":"preview","reply":"` + strings.Repeat("a", exportRequestBytes) + `"}`, nil, 413},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if w := exportPost(b, tc.body, tc.mutate); w.Code != tc.code {
				t.Fatalf("got %d (%s), want %d", w.Code, w.Body, tc.code)
			}
		})
	}
}

func TestExportPDFPreviewCancelConfirmAndZeroMutation(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	folderTop := fixtureUUID(10)
	folderSub := fixtureUUID(11)
	existingDoc := fixtureUUID(1)
	docMetadata(t, root, folderTop, "", "Research", "CollectionType")
	docMetadata(t, root, folderSub, folderTop, "Field", "CollectionType")
	docNotebook(t, root, existingDoc, folderSub, "Original Notebook", "Do not touch this page.")

	before := snapshotDir(t, root)
	b := &bridge{demo: true, session: randomHex(16)}

	// 1. Preview builds in memory with ZERO disk writes.
	reqBody := `{"session":"` + b.session + `","action":"preview","title":"Study Summary","question":"What is Carnot efficiency?","reply":"Carnot efficiency is 1 - T_c / T_h.","includeQuestion":true,"sourceDocId":"{` + strings.ToUpper(existingDoc) + `}"}`
	w := exportPost(b, reqBody, nil)
	if w.Code != 200 {
		t.Fatalf("preview failed: %d %s", w.Code, w.Body)
	}
	var prev struct {
		Ticket      string `json:"ticket"`
		Title       string `json:"title"`
		Pages       int    `json:"pages"`
		ByteSize    int    `json:"byteSize"`
		FolderLabel string `json:"folderLabel"`
		PreviewText string `json:"previewText"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &prev); err != nil {
		t.Fatal(err)
	}
	if !validExportTicket(prev.Ticket) || prev.Title != "Study Summary" || prev.Pages != 1 || prev.ByteSize <= 100 || prev.FolderLabel != "Research/Field" || !strings.Contains(prev.PreviewText, "Carnot efficiency") {
		t.Fatalf("unexpected preview payload: %+v", prev)
	}
	assertSnapshotUnchanged(t, root, before, false)

	// 2. Cancel discards ticket with ZERO disk writes; subsequent confirm returns 410.
	w = exportPost(b, `{"session":"`+b.session+`","action":"cancel","ticket":"`+prev.Ticket+`"}`, nil)
	if w.Code != 200 {
		t.Fatalf("cancel failed: %d %s", w.Code, w.Body)
	}
	assertSnapshotUnchanged(t, root, before, false)
	if w := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil); w.Code != 410 {
		t.Fatalf("canceled ticket was not invalidated: %d %s", w.Code, w.Body)
	}
	assertSnapshotUnchanged(t, root, before, false)

	// 3. Fresh preview -> Confirm creates brand-new UUID PDF without mutating any existing file.
	w = exportPost(b, reqBody, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &prev) != nil {
		t.Fatalf("second preview failed: %d %s", w.Code, w.Body)
	}
	w = exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil)
	if w.Code != 200 {
		t.Fatalf("confirm failed: %d %s", w.Code, w.Body)
	}
	var saved struct {
		DocID       string `json:"docId"`
		Title       string `json:"title"`
		Pages       int    `json:"pages"`
		ByteSize    int    `json:"byteSize"`
		FolderLabel string `json:"folderLabel"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &saved); err != nil {
		t.Fatal(err)
	}
	if localUUID(saved.DocID) != saved.DocID || saved.DocID == existingDoc || saved.Title != "Study Summary" || saved.Pages != 1 || saved.ByteSize != prev.ByteSize || saved.FolderLabel != "Research/Field" {
		t.Fatalf("unexpected confirm response: %+v", saved)
	}

	// Existing notebook and folder metadata are 100% untouched.
	assertSnapshotUnchanged(t, root, before, true)

	// Verify brand-new files exist with 0600 perms and valid PDF + xochitl JSON.
	for _, suffix := range []string{".pdf", ".content", ".metadata"} {
		p := filepath.Join(root, saved.DocID+suffix)
		info, err := os.Lstat(p)
		if err != nil {
			t.Fatalf("missing exported file %s: %v", suffix, err)
		}
		if !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
			t.Fatalf("unsafe mode for %s: %v", suffix, info.Mode())
		}
	}
	pdfBytes, err := os.ReadFile(filepath.Join(root, saved.DocID+".pdf"))
	if err != nil || len(pdfBytes) != saved.ByteSize {
		t.Fatalf("exported PDF size mismatch: %v len=%d", err, len(pdfBytes))
	}
	parseAndVerifyPDF14(t, pdfBytes)

	// Verify InkBot's own xochitl reader opens the exported PDF cleanly!
	dir, err := libraryDirectory(root)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	entry, ok := lookupDocument(context.Background(), dir, saved.DocID)
	if !ok || entry.name != "Study Summary" || entry.path != "Research/Field/Study Summary" {
		t.Fatalf("lookupDocument failed on exported PDF: ok=%v entry=%+v", ok, entry)
	}
	book, err := openSavedBook(dir, saved.DocID)
	if err != nil {
		t.Fatalf("openSavedBook failed on exported PDF: %v", err)
	}
	if book.kind != "pdf" || len(book.pages) != 1 || book.pages[0].physical != 1 {
		book.close()
		t.Fatalf("unexpected savedBook for exported PDF: kind=%s pages=%+v", book.kind, book.pages)
	}
	if helper := os.Getenv("INKBOT_TEST_PDF_HELPER"); helper != "" {
		pdfDoc, err := openPDFWithHelper(context.Background(), book.file, helper)
		if err != nil || pdfDoc.pageCount() != 1 {
			book.close()
			t.Fatalf("PDFium rejected disk-exported PDF: err=%v", err)
		}
		extracted, _, err := pdfDoc.readPage(context.Background(), 1, false)
		if err != nil || !strings.Contains(extracted, "Study Summary") || !strings.Contains(extracted, "Carnot efficiency") {
			book.close()
			t.Fatalf("PDFium text mismatch on disk-exported PDF: err=%v text=%q", err, extracted)
		}
	}
	book.close()

	// Verify metadata fields expected by xochitl.
	var meta map[string]any
	metaRaw, err := os.ReadFile(filepath.Join(root, saved.DocID+".metadata"))
	if err != nil || json.Unmarshal(metaRaw, &meta) != nil {
		t.Fatalf("bad metadata JSON: %v %s", err, metaRaw)
	}
	if meta["type"] != "DocumentType" || meta["visibleName"] != "Study Summary" || meta["parent"] != folderSub || meta["deleted"] != false {
		t.Fatalf("unexpected metadata: %+v", meta)
	}
	if lm, ok := meta["lastModified"].(string); !ok || len(lm) < 10 {
		t.Fatalf("unexpected lastModified: %#v", meta["lastModified"])
	}

	// 4. Single-use ticket: replaying confirm fails with 410 and writes nothing.
	afterSave := snapshotDir(t, root)
	if w := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil); w.Code != 410 {
		t.Fatalf("replayed ticket succeeded: %d %s", w.Code, w.Body)
	}
	assertSnapshotUnchanged(t, root, afterSave, false)

	// 5. Expiry invalidates ticket.
	w = exportPost(b, reqBody, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &prev) != nil {
		t.Fatal("preview for expiry failed")
	}
	b.exports.mu.Lock()
	b.exports.pending.expires = time.Now().Add(-time.Second)
	b.exports.mu.Unlock()
	if w := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil); w.Code != 410 {
		t.Fatalf("expired ticket accepted: %d %s", w.Code, w.Body)
	}

	// 6. Destination folder trashed between preview and confirm -> 410, zero writes.
	w = exportPost(b, reqBody, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &prev) != nil {
		t.Fatal("preview for folder-change failed")
	}
	docMetadata(t, root, folderSub, "trash", "Field", "CollectionType")
	if w := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil); w.Code != 410 {
		t.Fatalf("trashed destination folder accepted: %d %s", w.Code, w.Body)
	}

	// 7. Bridge close invalidates pending ticket and rejects new tickets.
	w = exportPost(b, `{"session":"`+b.session+`","action":"preview","reply":"Root note"}`, nil)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &prev) != nil || prev.FolderLabel != "My files" {
		t.Fatalf("root preview failed: %d %s", w.Code, w.Body)
	}
	b.close()
	if w := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil); w.Code != 410 {
		t.Fatalf("ticket survived bridge.close(): %d %s", w.Code, w.Body)
	}
}

func TestExportPDFExclusiveCreateRefusesExisting(t *testing.T) {
	root := t.TempDir()
	existing := filepath.Join(root, "existing.pdf")
	if err := os.WriteFile(existing, []byte("precious"), 0600); err != nil {
		t.Fatal(err)
	}
	dir, err := libraryDirectory(root)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	if err := createExclusiveExportFile(dir, "existing.pdf", []byte("overwrite")); err == nil {
		t.Fatalf("O_CREAT|O_EXCL overwrote existing file")
	}
	if raw, err := os.ReadFile(existing); err != nil || !bytes.Equal(raw, []byte("precious")) {
		t.Fatalf("existing file corrupted: %v %q", err, raw)
	}
	// Symlink target must also fail without touching target.
	outside := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(outside, []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(root, "link.pdf")); err != nil {
		t.Fatal(err)
	}
	if err := createExclusiveExportFile(dir, "link.pdf", []byte("bad")); err == nil {
		t.Fatalf("O_CREAT|O_EXCL followed symlink")
	}
	if raw, err := os.ReadFile(outside); err != nil || !bytes.Equal(raw, []byte("secret")) {
		t.Fatalf("symlink target mutated: %v %q", err, raw)
	}
}

func TestExportPDFConcurrentConfirmAndUpdateLock(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	b := &bridge{demo: true, session: randomHex(16)}

	// Preview once, then fire 8 concurrent confirms with the same ticket:
	// strictly ONE must succeed (200) and 7 must fail (410).
	w := exportPost(b, `{"session":"`+b.session+`","action":"preview","reply":"Concurrent safety check."}`, nil)
	if w.Code != 200 {
		t.Fatalf("preview failed: %d %s", w.Code, w.Body)
	}
	var prev struct {
		Ticket string `json:"ticket"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &prev); err != nil {
		t.Fatal(err)
	}
	var okCount, goneCount atomic.Int32
	var wg sync.WaitGroup
	start := make(chan struct{})
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			resp := exportPost(b, `{"session":"`+b.session+`","action":"confirm","ticket":"`+prev.Ticket+`"}`, nil)
			switch resp.Code {
			case 200:
				okCount.Add(1)
			case 410:
				goneCount.Add(1)
			default:
				t.Errorf("unexpected concurrent confirm status %d: %s", resp.Code, resp.Body)
			}
		}()
	}
	close(start)
	wg.Wait()
	if okCount.Load() != 1 || goneCount.Load() != 7 {
		t.Fatalf("expected 1 ok and 7 gone, got ok=%d gone=%d", okCount.Load(), goneCount.Load())
	}

	// While an update is installing, export-pdf returns 423 Locked.
	b.updates = &updateManager{state: "installing"}
	if w := exportPost(b, `{"session":"`+b.session+`","action":"preview","reply":"Blocked"}`, nil); w.Code != 423 {
		t.Fatalf("expected 423 during update install, got %d %s", w.Code, w.Body)
	}
}
