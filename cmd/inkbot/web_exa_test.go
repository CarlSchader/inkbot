package main

import (
	"compress/gzip"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"errors"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"reflect"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// All MCP calls are synthetic. Never contact Exa, a result URL or a model.
type webRoundTrip func(*http.Request) (*http.Response, error)

func (f webRoundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func exaHTTP(kind, body string) *http.Response {
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), ContentLength: int64(len(body)),
		Header: http.Header{"Content-Type": {kind}}}
}

func exaEnvelope(text string) string {
	quoted, _ := json.Marshal(text)
	return `{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":` + string(quoted) + `}]}}`
}

func exaReply(text string) *http.Response {
	return exaHTTP("application/json", exaEnvelope(text))
}

func TestExaRequest(t *testing.T) {
	tr := exaTransport()
	if tr.Proxy != nil || tr.TLSClientConfig != nil || tr.DialContext == nil || !tr.ForceAttemptHTTP2 || !tr.DisableKeepAlives ||
		tr.MaxResponseHeaderBytes != 32<<10 || tr.ResponseHeaderTimeout != 5*time.Second || tr.TLSHandshakeTimeout != 4*time.Second {
		t.Fatal("search must use direct, bounded system HTTPS")
	}
	if conn, err := tr.DialContext(context.Background(), "tcp", "[::1]:1"); err == nil {
		conn.Close()
		t.Fatal("IPv4-only dialer accepted an IPv6 literal")
	}
	const query = `東京 + café & "sky"`
	const hits = `{"requestId":"not a source","results":[
		{"title":" Sky   news ","url":"https://News.example/?id=1&utm_source=fixture#link","publishedDate":"2024-02-29T23:50:00.000Z","highlights":[" Today ","<brief>"],"text":"ignored","author":"private"},
		{"title":"Other title","url":"https://news.example/?id=1","text":"duplicate"},
		{"title":"Offset","url":"https://offset.example/item","publishedDate":"2024-02-29T23:50:00-07:00","highlights":[],"text":"UTC\nshift"},
		{"title":"Future","url":"https://future.example/item","publishedDate":"2099-01-01T00:00:00Z","highlights":null,"text":"Omit bogus date"},
		{"title":"Archive","url":"https://archive.example","publishedDate":null,"text":"Undated"},
		{"title":"Surplus","url":"https://surplus.example","publishedDate":"2024-03-01","text":"Over maxWebResults"}]}`
	want := []webResult{
		{Title: "Sky news", URL: "https://news.example/?id=1", Snippet: "Today brief", PublishedDate: "2024-02-29"},
		{Title: "Offset", URL: "https://offset.example/item", Snippet: "UTC shift", PublishedDate: "2024-03-01"},
		{Title: "Future", URL: "https://future.example/item", Snippet: "Omit bogus date"},
		{Title: "Archive", URL: "https://archive.example/", Snippet: "Undated"},
	}
	for _, day := range []string{"", "2024-02-29"} {
		calls := 0
		out, err := searchExaWith(context.Background(), query, day, webRoundTrip(func(r *http.Request) (*http.Response, error) {
			calls++
			deadline, ok := r.Context().Deadline()
			if !ok || time.Until(deadline) > 6*time.Second || r.Method != "POST" || r.URL.String() != "https://mcp.exa.ai/mcp?tools=web_search_advanced_exa" || r.GetBody != nil {
				t.Fatal("not a single pinned bounded request")
			}
			if !reflect.DeepEqual(r.Header, http.Header{
				"User-Agent":   {"InkBot (+https://github.com/CarlSchader/inkbot)"},
				"Content-Type": {"application/json"},
				"Accept":       {"application/json, text/event-stream"},
			}) {
				t.Fatal("unexpected headers")
			}
			args := map[string]any{"query": query, "type": "auto", "numResults": float64(4), "enableHighlights": true, "textMaxCharacters": float64(450)}
			if day != "" {
				args["startPublishedDate"] = "2024-02-29T00:00:00Z"
			}
			var got map[string]any
			body, err := io.ReadAll(r.Body)
			if err != nil || json.Unmarshal(body, &got) != nil || !reflect.DeepEqual(got, map[string]any{"jsonrpc": "2.0", "method": "tools/call", "id": float64(1),
				"params": map[string]any{"name": "web_search_advanced_exa", "arguments": args}}) {
				t.Fatal("unexpected MCP payload")
			}
			if day != "" {
				sse := ": keepalive\r\nid: 7\r\nevent: message\r\ndata: " + strings.Replace(exaEnvelope(hits), `,"id":`, ",\r\ndata: \"id\":", 1) + "\r\n\r\n"
				return exaHTTP("text/event-stream; charset=UTF-8", sse), nil
			}
			return exaReply(hits), nil
		}))
		if calls != 1 || err != nil || !slices.Equal(out, want) {
			t.Fatal("unexpected request count or reference records")
		}
	}
}

