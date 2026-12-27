package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func stopRequest(b *bridge, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/chat/cancel", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, r)
	return w
}

func TestStreamExplicitStop(t *testing.T) {
	for _, disable := range []bool{false, true} {
		name := "streaming"
		if disable {
			name = "JSON-only custom"
		}
		t.Run(name, func(t *testing.T) {
			started := make(chan context.Context, 1)
			release := make(chan struct{})
			defer close(release)
			b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
				data, err := io.ReadAll(r.Body)
				var body struct{ Stream bool }
				if err != nil || json.Unmarshal(data, &body) != nil || body.Stream == disable ||
					(r.Header.Get("Accept") == "text/event-stream") == disable || bytes.Contains(data, []byte("requestId")) || bytes.Contains(data, []byte("synthetic-session")) {
					t.Error("streaming preference ignored or local handles sent to provider")
				}
				started <- r.Context()
				select {
				case <-r.Context().Done():
					return nil, r.Context().Err()
				case <-release:
					return nil, errors.New("test ended")
				}
			})
			b.completions.profile.DisableStreaming = disable
			health := func() string {
				w := httptest.NewRecorder()
				r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
				r.Header.Set("X-InkBot-Cancel", "1")
				b.ServeHTTP(w, r)
				var info struct {
					RequestID string `json:"requestId"`
					Streaming bool
				}
				if json.Unmarshal(w.Body.Bytes(), &info) != nil || !validRequestID(info.RequestID) || info.Streaming == disable || (disable && strings.Contains(w.Body.String(), "streaming")) {
					t.Fatal("wrong live capabilities or handle format")
				}
				return info.RequestID
			}
			stop := func(id string) string { return `{"session":"synthetic-session","requestId":"` + id + `"}` }
			old := health()
			for attempt := range 2 {
				id := health()
				if old == id {
					t.Fatal("repeated request handle")
				}
				body := strings.Replace(streamChatBody, "{", `{"requestId":"`+id+`",`, 1)
				if disable && attempt == 0 { // also force stream:true on attempt 2; it may never override the profile
					body = strings.Replace(body, `"stream":true,`, "", 1)
				}
				done := make(chan *httptest.ResponseRecorder, 1)
				go func() { done <- post(b, body) }()
				var ctx context.Context
				select {
				case ctx = <-started:
				case <-time.After(3 * time.Second):
					t.Fatal("model never started")
				}
				// Reopening the panel performs another health check. Neither
				// the new handle nor a delayed Stop from the last turn matches.
				for _, stale := range []string{old, health()} {
					if w := stopRequest(b, stop(stale)); w.Code != 200 || ctx.Err() != nil {
						t.Fatal("stale handle stopped a different turn")
					}
				}
				checkResponse(t, stopRequest(b, strings.Replace(stop(id), "synthetic-session", "wrong", 1)), 409, "changed")
				checkResponse(t, stopRequest(b, stop(id)+strings.Repeat(" ", 512)), 400, "Invalid")
				checkResponse(t, post(b, body), 429, "progress")
				if ctx.Err() != nil {
					t.Fatal("malformed Stop affected the model")
				}
				w := stopRequest(b, stop(id))
				if w.Code != 200 || w.Body.String() != "{\"ok\":true}\n" || ctx.Err() == nil || b.active.Load() != nil {
					t.Fatal("Stop did not cancel and release the live request")
				}
				if res := <-done; strings.Contains(res.Body.String(), "reply") || strings.Contains(res.Body.String(), id) {
					t.Fatal("canceled work exposed a reply or request ID")
				}
				old = id
			}
		})
	}
}

