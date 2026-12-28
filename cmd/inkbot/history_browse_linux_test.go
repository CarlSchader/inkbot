//go:build linux

package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"
)

func browseCall(t *testing.T, b *bridge, id, action string, fields map[string]any, status int, dst any) {
	t.Helper()
	body := map[string]any{"action": action, "session": b.session, "id": id, "threads": true}
	for k, v := range fields {
		body[k] = v
	}
	data, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	b.ServeHTTP(w, threadRequest(data))
	if w.Code != status || w.Header().Get("Cache-Control") != "no-store" || (dst != nil && json.Unmarshal(w.Body.Bytes(), dst) != nil) {
		t.Fatalf("%s expected %d, got %d or invalid reply", action, status, w.Code)
	}
	for _, private := range []string{id, historyDocA, historyDocB, b.history.scope, b.session, "PRIVATE", ".metadata", ".json"} {
		if strings.Contains(w.Body.String(), private) {
			t.Fatal("history response exposed a private identifier, path or unrelated record")
		}
	}
}

type browseReply[T any] struct {
	Items         []T
	More, Partial bool
}

func browseRows[T any](t *testing.T, b *bridge, action string, fields map[string]any) browseReply[T] {
	t.Helper()
	var out browseReply[T]
	browseCall(t, b, historyDocA, action, fields, 200, &out)
	if out.Items == nil || len(out.Items) > browseBatch {
		t.Fatal("unbounded or null list")
	}
	return out
}

func browseFixture(t *testing.T, b *bridge, id string, chats ...storedChat) {
	t.Helper()
	path := threadPath(b, id)
	raw, err := encodeCollection(filepath.Base(path), historyCollection{
		Remember: true, Revision: randomHex(16), Active: chats[0].ID, Threads: chats,
	})
	if err != nil || os.WriteFile(path, raw, 0600) != nil {
		t.Fatal("bad collection fixture")
	}
}

func browseChatFixture(text string, updated int64, pages ...historyPage) storedChat {
	return storedChat{ID: randomHex(16), Updated: updated, Messages: threadPair(text), Pages: pages}
}

// Visibility filtering must not mean opening everyone's files and merely
// hiding unwanted rows in the response. Watch the actual inodes for reads.
func forbidBrowseOpens(t *testing.T, paths ...string) func() {
	t.Helper()
	fd, err := syscall.InotifyInit1(syscall.IN_NONBLOCK | syscall.IN_CLOEXEC)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { syscall.Close(fd) })
	for _, p := range paths {
		if _, err := syscall.InotifyAddWatch(fd, p, syscall.IN_OPEN); err != nil {
			t.Fatal(err)
		}
	}
	return func() {
		t.Helper()
		var buf [4096]byte
		if _, err := syscall.Read(fd, buf[:]); err != syscall.EAGAIN {
			t.Fatal("browse opened unrelated metadata, provider history or saved page content")
		}
	}
}