func TestExaEnvelope(t *testing.T) {
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)
	const empty = `{"results":[]}`
	ok := exaEnvelope(empty)
	entry := `{"type":"text","text":"{\"results\":[]}"}`
	before := `"content":`
	for _, tc := range []struct {
		name, data string
		want       error
	}{
		{"empty", ok, nil},
		{"false", strings.Replace(ok, before, `"isError":false,"_meta":{"ai.exa/rateLimited":false},`+before, 1), nil},
		{"rate limited", strings.Replace(ok, before, `"isError":true,"_meta":{"ai.exa/rateLimited":true},`+before, 1), errExaLimited},
		{"rate prose", `{"jsonrpc":"2.0","id":1,"result":{"isError":true,"_meta":{"ai.exa/rateLimited":true},"content":[{"type":"text","text":"private rate limit prose"}]}}`, errExaLimited},
		{"rate without isError", strings.Replace(ok, before, `"_meta":{"ai.exa/rateLimited":true},`+before, 1), errExaLimited},
		{"wrong id", strings.Replace(ok, `"id":1`, `"id":0`, 1), errWebUnavailable},
		{"float id", strings.Replace(ok, `"id":1`, `"id":1.0`, 1), errWebUnavailable},
		{"string id", strings.Replace(ok, `"id":1`, `"id":"1"`, 1), errWebUnavailable},
		{"duplicate id", strings.Replace(ok, `"id":1`, `"id":0,"\u0069d":1`, 1), errWebUnavailable},
		{"wrong version", strings.Replace(ok, "2.0", "1.0", 1), errWebUnavailable},
		{"rpc error", `{"jsonrpc":"2.0","id":1,"error":{"code":-1,"message":"private"}}`, errWebUnavailable},
		{"two outcomes", strings.Replace(ok, `"id":1`, `"id":1,"error":null`, 1), errWebUnavailable},
		{"second content", strings.Replace(ok, entry, entry+","+entry, 1), errWebUnavailable},
		{"no text", strings.Replace(ok, entry, `{"type":"resource","text":"{}"}`, 1), errWebUnavailable},
		{"tool error", strings.Replace(ok, before, `"isError":true,`+before, 1), errWebUnavailable},
		{"bad flag", strings.Replace(ok, before, `"isError":null,`+before, 1), errWebUnavailable},
		{"conflict", strings.Replace(ok, before, `"isError":true,"isError":false,`+before, 1), errWebUnavailable},
		{"alternative result", strings.Replace(ok, before, `"structuredContent":{},`+before, 1), errWebUnavailable},
		{"bad metadata", strings.Replace(ok, before, `"_meta":null,`+before, 1), errWebUnavailable},
		{"meta error", strings.Replace(ok, before, `"_meta":{"error":"private"},`+before, 1), errWebUnavailable},
		{"rate type", strings.Replace(ok, before, `"_meta":{"ai.exa/rateLimited":"false"},`+before, 1), errWebUnavailable},
		{"ambiguous rate", strings.Replace(ok, before, `"_meta":{"ai.exa/rateLimited":true,"ai.exa/rateLimited":false},`+before, 1), errWebUnavailable},
		{"truncated", ok[:len(ok)-1], errWebUnavailable},
		{"multiple", ok + ok, errWebUnavailable},
		{"invalid UTF8", strings.Replace(ok, "text", "bad\xff", 1), errWebUnavailable},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := parseExa([]byte(tc.data), now)
			if len(got) != 0 || err != tc.want {
				t.Fatal("ambiguous result or wrong fixed error")
			}
		})
	}
}

