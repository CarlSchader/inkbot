package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// A valid v1 file can be so close to the old byte limit that even the new
// envelope is too large. No conversion may silently pay for that overhead
// with older messages or leave a different active conversation on disk.
func TestHistoryMigrationLimit(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	path := threadPath(b, historyDocA)
	name := filepath.Base(path)
	v1 := historyThread{Remember: true, Revision: randomHex(16)}
	for range 10 {
		pair := threadPair("old")
		pair[1].Text = strings.Repeat("<", maxReplyBytes)
		v1.Messages = append(v1.Messages, pair...)
	}
	v1.Messages = append(v1.Messages, threadPair("last")...)
	base, _ := encodeHistory(name, v1)
	remaining := historyThreadBytes - len(base)
	v1.Messages[len(v1.Messages)-1].Text += strings.Repeat("<", remaining/6) + strings.Repeat("x", remaining%6)
	original, err := encodeHistory(name, v1)
	if err != nil || len(original) != historyThreadBytes || !validHistoryContent(v1.Messages) || os.WriteFile(path, original, 0600) != nil {
		t.Fatal("invalid migration fixture")
	}
	load := func() collectionState { return collectionCall(t, b, "load", collectionState{}, nil) }
	h := load()
	for _, action := range []string{"resume", "new", "append"} {
		fields := map[string]any{"revision": h.Revision, "thread": h.Thread}
		if action == "append" {
			fields["messages"] = threadPair("too much")
		}
		checkResponse(t, collectionPost(b, historyDocA, action, fields), 507, "full")
		if now, err := os.ReadFile(path); err != nil || !bytes.Equal(now, original) || !reflect.DeepEqual(load(), h) {
			t.Fatal("migration changed old bytes, revision or active context")
		}
	}
	collectionCall(t, b, "delete", h, nil) // explicit deletion must still be possible
	if _, err := os.Lstat(path); !os.IsNotExist(err) {
		t.Fatal("could not remove full history")
	}
}

func TestHistoryCollectionCaps(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	path := threadPath(b, historyDocA)
	name := filepath.Base(path)
	c := historyCollection{Remember: true, Revision: randomHex(16)}
	for i := range historyMaxChats {
		c.Threads = append(c.Threads, storedChat{ID: randomHex(16), Messages: threadPair(fmt.Sprint(i))})
	}
	c.Active = c.Threads[0].ID
	for i := range historyPageLimit {
		c.Threads[0].Pages = append(c.Threads[0].Pages, historyPage{Number: i + 1})
	}
	original, err := encodeCollection(name, c)
	if err != nil || os.WriteFile(path, original, 0600) != nil {
		t.Fatal("fixture")
	}
	h := collectionCall(t, b, "load", collectionState{}, nil)
	for _, action := range []string{"new", "append"} {
		fields := map[string]any{"revision": h.Revision, "thread": h.Thread}
		if action == "append" {
			fields["messages"] = threadPair("too many pages")
			fields["page"] = historyPageLimit + 1
		}
		checkResponse(t, collectionPost(b, historyDocA, action, fields), 507, "")
		if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, original) {
			t.Fatal("quota evicted another thread or page")
		}
	}
	h = collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("same page"), "page": 1})
	if current := currentCollection(t, b); !reflect.DeepEqual(current.Threads[1:], c.Threads[1:]) || len(current.Threads[0].Pages) != historyPageLimit {
		t.Fatal("changed siblings or duplicated a page")
	}
	h.Thread = c.Threads[1].ID
	h = collectionCall(t, b, "delete", h, nil)
	if h.Thread != c.Active {
		t.Fatal("lost the active thread when freeing space")
	}
	// The tag limit still applies even though a different chat was deleted.
	checkResponse(t, collectionPost(b, historyDocA, "append", map[string]any{"thread": h.Thread, "revision": h.Revision, "messages": threadPair("unsaved"), "page": historyPageLimit + 1}), 507, "full")
	h = collectionCall(t, b, "new", h, nil)
	collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("after explicit deletion"), "page": historyPageLimit + 1})
}

func TestHistoryCollectionRetryAfterDelete(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	path := threadPath(b, historyDocA)
	big := threadPair("large")
	big[1].Text = strings.Repeat("<", maxReplyBytes)
	active, archive := randomHex(16), randomHex(16)
	c := historyCollection{Remember: true, Revision: randomHex(16), Active: active, Threads: historyChats{
		{ID: active, Messages: threadPair("keep active")}, {ID: archive},
	}}
	for range 10 {
		c.Threads[1].Messages = append(c.Threads[1].Messages, big...)
	}
	raw, err := encodeCollection(filepath.Base(path), c)
	if err != nil || len(raw) >= historyThreadBytes || os.WriteFile(path, raw, 0600) != nil {
		t.Fatal("fixture")
	}
	appendFields := map[string]any{"thread": active, "revision": c.Revision, "messages": big}
	checkResponse(t, collectionPost(b, historyDocA, "append", appendFields), 507, "full")
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, raw) {
		t.Fatal("failed append changed the active or archived chat")
	}
	h := collectionCall(t, b, "delete", collectionState{Thread: archive, Revision: c.Revision}, nil)
	if h.Thread != active {
		t.Fatal("lost active context")
	}
	checkResponse(t, collectionPost(b, historyDocA, "append", appendFields), 410, "")
	collectionCall(t, b, "append", h, appendFields)
	got := currentCollection(t, b)
	if got.Active != active || len(got.Threads) != 1 || len(got.activeMessages()) != 4 || got.activeMessages()[0].Text != "keep active" || got.activeMessages()[2].Text != "large" {
		t.Fatal("unsaved pair retry lost existing chat or was duplicated")
	}
}