func TestHistoryBrowseScopeAndPreview(t *testing.T) {
	dir := threadDir(t)
	root := filepath.Join(os.Getenv("HOME"), defaultLibraryRoot)
	b := threadBridge(t, dir, &bridge{demo: true})
	other := threadBridge(t, dir, &bridge{completions: newCompletionsClient(threadProfile())})
	foreign, disabled, unrelated := fixtureUUID(30), fixtureUUID(31), fixtureUUID(32)
	for n, id := range []string{historyDocA, historyDocB} {
		parent := fixtureUUID(n + 1)
		docMetadata(t, root, parent, "", []string{"Work", "Older"}[n], "CollectionType")
		docMetadata(t, root, id, parent, "Same\nname", "DocumentType")
	}
	for _, id := range []string{foreign, disabled, unrelated} {
		docMetadata(t, root, id, "", "PRIVATE title", "DocumentType")
	}
	browseFixture(t, b, historyDocA, browseChatFixture("current", 1000))
	browseFixture(t, other, historyDocA, browseChatFixture("PRIVATE same document", 2000))
	browseFixture(t, other, foreign, browseChatFixture("PRIVATE other document", 3000))
	threadCall(t, b, disabled, "disable", loadThread(t, b, disabled).Revision, nil)
	// A genuine v1 legacy chat must stay available, but without invented pages.
	threadCall(t, b, historyDocB, "append", loadThread(t, b, historyDocB).Revision, threadPair("from B"))
	path := threadPath(b, historyDocB)
	stamp := time.UnixMilli(11223344000)
	if err := os.Chtimes(path, stamp, stamp); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	forbidden := []string{threadPath(other, historyDocA), threadPath(other, foreign), filepath.Join(root, foreign+".metadata"), filepath.Join(root, disabled+".metadata"), filepath.Join(root, unrelated+".metadata")}
	for _, suffix := range []string{".content", ".pdf", ".epub", "/page.rm"} {
		docWrite(t, root, historyDocB+suffix, []byte("PRIVATE page"))
		forbidden = append(forbidden, filepath.Join(root, historyDocB+suffix))
	}
	never := forbidBrowseOpens(t, forbidden...)
	local := forbidBrowseOpens(t, path, filepath.Join(root, historyDocB+".metadata"))
	current := browseRows[browseChat](t, b, "list", map[string]any{"view": "current"})
	if len(current.Items) != 1 || !current.Items[0].Current || !current.Items[0].Active {
		t.Fatal("wrong active chat")
	}
	local()
	all := browseRows[browseChat](t, b, "list", map[string]any{"view": "all"})
	if all.Partial || all.More || len(all.Items) != 2 || all.Items[1].Thread != current.Items[0].Thread || all.Items[1].Title != "Same name · Work" {
		t.Fatal("all did not restrict to the active profile")
	}
	r := all.Items[0]
	if r.Active || r.Current || r.Updated != stamp.UnixMilli() || r.Preview != "from B" || r.Title != "Same name · Older" || r.Page != 0 || !validRequestID(r.Document) {
		t.Fatal("bad cross-document summary")
	}
	docs := browseRows[browseDocument](t, b, "documents", nil)
	if len(docs.Items) != 2 || docs.Items[0].Document != r.Document || docs.Items[0].Document == docs.Items[1].Document || docs.Items[0].Title != r.Title || docs.Items[1].Title != all.Items[1].Title || docs.Items[1].Count != 1 {
		t.Fatal("same-title documents merged or misattributed")
	}
	selected := browseRows[browseChat](t, b, "list", map[string]any{"view": "document", "document": r.Document})
	bare := r
	bare.Title = "Same name"
	if !reflect.DeepEqual(selected.Items, []browseChat{bare}) {
		t.Fatal("selected by title or returned unrelated chat")
	}
	fields := map[string]any{"document": r.Document, "thread": r.Thread, "revision": r.Revision}
	var preview struct {
		Current                    bool
		Document, Thread, Revision string
		Messages                   []message
	}
	browseCall(t, b, historyDocA, "preview", fields, 200, &preview)
	if preview.Current || preview.Document != r.Document || preview.Thread != r.Thread || preview.Revision != r.Revision || !reflect.DeepEqual(preview.Messages, threadPair("from B")) {
		t.Fatal("lost read-only preview")
	}
	for _, action := range []string{"delete", "resume"} {
		browseCall(t, b, historyDocA, action, fields, 400, nil)
		browseCall(t, b, historyDocA, action, map[string]any{"thread": r.Thread, "revision": current.Items[0].Revision}, 410, nil)
	}
	never()
	newSession := threadBridge(t, dir, &bridge{demo: true})
	browseCall(t, newSession, historyDocA, "preview", fields, 410, nil)
	browseCall(t, other, historyDocA, "preview", fields, 410, nil)
	browseCall(t, b, historyDocB, "preview", fields, 410, nil)
	if raw, err := os.ReadFile(path); err != nil || !bytes.Equal(before, raw) {
		t.Fatal("preview changed a legacy file")
	}
	if err := os.Remove(filepath.Join(root, historyDocB+".metadata")); err != nil {
		t.Fatal(err)
	}
	browseCall(t, b, historyDocA, "preview", fields, 410, nil)
	var own browseReply[browseChat]
	browseCall(t, b, historyDocB, "list", map[string]any{"view": "current"}, 200, &own)
	if len(own.Items) != 1 || own.Items[0].Title != "Current document" || !own.Items[0].Current {
		t.Fatal("lost direct history when metadata unavailable")
	}
	fields["document"] = own.Items[0].Document
	if got := loadThread(t, b, historyDocB); got.Revision != r.Revision {
		t.Fatal("a read mutated the revision")
	}
	threadCall(t, b, historyDocB, "append", r.Revision, threadPair("replacement"))
	browseCall(t, b, historyDocB, "preview", fields, 410, nil)
}