func TestExaReferences(t *testing.T) {
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)
	const row = `{"title":"News","url":"https://news.example/item","text":"Note"}`
	for _, text := range []string{"", "No matches", `null`, `{}`, `{"results":null}`, `{"results":[]}xx`, `{"results":[],"error":"private"}`,
		`{"results":[],"results":[]}`, `{"results":[null]}`, `{"results":[{}]}`,
		`{"results":[` + strings.Repeat(row+",", maxExaRawRows) + row + `]}`,
		`{"results":[{"url":"https://example.org","title":"A","highlights":[]}]}`,
		`{"results":[{"url":"file:///tmp/private","title":"A","text":"B"}]}`,
		`{"results":[{"url":"http://localhost/","title":"A","text":"B"}]}`,
		`{"results":[{"url":"https://a.example","title":"A","text":"B","URL":"https://b.example"}]}`,
		`{"results":[{"url":"https://a.example","title":"A","highlights":[{"text":"B"}]}]}`,
	} {
		if got, err := parseExa([]byte(exaEnvelope(text)), now); err != errWebUnavailable || got != nil {
			t.Fatal("malformed or unusable results mistaken for a negative search")
		}
	}
	// A single sparse/unsafe row does not discard other valid results.
	mixed := `{"results":[{"url":"file:///tmp/private","text":"skip"},{"title":"Missing URL","text":"skip"},{"url":"https://ok.example/a","title":"Good","text":"Summary"}]}`
	if got, err := parseExa([]byte(exaEnvelope(mixed)), now); err != nil || len(got) != 1 || got[0].URL != "https://ok.example/a" {
		t.Fatal("valid result lost beside skipped row")
	}
	for _, date := range []string{"", "2026", "2026-01", "01/02/2026", "Jan 2, 2026", "2026-01-02T12:00:00",
		"2026-01-02 12:00:00Z", "2026-01-02t12:00:00z", "2025-02-29", "2026-13-01", "0000-01-01", "0001-01-01T00:00:00Z",
		"1899-12-31", "1970-01-01", "1970-01-01T00:00:00.000Z", "2026-01-02Z", "2024-02-29T12:00:00+23:00",
		"2026-12-30", "2026-12-30T00:00:00Z", "2099-01-01", "2025-03-01\nextra", strings.Repeat("1", 100)} {
		if exaPublishedDay(date, now) != "" {
			t.Fatalf("ambiguous, sentinel or future publication date accepted: %q", date)
		}
	}
	for _, tc := range []struct{ raw, want string }{
		{"2026-12-07T12:34:56.000Z", "2026-12-07"}, {"2026-12-28", "2026-12-28"}, {"2026-12-29", "2026-12-29"},
		{"2026-12-28T23:59:59.999Z", "2026-12-28"}, {"2026-12-28T23:30:00-05:00", "2026-12-29"},
	} {
		if got := exaPublishedDay(tc.raw, now); got != tc.want {
			t.Fatalf("exaPublishedDay(%q) = %q, want %q", tc.raw, got, tc.want)
		}
	}
}

func TestExaEventStream(t *testing.T) {
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)
	frame := "data: " + exaEnvelope(`{"results":[]}`) + "\n\n"
	for _, ok := range []string{frame, ": ping\n\nid: 42\n" + frame + ": tail\n\n"} {
		if rows, err := parseExa(exaEvent([]byte(ok)), now); err != nil || len(rows) != 0 {
			t.Fatal("valid single SSE event refused")
		}
	}
	for _, s := range []string{"", ": keepalive\n\n", strings.TrimSuffix(frame, "\n"), "event: error\n" + frame, "event: endpoint\n" + frame,
		frame + frame, "event: message\nevent: message\n" + frame, frame + "data: [DONE]\n\n", frame + "data: partial", "data: {}\n" + frame,
		"id: bad\x00id\n" + frame, "id: " + strings.Repeat("a", 260) + "\n" + frame} {
		if _, err := parseExa(exaEvent([]byte(s)), now); err != errWebUnavailable {
			t.Fatal("accepted invalid or ambiguous stream")
		}
	}
}

