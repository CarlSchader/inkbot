package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

// All HTML and responses are synthetic. No search or result host is contacted.
type webRoundTrip func(*http.Request) (*http.Response, error)

func (f webRoundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func webReply(body string) *http.Response {
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), ContentLength: int64(len(body)),
		Header: http.Header{"Content-Type": {"text/html; charset=UTF-8"}}}
}

func webPage(content string) string {
	return `<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<!--[if lt IE 7]><html class="ie6"><![endif]-->
<html xmlns="http://www.w3.org/1999/xhtml"><head><meta charset="utf-8"/><title>Search</title></head>
<body class="body--html"><form action="/html/" method="post"><input type="text" name="q"></form>
<div id="links" class="results">` + content + `</div></body></html>`
}

func webHit(target, title, snippet string) string {
	return fmt.Sprintf(`<div class="result results_links results_links_deep web-result ">
  <div class="links_main links_deep result__body"><h2 class="result__title">
  <a rel="nofollow" class="result__a" href="%[1]s">%[2]s</a></h2>
  <div class="result__extras"><a class="result__url" href="%[1]s"><img src="//icons.example/icon">not the title</a></div>
  <a href="%[1]s" class='result__snippet'>%[3]s</a></div></div>`, target, title, snippet)
}

func TestWebSearchOrganicResults(t *testing.T) {
	tr := webSearchTransport()
	if tr.Proxy != nil || tr.TLSClientConfig != nil || !tr.DisableKeepAlives || tr.MaxResponseHeaderBytes <= 0 {
		t.Fatal("search must use direct, bounded HTTPS defaults")
	}
	const query = `東京 + café & "clouds"`
	const direct = "https://example.org/guide?id=7"
	wrapped := "//duckduckgo.com/l/?uddg=" + url.QueryEscape(direct+"&utm_source=test#title") + "&amp;rut=TRACKING"
	page := webPage(
		strings.Replace(webHit("https://paid.example/", "ad", "not organic"), "web-result", "web-result result--ad", 1) +
			webHit("https://sponsor.example/", `advert<span class="badge--ad">Ad</span>`, "sponsored") +
			`<script>` + webHit("https://hidden.example/", "in script", "ignore") + `</script>` +
			`<div class="results--ads">` + webHit("https://ad.example/", "in paid section", "ignore") + `</div>` +
			`<div hidden="hidden">` + webHit("https://hidden.example/", "hidden", "ignore") + `</div>` +
			webHit(wrapped, ` <b>東京</b> &amp; café `, "A&nbsp; <b>weather</b>\n<br/> guide.\u202e") +
			webHit(direct, "duplicate", "should not replace first result") +
			webHit("https://html.duckduckgo.com/l/?uddg=https%3A%2F%2Fcloud.example%2F", "Cloud", `one<script>private</script> two`) +
			webHit("/l/?uddg=https%3A%2F%2Fplants.example%2Fbook", "🌱", "Growing &amp; tending") +
			webHit("http://Sky.Example/day?fbclid=test", "Sky", "Look up.") +
			webHit("https://extra.example/", "surplus", "over limit"))
	want := []webResult{{"東京 & café", direct, "A weather guide."}, {"Cloud", "https://cloud.example/", "one two"},
		{"🌱", "https://plants.example/book", "Growing & tending"}, {"Sky", "http://sky.example/day", "Look up."}}
	calls := 0
	got, err := searchWebWith(context.Background(), query, webRoundTrip(func(r *http.Request) (*http.Response, error) {
		calls++
		deadline, ok := r.Context().Deadline()
		if !ok || time.Until(deadline) > 6*time.Second || r.Method != "POST" || r.URL.String() != "https://html.duckduckgo.com/html/" || r.GetBody != nil {
			t.Fatal("search request was not pinned, bounded and single-use")
		}
		if !strings.HasPrefix(r.UserAgent(), "InkBot") || r.Header.Get("Content-Type") != "application/x-www-form-urlencoded" {
			t.Fatal("wrong user agent or content type")
		}
		for name := range r.Header {
			if name != "User-Agent" && name != "Content-Type" && name != "Accept" {
				t.Fatal("unexpected request header")
			}
		}
		if r.ParseForm() != nil || len(r.PostForm) != 1 || !slices.Equal(r.PostForm["q"], []string{query}) {
			t.Fatal("request contained more than the search terms")
		}
		return webReply(page), nil
	}))
	if err != nil || calls != 1 || !slices.Equal(got, want) {
		t.Fatalf("unexpected organic results from synthetic page: calls=%d err=%v got=%v", calls, err, got)
	}
}