func TestHistoryBrowseNameCollisionsAcrossBatches(t *testing.T) {
	dir := threadDir(t)
	root := filepath.Join(os.Getenv("HOME"), defaultLibraryRoot)
	b := threadBridge(t, dir, &bridge{demo: true})
	for i := 1; i <= browseBatch+1; i++ {
		id := fixtureUUID(i)
		docMetadata(t, root, id, "", "Notes", "DocumentType")
		browseFixture(t, b, id, browseChatFixture("question", int64(i)), browseChatFixture("second", 1))
	}
	labels := map[string]string{}
	seen := map[string]bool{}
	for offset := 0; offset <= browseBatch; offset += browseBatch {
		batch := browseRows[browseDocument](t, b, "documents", map[string]any{"offset": offset})
		if batch.Partial || batch.More != (offset == 0) {
			t.Fatal("unexpected document page")
		}
		for _, doc := range batch.Items {
			if doc.Count != 2 || !strings.HasPrefix(doc.Title, "Notes") || seen[doc.Title] || labels[doc.Document] != "" {
				t.Fatal("missing source-level name disambiguation")
			}
			seen[doc.Title] = true
			labels[doc.Document] = doc.Title
		}
	}
	if len(labels) != browseBatch+1 {
		t.Fatal("lost a document")
	}
	for offset := 0; offset < 2*len(labels); offset += browseBatch {
		batch := browseRows[browseChat](t, b, "list", map[string]any{"view": "all", "offset": offset})
		for _, row := range batch.Items {
			if row.Title != labels[row.Document] {
				t.Fatal("label changed across chat rows, filters or pagination")
			}
		}
	}
}

func TestHistoryBrowsePageGroups(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	name := filepath.Base(threadPath(b, historyDocA))
	page := func(number, id int) historyPage { return historyPage{number, historyPageKey(name, fixtureUUID(id))} }
	a := browseChatFixture("A", 2000, page(3, 3), page(5, 5), page(5, 6))
	c := browseChatFixture("B", 2000, page(5, 5))
	unknown := browseChatFixture("", 1000)
	unknown.Messages[0].Ink = &ink{Width: 1440, Height: 720, Strokes: []stroke{{{1, 2}, {3, 4}}}}
	browseFixture(t, b, historyDocA, c, a, unknown)
	pages := browseRows[browsePage](t, b, "pages", nil)
	if !reflect.DeepEqual(pages.Items, []browsePage{{0, 1, 1000}, {3, 1, 2000}, {5, 2, 2000}}) {
		t.Fatal("incorrect deduplication or unknown group")
	}
	for _, tc := range []struct {
		number, id int
		previews   string
	}{
		{3, 0, "A"}, {5, 0, "B,A"}, {5, 5, "B,A"}, {5, 6, "A"}, {5, 42, ""}, {19, 3, "A"}, {19, 0, ""}, {0, 0, "Ink question"},
	} {
		fields := map[string]any{"view": "page", "page": tc.number}
		if tc.id > 0 {
			fields["pageId"] = "{" + strings.ToUpper(fixtureUUID(tc.id)) + "}"
		}
		rows := browseRows[browseChat](t, b, "list", fields)
		var got []string
		for _, r := range rows.Items {
			got = append(got, r.Preview)
			if r.Active != (r.Thread == c.ID) {
				t.Fatal("wrong active marker")
			}
		}
		if strings.Join(got, ",") != tc.previews {
			t.Fatalf("wrong page results for number %d key %d", tc.number, tc.id)
		}
	}
}

