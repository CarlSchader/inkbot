package main

import (
	"bytes"
	"encoding/json"
	"slices"
	"time"
	"unicode/utf8"
)

// One revision covers the document/profile, including the selected chat.
// Blank Active means New chat; nothing is allocated until a pair completes.
type historyCollection struct {
	Remember bool         `json:"remember"`
	Revision string       `json:"revision"`
	Active   string       `json:"active"`
	Threads  historyChats `json:"threads"`
	legacy   bool         // in-memory projection only, never part of v2
}

type historyChats []storedChat

type storedChat struct {
	ID       string          `json:"id"`
	Updated  int64           `json:"updated"` // Unix milliseconds, or 0 if unknown
	Pages    historyPages    `json:"pages,omitempty"`
	Messages historyMessages `json:"messages"`
}

// Page membership survives the rolling message window. The last tag is the
// most recently submitted known page. Never persist native page UUIDs.
type historyPages []historyPage

type historyPage struct {
	Number int    `json:"number"`
	Key    string `json:"key,omitempty"`
}

func historyMillis(ms int64) int64 {
	if ms < 0 || ms > 253402300799999 { // do not invent a date outside years 1970–9999
		return 0
	}
	return ms
}

func historyPageKey(name, id string) string {
	if id == "" {
		return ""
	}
	return historyDigest("inkbot-page-v2", name, id)[:32]
}

func (v *historyChats) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]storedChat)(v), historyMaxChats)
}
func (v *historyPages) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]historyPage)(v), historyPageLimit)
}

func (p historyPage) identity() historyPage {
	if p.Key != "" {
		p.Number = 0 // the native page may have moved
	}
	return p
}

func (v historyPages) valid() bool {
	seen := make(map[historyPage]bool, len(v))
	for _, p := range v {
		key := p.identity()
		if p.Number < 1 || p.Number > historyLastPage || p.Key != "" && !validRequestID(p.Key) || seen[key] {
			return false
		}
		seen[key] = true
	}
	return true
}

func (c historyCollection) find(id string) int {
	return slices.IndexFunc(c.Threads, func(t storedChat) bool { return t.ID == id })
}

func (c historyCollection) activeMessages() historyMessages {
	if i := c.find(c.Active); i >= 0 {
		return c.Threads[i].Messages
	}
	return historyMessages{}
}

func (c historyCollection) response(q historyRequest) map[string]any {
	out := map[string]any{"remember": c.Remember, "revision": c.Revision}
	if q.threads {
		out["thread"] = c.Active
	}
	if q.action == "load" || q.action == "resume" {
		out["messages"] = c.activeMessages()
	}
	return out
}

func encodeCollection(name string, c historyCollection) ([]byte, error) {
	body, err := json.Marshal(c)
	if err != nil {
		return nil, errHistoryFile
	}
	return json.Marshal(struct {
		Format     string          `json:"format"`
		Checksum   string          `json:"checksum"`
		Collection json.RawMessage `json:"collection"`
	}{"inkbot-history-v2", historyChecksum(name, body), body})
}

// Keep the old on-disk shape untouched on load. Its single chat gets a
// reproducible virtual ID, and no page is guessed from the current view.
func decodeCollection(name string, raw []byte, modified int64) (historyCollection, error) {
	if bytes.HasPrefix(raw, []byte(`{"format":"inkbot-history-v1",`)) {
		t, err := decodeHistoryFile(name, raw)
		if err != nil {
			return historyCollection{}, err
		}
		c := historyCollection{Remember: t.Remember, Revision: t.Revision, legacy: true}
		if t.Remember {
			c.Active = historyDigest("inkbot-legacy-chat", name, t.Revision)[:32]
			c.Threads = historyChats{{ID: c.Active, Updated: historyMillis(modified), Messages: t.Messages}}
		}
		return c, nil
	}
	var file struct {
		Collection historyCollection `json:"collection"`
	}
	if !bytes.HasPrefix(raw, []byte(`{"format":"inkbot-history-v2",`)) || !utf8.Valid(raw) || json.Unmarshal(raw, &file) != nil {
		return historyCollection{}, errHistoryFile
	}
	c := file.Collection
	// Off markers retain the v1 format and enabled empty collections have no file.
	if !c.Remember || !validRequestID(c.Revision) || len(c.Threads) == 0 || c.Active != "" && c.find(c.Active) < 0 {
		return historyCollection{}, errHistoryFile
	}
	seen := make(map[string]bool)
	for _, t := range c.Threads {
		if !validRequestID(t.ID) || seen[t.ID] || historyMillis(t.Updated) != t.Updated || !t.Pages.valid() || len(t.Messages) == 0 || !validHistoryContent(t.Messages) {
			return historyCollection{}, errHistoryFile
		}
		seen[t.ID] = true
	}
	canonical, err := encodeCollection(name, c)
	if err != nil || !bytes.Equal(canonical, raw) {
		return historyCollection{}, errHistoryFile
	}
	return c, nil
}