func TestWebSearchNoResultsAndFailures(t *testing.T) {
	const empty = `<div class="no-results"><div class="no-results__message">No results found for <strong>fixture</strong></div></div>`
	ok := webPage(webHit("https://example.org/", "Heading", "Body"))
	for _, tc := range []struct {
		name, body string
		empty      bool
	}{
		{"empty", webPage(empty), true},
		{"unexpected layout", webPage("nothing here"), false},
		{"challenge", webPage(`<form id="challenge-form" action="//duckduckgo.com/anomaly.js"></form>` + empty), false},
		{"captcha after result", webPage(webHit("https://example.org", "Title", "Body") + `<div class="anomaly-modal__mask"></div>`), false},
		{"ambiguous", webPage(empty + webHit("https://example.org", "Title", "Body")), false},
		{"ads only", webPage(webHit("https://duckduckgo.com/y.js?ad_domain=test", "Sponsored", "Paid")), false},
		{"no excerpt", webPage(webHit("https://example.org", "Title", "")), false},
		{"unclosed", strings.TrimSuffix(ok, "</html>"), false},
		{"trailing data", ok + "malformed", false},
		{"multiple pages", ok + ok, false},
		{"duplicate target", strings.Replace(ok, `href=`, `href="https://wrong.example/" href=`, 1), false},
		{"mismatched closing tag", strings.Replace(ok, "</h2>", "</p>", 1), false},
		{"malformed encoding", strings.Replace(ok, "Heading", "bad-\xff", 1), false},
		{"excess nesting", webPage(strings.Repeat("<div>", 70) + empty + strings.Repeat("</div>", 70)), false},
		{"excess tokens", webPage(strings.Repeat("<br/>", 33000) + empty), false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data, err := searchWebWith(context.Background(), "private-fixture", webRoundTrip(func(*http.Request) (*http.Response, error) {
				return webReply(tc.body), nil
			}))
			if len(data) != 0 || tc.empty != (err == nil) || err != nil && !errors.Is(err, errWebUnavailable) {
				t.Fatal("did not distinguish genuine no-results from an unavailable service")
			}
		})
	}
	for _, status := range []int{0, 202, 301, 302, 303, 307, 308, 403, 429, 503} {
		calls := 0
		data, err := searchWebWith(context.Background(), "private-fixture", webRoundTrip(func(*http.Request) (*http.Response, error) {
			calls++
			if status == 0 {
				return nil, errors.New("private-fixture")
			}
			r := webReply(ok)
			r.StatusCode = status
			r.Header.Set("Location", "https://example.org/private-fixture")
			r.Header.Set("Set-Cookie", "private-fixture=1")
			return r, nil
		}))
		if calls != 1 || data != nil || err != errWebUnavailable || strings.Contains(err.Error(), "private-fixture") {
			t.Fatalf("unexpected redirects, retry or error for status %d", status)
		}
	}
}

func TestWebSearchTargetsAndLimits(t *testing.T) {
	for _, target := range []string{"", "#relative", "/where", "data:text/plain,private", "javascript:abc", "file:///tmp/private",
		"https://example.org/path?access_token=private", "https://user:private@example.org", "https://user@duckduckgo.com/l/?uddg=https://example.org", "https://127.0.0.1/", "http://localhost:1234/",
		"http://[::1]/", "http://host.local/", "https://host..example/", "https://host.invalid:bad", "https://example.org/a\nb", "https://example.org/" + strings.Repeat("a", 1025),
		"//duckduckgo.com/l/?uddg=javascript%3Abad", "/l/?uddg=https://a.example&uddg=https://b.example", "//duckduckgo.com/l/?uddg=https://duckduckgo.com/l/"} {
		if webTarget(target) != "" {
			t.Error("unsafe or ambiguous URL accepted")
		}
	}
	page := webPage(webHit("https://example.org/", strings.Repeat("⚡", 500), strings.Repeat("木", 700)))
	good := func(*http.Request) (*http.Response, error) { return webReply(page), nil }
	data, err := searchWebWith(context.Background(), "fixture", webRoundTrip(good))
	if err != nil || len(data) != 1 || utf8.RuneCountInString(data[0].Title) > 140 || utf8.RuneCountInString(data[0].Snippet) > 400 ||
		!utf8.ValidString(data[0].Title) || !utf8.ValidString(data[0].Snippet) {
		t.Fatal("bad Unicode limit")
	}
	for _, kind := range []string{"application/json", "", "text/html; charset=unknown"} {
		_, err := searchWebWith(context.Background(), "fixture", webRoundTrip(func(*http.Request) (*http.Response, error) {
			r := webReply(page)
			r.Header.Set("Content-Type", kind)
			return r, nil
		}))
		if err == nil {
			t.Fatal("non-HTML response accepted")
		}
	}
	_, err = searchWebWith(context.Background(), "fixture", webRoundTrip(func(*http.Request) (*http.Response, error) {
		r := webReply(page)
		r.ContentLength++
		return r, nil
	}))
	if err == nil {
		t.Fatal("truncated transport accepted")
	}
	large := strings.NewReader(page + strings.Repeat(" ", maxWebPage))
	before := large.Len()
	_, err = searchWebWith(context.Background(), "fixture", webRoundTrip(func(*http.Request) (*http.Response, error) {
		r := webReply("")
		r.Uncompressed, r.ContentLength, r.Body = true, -1, io.NopCloser(large)
		return r, nil
	}))
	if err == nil || before-large.Len() > maxWebPage+1 {
		t.Fatal("decoded body not bounded")
	}
}

func TestWebSearchInputAndCancellation(t *testing.T) {
	never := webRoundTrip(func(*http.Request) (*http.Response, error) {
		t.Fatal("request issued after invalid query or cancellation")
		return nil, nil
	})
	for _, q := range []string{"", " ", "a\nb", "a\tb", "bad\x00term", "\xff", "private\u202efixture", strings.Repeat("ä", 129)} {
		if _, err := searchWebWith(context.Background(), q, never); err == nil {
			t.Error("invalid query accepted")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := searchWebWith(ctx, "fixture", never); err == nil {
		t.Fatal("initial cancellation ignored")
	}
	ctx, cancel = context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	_, err := searchWebWith(ctx, "fixture", webRoundTrip(func(r *http.Request) (*http.Response, error) {
		<-r.Context().Done()
		return nil, r.Context().Err()
	}))
	if err != errWebUnavailable || ctx.Err() == nil {
		t.Fatal("caller deadline ignored")
	}
}