func TestHistoryBrowsePagingAndInvalidFields(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	var chats []storedChat
	for i := 0; i < 32; i++ {
		chats = append(chats, browseChatFixture(fmt.Sprintf("%02d\n\u202e %s %s", i, historyDocA, strings.Repeat("木", 150)), int64(1000+i)))
	}
	browseFixture(t, b, historyDocA, chats...)
	for offset := 0; offset <= 32; offset += browseBatch {
		rows := browseRows[browseChat](t, b, "list", map[string]any{"view": "current", "offset": offset})
		if rows.More != (offset == 0) || rows.Partial || len(rows.Items) != min(32-offset, browseBatch) {
			t.Fatal("bad pagination bounds")
		}
		for i, r := range rows.Items {
			if r.Thread != chats[31-offset-i].ID || strings.ContainsAny(r.Preview, "\n\u202e") || !utf8.ValidString(r.Preview) || utf8.RuneCountInString(r.Preview) > 96 || !strings.HasSuffix(r.Preview, "…") {
				t.Fatal("bad preview ordering or sanitization")
			}
		}
	}
	for _, fields := range []map[string]any{
		nil, {"view": "foo"}, {"view": "all", "document": historyDocB}, {"view": "document", "document": "../private"}, {"view": "document", "document": historyDocB},
		{"view": "page", "page": nil}, {"view": "page", "page": 0, "pageId": fixtureUUID(2)}, {"view": "page", "page": 1, "pageId": "00000000-0000-0000-0000-000000000000"}, {"view": "page", "page": historyLastPage + 1},
		{"view": "all", "offset": -1}, {"view": "current", "offset": nil}, {"view": "all", "offset": 1e10}, {"view": "current", "messages": threadPair("unexpected")}, {"view": "current", "threads": false},
	} {
		browseCall(t, b, historyDocA, "list", fields, 400, nil)
	}
	for _, action := range []string{"documents", "pages", "preview"} {
		browseCall(t, b, historyDocA, action, map[string]any{"id": historyDocA, "view": "current"}, 400, nil)
	}
	browseCall(t, b, historyDocA, "preview", map[string]any{"document": randomHex(16), "thread": randomHex(16), "revision": randomHex(16)}, 410, nil)
}

func TestHistoryBrowseUntrustedLibrary(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	root := filepath.Join(os.Getenv("HOME"), defaultLibraryRoot)
	browseFixture(t, b, historyDocA, browseChatFixture("open document", 123))
	for i, flag := range []string{"hidden", "isHidden", "archived", "trashed", "deleted", "isCloudOnly"} {
		for j, kind := range []string{"CollectionType", "DocumentType"} {
			doc := fixtureUUID(100 + i*2 + j)
			id := doc
			if kind == "CollectionType" {
				id = fixtureUUID(i + 1)
				docMetadata(t, root, doc, id, "PRIVATE child", "DocumentType")
			}
			docWrite(t, root, id+".metadata", []byte(fmt.Sprintf(`{"type":%q,"visibleName":"PRIVATE hidden",%q:true}`, kind, flag)))
			browseFixture(t, b, doc, browseChatFixture("PRIVATE chat", 222))
		}
	}
	docMetadata(t, root, historyDocB, "", "PRIVATE pending", "DocumentType")
	browseFixture(t, b, historyDocB, browseChatFixture("PRIVATE pending", 111))
	pending := filepath.Join(dir, historyPending+filepath.Base(threadPath(b, historyDocB)))
	if err := os.WriteFile(pending, []byte("incomplete"), 0600); err != nil {
		t.Fatal(err)
	}
	id := fixtureUUID(888)
	browseFixture(t, b, id, browseChatFixture("PRIVATE link", 222))
	if err := os.Symlink(filepath.Join(root, historyDocB+".metadata"), filepath.Join(root, id+".metadata")); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		rows := browseRows[browseChat](t, b, "list", map[string]any{"view": "all"})
		if len(rows.Items) != 1 || !rows.Items[0].Current || !rows.Partial {
			t.Fatal("expected only current, marked partial")
		}
		if i == 0 {
			for n := 0; n < historyMaxFiles+1; n++ {
				docWrite(t, dir, fmt.Sprintf("orphan-%04d", n), []byte("unknown"))
			}
		}
	}
	if data, err := os.ReadFile(pending); err != nil || string(data) != "incomplete" {
		t.Fatal("browse repaired a file")
	}
}