var staleHistory = &problem{410, "This chat changed. Reload it before saving."}

func (c *historyCollection) change(name string, q historyRequest) *problem {
	if c.Revision != q.revision {
		return staleHistory
	}
	if q.action == "resume" || q.action == "delete" {
		i := c.find(q.thread)
		if i < 0 {
			return staleHistory
		}
		if q.action == "resume" {
			c.Active = q.thread
		} else {
			c.Threads = slices.Delete(c.Threads, i, i+1)
			if q.thread == c.Active {
				c.Active = ""
			}
		}
		return nil
	}
	if q.threads && q.thread != c.Active {
		return staleHistory
	}
	switch q.action {
	case "append":
		if !c.Remember {
			return &problem{403, "History is off for this document."}
		}
		return c.appendPair(name, q)
	case "new":
		if len(c.Threads) >= historyMaxChats {
			return historyFull
		}
		c.Active = ""
	case "clear":
		// A legacy load and its matching revision cover only the visible
		// active chat. Its single-chat confirmation never covers siblings.
		if i := c.find(c.Active); i >= 0 {
			c.Threads = slices.Delete(c.Threads, i, i+1)
			c.Active = ""
		}
	case "disable":
		if !q.threads && (len(c.Threads) > 1 || len(c.Threads) > 0 && c.Active == "") {
			return &problem{403, "Use the updated panel to review all saved chats before turning History off."}
		}
		c.Remember, c.Active, c.Threads = false, "", nil
	case "enable":
		c.Remember = true
	default:
		return historyUnavailable
	}
	return nil
}

func (c *historyCollection) appendPair(name string, q historyRequest) *problem {
	i := c.find(c.Active)
	if i < 0 {
		if len(c.Threads) >= historyMaxChats {
			return historyFull
		}
		c.Active = randomHex(16)
		i = len(c.Threads)
		c.Threads = append(c.Threads, storedChat{ID: c.Active})
	}
	chat := c.Threads[i]
	if q.page > 0 {
		tag := historyPage{Number: q.page, Key: historyPageKey(name, q.pageID)}
		old := slices.IndexFunc(chat.Pages, func(p historyPage) bool { return p.identity() == tag.identity() })
		if old >= 0 {
			chat.Pages = slices.Delete(chat.Pages, old, old+1)
		}
		if len(chat.Pages) >= historyPageLimit {
			return historyFull
		}
		chat.Pages = append(chat.Pages, tag)
	}
	chat.Updated = historyMillis(time.Now().UnixMilli())
	chat.Messages = append(chat.Messages, q.pair...)
	if len(chat.Messages) > 2*historyPairs {
		chat.Messages = chat.Messages[2:]
	}
	// Keep a deterministic recency order even for equal clock timestamps.
	copy(c.Threads[1:i+1], c.Threads[:i])
	c.Threads[0] = chat
	return nil
}

func (c historyCollection) encode(name string, threads bool) ([]byte, error) {
	// Legacy calls can append to the active chat, but never collapse a
	// collection into a single-thread file or lose its page associations.
	if (!threads && c.legacy) || !c.Remember {
		return encodeHistory(name, historyThread{Remember: c.Remember, Revision: c.Revision, Messages: c.activeMessages()})
	}
	return encodeCollection(name, c)
}

// Enforce the byte budget by aging only this turn's active conversation.
// Never trim another chat or drop old pairs to pay for a format migration.
func (c historyCollection) bounded(name string, q historyRequest) ([]byte, *problem) {
	data, err := c.encode(name, q.threads)
	if err != nil {
		return nil, historyUnavailable
	}
	if len(data) <= historyThreadBytes {
		return data, nil
	}
	if q.action != "append" || q.threads && c.legacy {
		return nil, historyFull
	}
	messages := c.Threads[0].Messages
	size := len(data)
	for size > historyThreadBytes && len(messages) > 2 {
		pair, _ := json.Marshal(messages[:2])
		size -= len(pair) - 1
		messages = messages[2:]
	}
	c.Threads[0].Messages = messages
	data, err = c.encode(name, q.threads)
	if err != nil || len(data) > historyThreadBytes {
		return nil, historyFull
	}
	return data, nil
}
