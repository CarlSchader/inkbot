package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func connectionPost(method, path, body string) *http.Request {
	r := httptest.NewRequest(method, "http://"+listenAddr+path, strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:40512"
	r.Header.Set("Content-Type", "application/json;charset=UTF-8")
	r.Header.Set("X-InkBot-Connections", "1")
	return r
}

func connectionResponse(t *testing.T, h http.Handler, r *http.Request, code int) map[string]any {
	t.Helper()
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	var obj map[string]any
	if w.Code != code || w.Header().Get("Cache-Control") != "no-store" || w.Header().Get("Access-Control-Allow-Origin") != "" || json.Unmarshal(w.Body.Bytes(), &obj) != nil || code != 200 && (len(obj) != 1 || obj["error"] == nil) || strings.Contains(w.Body.String(), "private") {
		t.Fatalf("unexpected or non-private response %d, expected %d", w.Code, code)
	}
	return obj
}

func TestConnectionServiceCapability(t *testing.T) {
	for _, managed := range []bool{true, false} {
		c, f := connectionFixture(t, "arm64", managed)
		if h, _ := connectionHandler(c.current); h != c.current {
			t.Fatal("enabled switching for non-tablet command")
		}
		if h, _ := c.install.handler(c.current); h != c.current {
			t.Fatal("enabled switching outside service")
		}
		f.put("/proc/self/cgroup", []byte("0::/system.slice/inkbot.service\n"), 0600)
		// The Vellum launch helper links the QMD only after service start.
		updateMust(t, os.Remove(f.target.path(updateQRR+"/inkbot.qmd")))
		c.install.system.command = func(context.Context, string, ...string) (string, error) {
			t.Fatal("service probe at startup or health")
			return "", nil
		}
		h, closeActive := c.install.handler(c.current)
		if h == c.current {
			t.Fatal("startup permanently hid capability")
		}
		for _, flags := range [][]string{nil, {"1", "1"}, {"0"}, {"1"}} {
			r := connectionPost("GET", "/health", "")
			r.Header.Del("X-InkBot-Connections")
			for _, flag := range flags {
				r.Header.Add("X-InkBot-Connections", flag)
			}
			out := connectionResponse(t, h, r, 200)
			want := len(flags) == 1 && flags[0] == "1"
			if (out["connections"] == true) != want {
				t.Fatal("wrong eligibility")
			}
			delete(out, "connections")
			if len(out) != 4 || out["session"] != c.current.session || out["demo"] != true {
				t.Fatal("changed ordinary health")
			}
		}
		active := h.(*connectionSwitch)
		if _, issue := active.review(context.Background(), active.current.session, "openai"); issue != connectionUnavailable {
			t.Fatal("unmounted QMD accepted")
		}
		f.link(updateQRR+"/inkbot.qmd", c.install.base+"/inkbot.qmd")
		active.install.system = f.target.system
		if _, issue := active.beginCreate(context.Background(), active.current.session, "openai"); issue != nil {
			t.Fatal(issue)
		}
		closeActive()
		if !c.current.history.closed || active.pending != nil {
			t.Fatal("incomplete shutdown")
		}
		connectionResponse(t, h, connectionPost("GET", "/health", ""), 503)
	}
}

func TestConnectionNativePost(t *testing.T) {
	c, _ := connectionFixture(t, "armv7", false)
	id := c.current.session
	body := `{"session":"` + id + `","action":"create","provider":"openai"}`
	post := func(s string) *http.Request { return connectionPost("POST", "/v1/connections", s) }
	for _, name := range []string{"Origin", "Sec-Fetch-Site", "Authorization", "Proxy-Authorization", "Cookie", "Content-Encoding", "X-InkBot-Connections", "Content-Type"} {
		r := post(body)
		r.Header.Add(name, "")
		code := 403
		if name == "Content-Type" {
			code = 415
		}
		connectionResponse(t, c, r, code)
	}
	for _, variant := range []string{"host", "query", "path", "remote", "unnegotiated"} {
		r := post(body)
		switch variant {
		case "host":
			r.Host = "remote.invalid"
		case "remote":
			r.RemoteAddr = "192.0.2.1:1234"
		case "path":
			r.URL.RawPath = "/v1/%63onnections"
		case "query":
			r.URL.ForceQuery = true
		case "unnegotiated":
			r.Header.Del("X-InkBot-Connections")
		}
		connectionResponse(t, c, r, 403)
	}
	connectionResponse(t, c, connectionPost("GET", "/v1/connections", ""), 405)
	connectionResponse(t, c, post(strings.Repeat("x", maxProfileBytes+1)), 413)
	for _, invalid := range []string{body + "{}", strings.Replace(body, `"openai"`, `"../private"`, 1), strings.Replace(body, `"openai"`, `null`, 1), strings.Replace(body, "{", `{"provider":"openai",`, 1), strings.Replace(body, "{", `{"secret":"private",`, 1), strings.Replace(body, "{", `{"ticket":null,`, 1), strings.Replace(body, "create", "save", 1)} {
		connectionResponse(t, c, post(invalid), 400)
	}
	if c.pending != nil {
		t.Fatal("challenge issued on invalid request")
	}
	out := connectionResponse(t, c, post(body), 200)
	if len(out) != 1 || !validRequestID(out["ticket"].(string)) {
		t.Fatal("bad challenge")
	}
	save := `{"session":"` + id + `","action":"save","ticket":"` + out["ticket"].(string) + `","settings":` + setupOpenAI + `}`
	if r := connectionResponse(t, c, post(save), 200); len(r) != 1 || r["saved"] != true || !c.current.demo {
		t.Fatal("Save response or activation")
	}
	connectionResponse(t, c, post(save), 410)
	connectionResponse(t, c, post(body), 409)
	out = connectionResponse(t, c, post(strings.Replace(body, "create", "review", 1)), 200)
	if out["provider"] != "openai" || out["tools"] != false || out["model"] != "gpt-5" {
		t.Fatal("unsafe or wrong review")
	}
	ticket := out["ticket"].(string)
	cancel := `{"session":"` + id + `","action":"cancel","ticket":"` + ticket + `"}`
	connectionResponse(t, c, post(cancel), 200)
	connectionResponse(t, c, post(strings.Replace(cancel, "cancel", "confirm", 1)), 410)
	c.quarantined = true
	connectionResponse(t, c, connectionPost("GET", "/health", ""), 503)
	connectionResponse(t, c, connectionPost("POST", "/v1/chat", textChat), 503)
	connectionResponse(t, c, post(body), 503)
}

func TestConnectionLoopback(t *testing.T) {
	c, _ := connectionFixture(t, "arm64", false)
	connectionSettings(t)
	c.current.connections = true
	old := c.current
	old.web.off = true
	old.access.last = &documentAccess{}
	threadCall(t, old, historyDocA, "append", loadThread(t, old, historyDocA).Revision, threadPair("private demo turn"))
	server := httptest.NewServer(c)
	server.Client().Timeout = 5 * time.Second
	defer server.Close()
	defer c.close()
	// A real loopback request/response; the only provider call below is an
	// injected in-memory transport that waits for the real Stop endpoint.
	call := func(path, body string, want int) map[string]any {
		t.Helper()
		r, err := http.NewRequest("POST", server.URL+path, strings.NewReader(body))
		updateMust(t, err)
		r.Host = listenAddr
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("X-InkBot-Connections", "1")
		res, err := server.Client().Do(r)
		updateMust(t, err)
		defer res.Body.Close()
		var out map[string]any
		if res.StatusCode != want || json.NewDecoder(res.Body).Decode(&out) != nil {
			t.Fatalf("%s got %d; want %d", path, res.StatusCode, want)
		}
		return out
	}
	switchTo := func(session, provider string) string {
		t.Helper()
		out := call("/v1/connections", `{"session":"`+session+`","action":"review","provider":"`+provider+`"}`, 200)
		ticket := out["ticket"].(string)
		confirm := `{"session":"` + session + `","action":"confirm","ticket":"` + ticket + `"}`
		ack := call("/v1/connections", confirm, 200)
		if len(ack) != 1 {
			t.Fatal("unexpected result")
		}
		call("/v1/connections", confirm, 409)
		return ack["session"].(string)
	}
	id := switchTo(old.session, "anthropic")
	started := make(chan struct{}, 1)
	release := make(chan struct{})
	defer close(release)
	c.mu.Lock()
	live := c.current
	live.api.http.Transport = responsesTransport(func(r *http.Request) (*http.Response, error) {
		data, _ := io.ReadAll(r.Body)
		if strings.Contains(string(data), "private demo turn") || strings.Contains(string(data), id) || r.Header.Get("x-api-key") != "private-claude" {
			t.Error("wrong context or credential")
		}
		started <- struct{}{}
		select {
		case <-r.Context().Done():
			return nil, r.Context().Err()
		case <-release:
			return nil, errors.New("test ended")
		}
	})
	c.mu.Unlock()
	if live.webPreference() != webOff || live.access.current() != (documentAccess{}) || len(loadThread(t, live, historyDocA).Messages) != 0 {
		t.Fatal("opt-out or history crossed switch")
	}
	call("/v1/chat", textChat, 409)
	call("/v1/chat", strings.Replace(textChat, "{", `{"session":"`+old.session+`",`, 1), 409)
	handle := randomHex(16)
	stream := strings.Replace(textChat, "{", `{"session":"`+id+`","requestId":"`+handle+`","stream":true,`, 1)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		w := httptest.NewRecorder()
		c.ServeHTTP(w, connectionPost("POST", "/v1/chat", stream))
		done <- w
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("stream never started")
	}
	call("/v1/connections", `{"session":"`+id+`","action":"review","provider":"demo"}`, 423)
	call("/v1/chat/cancel", `{"session":"`+id+`","requestId":"`+handle+`"}`, 200)
	if w := <-done; w.Code != 200 || w.Body.Len() != 0 {
		t.Fatal("stream did not stop cleanly")
	}
	fresh := switchTo(id, "demo")
	call("/v1/chat", textChat, 409)
	call("/v1/chat", strings.Replace(textChat, "{", `{"session":"`+fresh+`",`, 1), 200)
}