func TestStreamStopBeforeSubmitAndDuringUpload(t *testing.T) {
	const first = "11111111111111111111111111111111"
	const slow = "22222222222222222222222222222222"
	const next = "33333333333333333333333333333333"
	requests := 0
	b := streamBridge(t, "custom", func(r *http.Request) (*http.Response, error) {
		requests++
		data, _ := io.ReadAll(r.Body)
		if bytes.Contains(data, []byte(next)) || bytes.Contains(data, []byte("requestId")) {
			t.Error("local handle reached the provider")
		}
		return testPlanResponse(200, `{"choices":[{"message":{"content":"Done."}}]}`), nil
	})
	stop := func(id string) string { return `{"session":"synthetic-session","requestId":"` + id + `"}` }
	chat := func(id string) string { return strings.Replace(streamChatBody, "{", `{"requestId":"`+id+`",`, 1) }
	if w := stopRequest(b, stop(first)); w.Code != 200 {
		t.Fatal("Stop arriving before the chat was not acknowledged")
	}
	checkResponse(t, post(b, chat(first)), http.StatusGone, "stopped")

	started, resume := make(chan struct{}), make(chan struct{})
	body := strings.NewReader(chat(slow))
	upload := blockedStream(func(p []byte) (int, error) {
		if body.Len() != 0 {
			close(started)
			<-resume
		}
		return body.Read(p)
	})
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/chat", upload)
	r.Header.Set("Content-Type", "application/json")
	finished := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		finished <- w
	}()
	<-started
	// Deterministic timeout while the other handler is still reading JSON.
	ctx, cancel := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
	defer cancel()
	req := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/chat/cancel", strings.NewReader(stop(slow))).WithContext(ctx)
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	b.ServeHTTP(w, req)
	close(resume)
	checkResponse(t, w, http.StatusServiceUnavailable, "confirm")
	checkResponse(t, <-finished, http.StatusGone, "stopped")
	if requests != 0 {
		t.Fatal("paid work started after early Stop")
	}
	w = post(b, chat(next))
	if w.Code != 200 || requests != 1 || w.Body.String() != `{"reply":"Done."}`+"\n" {
		t.Fatal("early Stop blocked an unrelated turn")
	}
	checkResponse(t, post(b, chat(next)), http.StatusGone, "already submitted")
}

func TestStreamCancelHealthOptIn(t *testing.T) {
	for _, demo := range []bool{true, false} {
		b := &bridge{demo: demo, session: "test", completions: &completionsClient{}}
		for _, values := range [][]string{nil, {"0"}, {"1", "1"}, {"1"}} {
			w := httptest.NewRecorder()
			r := httptest.NewRequest("GET", "http://"+listenAddr+"/health", nil)
			for _, v := range values {
				r.Header.Add("X-InkBot-Cancel", v)
			}
			b.ServeHTTP(w, r)
			want := !demo && len(values) == 1 && values[0] == "1"
			if strings.Contains(w.Body.String(), `"requestId"`) != want {
				t.Fatal("Stop handles must be issued only on explicit live-client request")
			}
		}
	}
}

func TestStreamCancelPreflight(t *testing.T) {
	b := &bridge{session: "fixture"}
	const id = "0123456789abcdef0123456789abcdef"
	const valid = `{"session":"fixture","requestId":"` + id + `"}`
	for _, tc := range []struct {
		method, host, header, value string
		status                      int
	}{
		{"GET", listenAddr, "", "", 405}, {"POST", "example.invalid", "", "", 403},
		{"POST", listenAddr, "Origin", "null", 403}, {"POST", listenAddr, "Sec-Fetch-Site", "same-site", 403},
		{"POST", listenAddr, "Content-Type", "text/plain", 415},
	} {
		r := httptest.NewRequest(tc.method, "http://"+tc.host+"/v1/chat/cancel", strings.NewReader(valid))
		r.Header.Set("Content-Type", "application/json")
		if tc.header != "" {
			r.Header.Set(tc.header, tc.value)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		checkResponse(t, w, tc.status, "")
	}
	for _, bad := range []string{"", "{}", valid + "{}", strings.Replace(valid, id, strings.ToUpper(id), 1),
		strings.Replace(valid, id, "short", 1), strings.Replace(valid, "{", `{"messages":[],`, 1)} {
		checkResponse(t, stopRequest(b, bad), 400, "Invalid")
	}
	checkResponse(t, post(b, strings.Replace(textChat, "{", `{"requestId":"short",`, 1)), 400, "Invalid")
	checkResponse(t, post(b, strings.Replace(textChat, "{", `{"requestId":"`+id+`",`, 1)), 409, "changed")
	if w := stopRequest(b, valid); w.Code != 200 || w.Body.String() != "{\"ok\":true}\n" {
		t.Fatal("an idle Stop exposed state")
	}
}