func TestHistoryCollectionRecoveryAndPurge(t *testing.T) {
	dir := threadDir(t)
	b := threadBridge(t, dir, &bridge{demo: true})
	threadCall(t, b, historyDocB, "disable", loadThread(t, b, historyDocB).Revision, nil)
	h := collectionCall(t, b, "load", collectionState{}, nil)
	h = collectionCall(t, b, "append", h, map[string]any{"messages": threadPair("committed"), "page": 5})
	path := threadPath(b, historyDocA)
	name := filepath.Base(path)
	pending := filepath.Join(dir, historyPending+name)
	original, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	c := currentCollection(t, b)
	c.Threads[0].Messages = threadPair("uncommitted")
	orphan, err := encodeCollection(name, c)
	if err != nil || os.WriteFile(pending, orphan, 0600) != nil {
		t.Fatal("could not prepare stage")
	}
	if got := collectionCall(t, b, "load", collectionState{}, nil); got.Revision != h.Revision || got.Messages[0].Text != "committed" {
		t.Fatal("replayed orphan")
	}
	if _, err := os.Lstat(pending); !os.IsNotExist(err) {
		t.Fatal("did not discard recognized orphan")
	}
	if err := os.WriteFile(pending, orphan[:50], 0600); err != nil {
		t.Fatal(err)
	}
	checkResponse(t, collectionPost(b, historyDocA, "load", nil), 503, "interrupted")
	if purgeHistory(dir) == nil {
		t.Fatal("purged incomplete orphan")
	}
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, original) {
		t.Fatal("partial purge")
	}
	if os.WriteFile(pending, orphan, 0600) != nil || purgeHistory(dir) != nil || purgeHistory(dir) != nil {
		t.Fatal("mixed v1 Off + v2 and pending purge failed")
	}
}

func TestHistoryCollectionRejectsInvalidRecords(t *testing.T) {
	b := threadBridge(t, threadDir(t), &bridge{demo: true})
	path := threadPath(b, historyDocA)
	name := filepath.Base(path)
	for _, fault := range []string{"checksum", "moved", "active", "revision", "disabled", "id", "duplicate", "messages", "page", "key", "duplicate-key", "time", "count", "tags"} {
		t.Run(fault, func(t *testing.T) {
			id := randomHex(16)
			c := historyCollection{Revision: randomHex(16), Remember: true, Active: id, Threads: historyChats{{ID: id, Messages: threadPair("committed"), Pages: historyPages{{Number: 1, Key: randomHex(16)}}}}}
			chat := &c.Threads[0]
			file := name
			switch fault {
			case "moved":
				file = "other.json"
			case "active":
				c.Active = randomHex(16)
			case "revision":
				c.Revision = "bad"
			case "disabled":
				c.Remember = false
			case "id":
				chat.ID = ""
				c.Active = ""
			case "duplicate":
				c.Threads = append(c.Threads, *chat)
			case "messages":
				chat.Messages = chat.Messages[:1]
			case "page":
				chat.Pages[0].Number = historyLastPage + 1
			case "key":
				chat.Pages[0].Key = fixtureUUID(2)
			case "duplicate-key":
				chat.Pages = append(chat.Pages, historyPage{Number: 2, Key: chat.Pages[0].Key})
			case "time":
				chat.Updated = -1
			case "count":
				for range historyMaxChats {
					c.Threads = append(c.Threads, storedChat{ID: randomHex(16), Messages: threadPair("too many")})
				}
			case "tags":
				for i := range historyPageLimit {
					chat.Pages = append(chat.Pages, historyPage{Number: i + 2})
				}
			}
			raw, err := encodeCollection(file, c)
			if err != nil {
				t.Fatal(err)
			}
			if fault == "checksum" {
				raw = bytes.Replace(raw, []byte("committed"), []byte("forged"), 1)
			}
			if err := os.WriteFile(path, raw, 0600); err != nil {
				t.Fatal(err)
			}
			checkResponse(t, collectionPost(b, historyDocA, "load", nil), 503, "")
			checkResponse(t, collectionPost(b, historyDocA, "disable", map[string]any{"revision": randomHex(16), "thread": id}), 503, "")
			if purgeHistory(b.history.path) == nil {
				t.Fatal("invalid history recognized")
			}
			if now, err := os.ReadFile(path); err != nil || !bytes.Equal(now, raw) {
				t.Fatal("modified corrupt state")
			}
		})
	}
}