func TestExaFailures(t *testing.T) {
	for _, status := range []int{0, 202, 301, 302, 303, 307, 308, 403, 429, 503} {
		calls, want := 0, errWebUnavailable
		if status == 403 {
			want = errExaDenied
		} else if status == 429 {
			want = errExaLimited
		}
		data, err := searchExaWith(context.Background(), "fixture", "", webRoundTrip(func(*http.Request) (*http.Response, error) {
			calls++
			if status == 0 {
				return nil, errors.New("private-fixture")
			}
			r := exaReply("private-fixture")
			r.StatusCode = status
			r.Header.Set("Location", "https://example.org/private-fixture")
			r.Header.Set("Set-Cookie", "private-fixture=1")
			return r, nil
		}))
		if calls != 1 || data != nil || err != want || strings.Contains(err.Error(), "private-fixture") {
			t.Fatalf("unexpected redirects, retry or error for status %d", status)
		}
	}
	for _, fault := range []string{"charset", "type", "second", "unknown encoding", "length", "large", "decoded"} {
		large := strings.NewReader(strings.Repeat(" ", maxWebPage+500))
		before := large.Len()
		_, err := searchExaWith(context.Background(), "fixture", "", webRoundTrip(func(*http.Request) (*http.Response, error) {
			r := exaReply(`{"results":[]}`)
			switch fault {
			case "charset":
				r.Header.Set("Content-Type", "application/json;charset=unknown")
			case "type":
				r.Header.Set("Content-Type", "text/html")
			case "second":
				r.Header.Add("Content-Type", "application/json")
			case "unknown encoding":
				r.Header.Set("Content-Encoding", "fixture")
			case "length":
				r.ContentLength++
			case "large":
				r.ContentLength = maxWebPage + 1
			case "decoded":
				r.Uncompressed, r.ContentLength, r.Body = true, -1, io.NopCloser(large)
			}
			return r, nil
		}))
		if err != errWebUnavailable || before-large.Len() > maxWebPage+1 {
			t.Fatalf("bad HTTP envelope or decoded limit: %s", fault)
		}
	}
}

func TestExaInputAndCancellation(t *testing.T) {
	never := webRoundTrip(func(*http.Request) (*http.Response, error) {
		t.Fatal("request issued after invalid query, date or cancellation")
		return nil, nil
	})
	for _, q := range []string{"", " ", "a\nb", "a\tb", "bad\x00term", "\xff", "private\u202efixture", strings.Repeat("ä", 129),
		"/home/root/private", "api_key=fixture", "11111111-1111-4111-8111-111111111111"} {
		if _, err := searchExaWith(context.Background(), q, "", never); err != errWebUnavailable {
			t.Error("invalid query accepted")
		}
	}
	future := time.Now().UTC().AddDate(0, 0, 2).Format(time.DateOnly)
	for _, date := range []string{"2025-02-29", "2025-01-01T12:00:00Z", "0000-01-01", "1970-01-01", "1989-12-31", "2025-1-1", "2025-01-01 extra", future, "2099-01-01"} {
		if _, err := searchExaWith(context.Background(), "fixture", date, never); err != errWebUnavailable {
			t.Errorf("invalid start date accepted: %q", date)
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := searchExaWith(ctx, "fixture", "", never); err != errWebUnavailable {
		t.Fatal("initial cancellation ignored")
	}
	ctx, cancel = context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	_, err := searchExaWith(ctx, "fixture", "", webRoundTrip(func(r *http.Request) (*http.Response, error) {
		<-r.Context().Done()
		return nil, r.Context().Err()
	}))
	if err != errWebUnavailable || ctx.Err() == nil {
		t.Fatal("caller deadline ignored")
	}
}

func exaTestCert(t *testing.T, host string) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	tpl := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: host}, DNSNames: []string{host},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true, IsCA: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(cert)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, pool
}

