//go:build linux && integration

package tests

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// Both the HTTP and Qt clients talk to the production process started by
// TestDocumentConversation. Only the upstream Chat Completions API is fake.
type streamFixture struct {
	resume   chan struct{}
	canceled chan struct{}
}

func (s *streamFixture) respond(t *testing.T, w http.ResponseWriter, r *http.Request, body []byte) bool {
	var req struct {
		Stream   bool
		Messages []struct{ Role, Content string }
	}
	if json.Unmarshal(body, &req) != nil || !req.Stream {
		return false
	}
	if len(req.Messages) == 0 || bytes.Contains(body, []byte(active)) || bytes.Contains(body, []byte("NEVER_")) {
		t.Error("invalid streaming provider request")
		w.WriteHeader(400)
		return true
	}
	last := req.Messages[len(req.Messages)-1]
	w.Header().Set("Content-Type", "text/event-stream")
	chunk := func(delta string) {
		fmt.Fprintf(w, "data: {\"choices\":[{\"index\":0,\"delta\":%s}]}\n\n", delta)
		w.(http.Flusher).Flush()
	}
	finish := "stop"
	switch {
	case last.Role == "tool":
		if !strings.Contains(last.Content, "CURRENT_MARKER") {
			t.Error("tool follow-up missing fixture text")
		}
		time.Sleep(750 * time.Millisecond) // allow Qt to observe the reset before new text
		chunk(`{"content":"Read complete"}`)
	case strings.HasSuffix(last.Content, "tool"):
		chunk(`{"content":"Checking"}`)
		time.Sleep(750 * time.Millisecond)
		chunk(`{"tool_calls":[{"index":0,"id":"read_1","type":"function","function":{"name":"read_document","arguments":"{\"ref\":\"current\","}}]}`)
		chunk(`{"tool_calls":[{"index":0,"function":{"arguments":"\"page\":1}"}}]}`)
		finish = "tool_calls"
	case strings.HasSuffix(last.Content, "stop"):
		chunk(`{"content":"Partial only"}`)
		select {
		case <-r.Context().Done():
			s.canceled <- struct{}{}
		case <-time.After(6 * time.Second):
			t.Error("provider request was not canceled")
		}
		return true
	case strings.HasSuffix(last.Content, "truncated"):
		chunk(`{"content":"Incomplete"}`)
		return true // no finish_reason or [DONE]
	case strings.HasSuffix(last.Content, "go"), strings.HasSuffix(last.Content, "hold"):
		chunk(`{"content":"First fragment","reasoning_content":"PRIVATE_INTERNAL"}`)
		if strings.HasSuffix(last.Content, "hold") {
			select {
			case <-s.resume:
			case <-r.Context().Done():
				return true
			case <-time.After(5 * time.Second):
				t.Error("first delta was buffered")
				return true
			}
		} else {
			time.Sleep(2 * time.Second)
		}
		chunk(`{"content":" · finished"}`)
	default:
		t.Error("unexpected streaming prompt")
		return true
	}
	fmt.Fprintf(w, "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":%q}]}\n\ndata: [DONE]\n\n", finish)
	return true
}

func (s *streamFixture) verify(t *testing.T, client *http.Client, session string) {
	open := func(t *testing.T, prompt string) (io.ReadCloser, *bufio.Reader) {
		t.Helper()
		request := fmt.Sprintf(`{"session":%q,"stream":true,"messages":[{"role":"user","text":%q}]}`, session, prompt)
		res, err := client.Post(local+"/v1/chat", "application/json", strings.NewReader(request))
		must(t, err)
		if res.StatusCode != 200 || !strings.HasPrefix(res.Header.Get("Content-Type"), "application/x-ndjson") {
			res.Body.Close()
			t.Fatalf("expected NDJSON, got HTTP %d", res.StatusCode)
		}
		return res.Body, bufio.NewReader(res.Body)
	}
	expect := func(t *testing.T, r *bufio.Reader, want string) {
		t.Helper()
		line, err := r.ReadString('\n')
		must(t, err)
		if strings.TrimSpace(line) != want {
			t.Fatalf("expected %s, got an unexpected or non-visible event", want)
		}
	}
	awaitCancel := func(t *testing.T) {
		t.Helper()
		select {
		case <-s.canceled:
		case <-time.After(3 * time.Second):
			t.Fatal("Stop did not reach upstream")
		}
	}
	t.Run("flush", func(t *testing.T) {
		body, r := open(t, "hold")
		defer body.Close()
		expect(t, r, `{"delta":"First fragment"}`)
		close(s.resume) // upstream cannot finish until the client saw the first fragment
		expect(t, r, `{"delta":" · finished"}`)
		expect(t, r, `{"reply":"First fragment · finished"}`)
		// The terminal line is flushed before the active chat slot is
		// released. Wait for HTTP EOF before starting another question.
		if _, err := r.ReadByte(); err != io.EOF {
			t.Fatal("expected end of stream after reply")
		}
	})
	t.Run("truncation", func(t *testing.T) {
		body, r := open(t, "truncated")
		defer body.Close()
		expect(t, r, `{"delta":"Incomplete"}`)
		var end struct {
			Reply, Error string
			Status       int
		}
		dec := json.NewDecoder(r)
		must(t, dec.Decode(&end))
		if end.Reply != "" || end.Error == "" || end.Status != 502 {
			t.Fatal("truncated completion was accepted")
		}
		if err := dec.Decode(new(any)); err != io.EOF {
			t.Fatal("expected end of stream after error")
		}
	})
	t.Run("cancel", func(t *testing.T) {
		body, r := open(t, "stop")
		defer body.Close()
		expect(t, r, `{"delta":"Partial only"}`)
		must(t, body.Close())
		awaitCancel(t)
	})
	t.Run("Qt", func(t *testing.T) {
		runner := os.Getenv("QMLTESTRUNNER")
		if runner == "" {
			var err error
			if runner, err = exec.LookPath("qmltestrunner"); err != nil {
				t.Skip("install Qt 6 to exercise the streaming UI")
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, runner, "-input", "tst_Streaming.qml", "-file-selector", "inkbot-"+session)
		cmd.Env = []string{"HOME=" + t.TempDir(), "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
		for _, name := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE"} {
			if value, ok := os.LookupEnv(name); ok {
				cmd.Env = append(cmd.Env, name+"="+value)
			}
		}
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("streaming UI: %v: %s", err, strings.ReplaceAll(string(out), session, "fixture"))
		}
		awaitCancel(t)
	})
}
