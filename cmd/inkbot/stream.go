package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"unicode/utf8"
)

// The local protocol is deliberately narrower than any provider's event
// stream. Deltas are ephemeral; only a terminal reply may enter chat history.
type streamEvent struct {
	Delta       string   `json:"delta,omitempty"`
	Reset       bool     `json:"reset,omitempty"`
	Reply       string   `json:"reply,omitempty"`
	Sources     []string `json:"sources,omitempty"`
	SourcePages []int    `json:"sourcePages,omitempty"`
	WebStatus   string   `json:"webStatus,omitempty"`
	Error       string   `json:"error,omitempty"`
	Status      int      `json:"status,omitempty"`
}

func (t *modelTurn) serveStream(ctx context.Context, w http.ResponseWriter, docs *documentTools, step providerStep) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	w.Header().Set("Content-Type", "application/x-ndjson; charset=utf-8")
	control := http.NewResponseController(w)
	if control.Flush() != nil {
		return // never start a paid request for an already disconnected panel
	}
	encoder := json.NewEncoder(w)
	write := func(event streamEvent) bool {
		if encoder.Encode(event) != nil || control.Flush() != nil {
			cancel()
			return false
		}
		return true
	}
	// Qt retains the cumulative responseText. Bound preview bytes AND line
	// overhead across all rounds. Even worst-case JSON escaping leaves room
	// for resets and the authoritative reply + sources within one MiB.
	remaining, events := 64<<10, 8192
	t.stream = func(e streamEvent) bool {
		if ctx.Err() != nil {
			return false
		}
		if e.Delta != "" {
			remaining -= len(e.Delta)
			events--
			if remaining < 0 || events < 0 {
				return true // keep validating upstream; don't send a broken fragment
			}
		}
		return write(e)
	}
	reply, issue := t.run(ctx, step)
	if issue != nil {
		if !errors.Is(ctx.Err(), context.Canceled) {
			write(streamEvent{Error: issue.message, Status: issue.status})
		}
		return
	}
	write(docs.answer(reply))
}

func streamInterrupted() *problem {
	return &problem{502, "Reply interrupted. Try again later."}
}

// Called only for explicitly visible assistant content. Enforce the answer
// budget before writing to either the final reply buffer or the preview.
func (t *modelTurn) appendVisible(reply *strings.Builder, text string) *problem {
	if len(text) > maxReplyBytes-reply.Len() {
		return &problem{502, "Reply too long. Ask for a shorter answer."}
	}
	if text != "" && t.stream != nil && !t.stream(streamEvent{Delta: text}) {
		return streamInterrupted()
	}
	reply.WriteString(text)
	return nil
}

// Provider SSE is not the local wire protocol. Bound the entire response,
// number of lines (even comments), single line and joined multi-line events.
// EOF never dispatches a partial event or signals successful completion.
const maxSSEEvent = 256 << 10

var errSSE = errors.New("invalid provider event")

type providerEvents struct {
	scan  *bufio.Scanner
	lines int
	data  []byte
	name  string
}

func newProviderEvents(r io.Reader) *providerEvents {
	scan := bufio.NewScanner(io.LimitReader(r, 4<<20))
	scan.Buffer(nil, maxSSEEvent)
	return &providerEvents{scan: scan}
}

func (s *providerEvents) next() error {
	s.data, s.name = s.data[:0], ""
	for s.scan.Scan() {
		s.lines++
		if s.lines > 64<<10 {
			return errSSE
		}
		line := s.scan.Bytes()
		if len(line) == 0 {
			if len(s.data) == 0 {
				s.name = ""
				continue
			}
			if !utf8.Valid(s.data) {
				return errSSE
			}
			return nil
		}
		if field, ok := bytes.CutPrefix(line, []byte("data:")); ok {
			if len(s.data)+len(field)+1 > maxSSEEvent {
				return errSSE
			}
			s.data = append(s.data, field...)
			s.data = append(s.data, '\n')
		} else if field, ok := bytes.CutPrefix(line, []byte("event:")); ok {
			if len(field) > 256 || s.name != "" {
				return errSSE
			}
			s.name = string(bytes.TrimSpace(field))
		}
	}
	if err := s.scan.Err(); err != nil {
		if errors.Is(err, bufio.ErrTooLong) {
			return errSSE
		}
		return err
	}
	return io.EOF
}

func (s *providerEvents) done() bool { return bytes.Equal(bytes.TrimSpace(s.data), []byte("[DONE]")) }
func (s *providerEvents) matches(kind string) bool {
	return s.name == "" || s.name == "message" || s.name == kind
}

func streamProblem(err error) *problem {
	if errors.Is(err, context.DeadlineExceeded) {
		return &problem{504, "The selected provider timed out. Try again later."}
	}
	return &problem{502, "Invalid or incomplete reply from the selected provider."}
}