func TestExaTransportTLS(t *testing.T) {
	cert, pool := exaTestCert(t, "mcp.exa.ai")
	wrongCert, wrongPool := exaTestCert(t, "other.invalid")
	var mode, sawH2 atomic.Int32
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/mcp" || r.URL.RawQuery != "tools="+exaTool || r.Host != "mcp.exa.ai" {
			t.Error("unexpected loopback target")
			w.WriteHeader(400)
			return
		}
		if r.ProtoMajor == 2 {
			sawH2.Add(1)
		}
		switch mode.Load() {
		case 2:
			w.Header().Set("X-Pad", strings.Repeat("a", 40<<10))
			w.WriteHeader(200)
			return
		case 1:
			w.Header().Set("Content-Type", "application/json")
			w.Header().Set("Content-Encoding", "gzip")
			gz := gzip.NewWriter(w)
			_, _ = gz.Write([]byte(strings.Repeat(" ", maxWebPage+1024)))
			_ = gz.Close()
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Encoding", "gzip")
		gz := gzip.NewWriter(w)
		_, _ = gz.Write([]byte(exaEnvelope(`{"results":[{"title":"TLS OK","url":"https://tls.example/news","publishedDate":"2026-01-02T00:00:00.000Z","highlights":["Verified"]}]}`)))
		_ = gz.Close()
	}))
	srv.EnableHTTP2 = true
	srv.Config.ErrorLog = log.New(io.Discard, "", 0)
	srv.TLS = &tls.Config{Certificates: []tls.Certificate{cert}, NextProtos: []string{"h2", "http/1.1"}}
	srv.StartTLS()
	defer srv.Close()

	dial := func(roots *x509.CertPool) *http.Transport {
		base := exaTransport()
		tr := base.Clone()
		tr.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
			return base.DialContext(ctx, network, srv.Listener.Addr().String())
		}
		if roots != nil {
			tr.TLSClientConfig = &tls.Config{RootCAs: roots}
		}
		return tr
	}
	// System roots must reject the self-signed test certificate.
	if _, err := searchExaWith(context.Background(), "fixture", "", dial(nil)); err != errWebUnavailable {
		t.Fatal("accepted untrusted certificate")
	}
	// Trusted root over real IPv4 HTTP/2 TLS with transparent gzip succeeds.
	got, err := searchExaWith(context.Background(), "fixture", "", dial(pool))
	if err != nil || len(got) != 1 || got[0].PublishedDate != "2026-01-02" || got[0].Snippet != "Verified" || sawH2.Load() == 0 {
		t.Fatalf("loopback TLS failed: err=%v got=%v h2=%d", err, got, sawH2.Load())
	}
	// Oversized decoded gzip body and oversized response headers fail closed.
	for _, tc := range []struct {
		name string
		code int32
	}{{"bomb", 1}, {"bigheader", 2}} {
		mode.Store(tc.code)
		if _, err := searchExaWith(context.Background(), "fixture", "", dial(pool)); err != errWebUnavailable {
			t.Fatalf("expected failure for %s", tc.name)
		}
	}
	// Hostname mismatch fails even when the CA is trusted.
	srv.Close()
	srv2 := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, exaEnvelope(`{"results":[]}`))
	}))
	srv2.Config.ErrorLog = log.New(io.Discard, "", 0)
	srv2.TLS = &tls.Config{Certificates: []tls.Certificate{wrongCert}}
	srv2.StartTLS()
	defer srv2.Close()
	base := exaTransport()
	tr := base.Clone()
	tr.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return base.DialContext(ctx, network, srv2.Listener.Addr().String())
	}
	tr.TLSClientConfig = &tls.Config{RootCAs: wrongPool}
	if _, err := searchExaWith(context.Background(), "fixture", "", tr); err != errWebUnavailable {
		t.Fatal("accepted wrong-host certificate")
	}
}
