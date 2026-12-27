package main

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"io"
	"mime"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	maxWebQuery   = 256 // UTF-8 bytes
	maxWebPage    = 512 << 10
	maxWebResults = 4
	webSearchURL  = "https://html.duckduckgo.com/html/"
)

type webResult struct {
	Title   string `json:"title"`
	URL     string `json:"url"`
	Snippet string `json:"snippet"`
}

var errWebUnavailable = errors.New("DuckDuckGo web search unavailable.")

func validWebQuery(query string) bool {
	if len(query) == 0 || len(query) > maxWebQuery || !utf8.ValidString(query) || strings.TrimSpace(query) != query {
		return false
	}
	for _, r := range query {
		if !unicode.IsPrint(r) || unicode.Is(unicode.Bidi_Control, r) {
			return false
		}
	}
	return true
}

// The only request is a form submission to this fixed HTTPS endpoint.
// No provider state, cookies, environment proxy, redirects or result fetches.
func searchWeb(ctx context.Context, query string) ([]webResult, error) {
	return searchWebWith(ctx, query, webSearchTransport())
}

func webSearchTransport() *http.Transport {
	return &http.Transport{
		DisableKeepAlives: true, MaxResponseHeaderBytes: 32 << 10,
		TLSHandshakeTimeout: 4 * time.Second, ResponseHeaderTimeout: 5 * time.Second,
	}
}

func searchWebWith(ctx context.Context, query string, transport http.RoundTripper) ([]webResult, error) {
	if transport == nil || ctx.Err() != nil || !validWebQuery(query) {
		return nil, errWebUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	form := url.Values{"q": {query}}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, webSearchURL, strings.NewReader(form.Encode()))
	if err != nil {
		return nil, errWebUnavailable
	}
	req.GetBody = nil
	req.Header.Set("User-Agent", "InkBot (+https://github.com/CarlSchader/inkbot)")
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept", "text/html, application/xhtml+xml")
	client := http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errWebUnavailable
	}
	defer resp.Body.Close()
	kind, params, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	charset := strings.ToLower(params["charset"])
	if resp.StatusCode != http.StatusOK || err != nil || len(resp.Header.Values("Content-Type")) != 1 ||
		(kind != "text/html" && kind != "application/xhtml+xml") ||
		(charset != "" && charset != "utf-8" && charset != "us-ascii") ||
		len(resp.Header.Values("Content-Encoding")) != 0 || resp.ContentLength > maxWebPage {
		return nil, errWebUnavailable
	}
	// Limit the actual decoded response, including chunked and transparent gzip.
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxWebPage+1))
	if err != nil || len(data) > maxWebPage || !utf8.Valid(data) ||
		(resp.ContentLength >= 0 && int64(len(data)) != resp.ContentLength) {
		return nil, errWebUnavailable
	}
	return parseWebPage(ctx, data)
}

// A result is passive reference data only. Unwrap one official DDG redirect
// locally, retaining useful query parameters but not tracking or fragments.
func webTarget(raw string) string {
	if len(raw) > 4096 {
		return ""
	}
	switch {
	case strings.HasPrefix(raw, "//"):
		raw = "https:" + raw
	case strings.HasPrefix(raw, "/l/?"):
		raw = "https://duckduckgo.com" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil {
		return ""
	}
	if (u.Host == "duckduckgo.com" || u.Host == "html.duckduckgo.com") && u.Scheme == "https" && u.EscapedPath() == "/l/" {
		values, err := url.ParseQuery(u.RawQuery)
		if err != nil || len(values["uddg"]) != 1 {
			return ""
		}
		raw = values.Get("uddg")
		u, err = url.Parse(raw)
	}
	if err != nil || u.User != nil || u.Host != u.Hostname() || len(u.Host) > 253 ||
		(u.Scheme != "https" && u.Scheme != "http") || strings.ContainsAny(raw, "\\<>\" \t\n\r") {
		return ""
	}
	u.Host = strings.ToLower(u.Host)
	labels := strings.Split(u.Host, ".")
	if len(labels) < 2 || u.Host == "duckduckgo.com" || strings.HasSuffix(u.Host, ".duckduckgo.com") {
		return ""
	}
	for _, label := range labels {
		if !hostLabel.MatchString(label) {
			return ""
		}
	}
	// Only DNS names, not an IP literal or an intranet name. Never resolve it.
	tld := labels[len(labels)-1]
	if tld[0] < 'a' || tld[0] > 'z' || tld == "localhost" || tld == "local" || tld == "internal" {
		return ""
	}
	q, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return ""
	}
	for key := range q {
		k := strings.ToLower(key)
		switch k {
		case "access_token", "api_key", "apikey", "token", "password", "sessionid":
			return ""
		}
		if strings.HasPrefix(k, "utm_") || k == "gclid" || k == "fbclid" || k == "msclkid" {
			q.Del(key)
		}
	}
	u.RawQuery, u.ForceQuery, u.Fragment, u.RawFragment = q.Encode(), false, "", ""
	if u.Path == "" {
		u.Path = "/"
	}
	if result := u.String(); len(result) <= 1024 {
		return result
	}
	return ""
}

func webLabel(text string, limit int) string {
	text = strings.Map(func(r rune) rune {
		if r == '<' || r == '>' || !unicode.IsPrint(r) {
			return ' '
		}
		return r
	}, text)
	runes := []rune(strings.Join(strings.Fields(text), " "))
	if len(runes) > limit {
		return string(runes[:limit-1]) + "…"
	}
	return string(runes)
}

func webAttributes(tag xml.StartElement) (map[string]string, bool) {
	attrs := make(map[string]string)
	for _, a := range tag.Attr {
		if a.Name.Space != "" {
			continue
		}
		key := strings.ToLower(a.Name.Local)
		if _, duplicate := attrs[key]; duplicate {
			return nil, false
		}
		attrs[key] = a.Value
	}
	return attrs, true
}

type webCard struct {
	depth, captureDepth int
	url                 string
	title, snippet      strings.Builder
	capture             *strings.Builder
	skip                bool
}

func (c *webCard) field(tag, href string, classes []string, depth int) {
	if c.skip {
		return
	}
	switch {
	case slices.Contains(classes, "result__a"):
		if c.capture != nil || c.url != "" || tag != "a" {
			c.skip = true
			return
		}
		c.url = webTarget(href)
		c.skip = c.url == ""
		c.capture = &c.title
	case slices.Contains(classes, "result__snippet"):
		if c.capture != nil || c.url == "" || c.snippet.Len() != 0 || (href != "" && webTarget(href) != c.url) {
			c.skip = true
			return
		}
		c.capture = &c.snippet
	default:
		return
	}
	c.captureDepth = depth
}

// DuckDuckGo's HTML form returns XHTML-like result cards. Tokenize only that
// subset; never render the page, evaluate markup, or extract arbitrary links.
// Track actual closing tags rather than letting a tolerant HTML parser join a
// truncated card to its neighbor. A changed layout is not a negative search.
func parseWebPage(ctx context.Context, data []byte) ([]webResult, error) {
	d := xml.NewDecoder(bytes.NewReader(data))
	d.Strict, d.Entity = false, xml.HTMLEntity
	var stack []string
	var card *webCard
	var results []webResult
	seen := make(map[string]bool)
	body, ignored := 0, 0
	var seenBody, noResults bool
	for tokens := 0; tokens < 32768 && ctx.Err() == nil; tokens++ {
		token, err := d.RawToken()
		if err == io.EOF {
			// Require either useful organic cards or an explicit no-results
			// marker. Neither and both are ambiguous.
			if len(stack) != 0 || !seenBody || noResults == (len(results) > 0) {
				return nil, errWebUnavailable
			}
			return results, nil
		}
		if err != nil {
			break
		}
		switch t := token.(type) {
		case xml.StartElement:
			tag := strings.ToLower(t.Name.Local)
			if slices.Contains(xml.HTMLAutoClose, tag) {
				if tag == "br" && card != nil && card.capture != nil && ignored == 0 {
					card.capture.WriteByte(' ')
				}
				continue
			}
			if len(stack) >= 64 || len(t.Attr) > 64 || len(stack) == 0 && (tag != "html" || seenBody) {
				return nil, errWebUnavailable
			}
			stack = append(stack, tag)
			depth := len(stack)
			if tag == "body" {
				if seenBody || depth != 2 {
					return nil, errWebUnavailable
				}
				seenBody, body = true, depth
			}
			if body == 0 || ignored != 0 {
				continue
			}
			attrs, ok := webAttributes(t)
			if !ok {
				return nil, errWebUnavailable
			}
			class, id := strings.ToLower(attrs["class"]), strings.ToLower(attrs["id"])
			if id == "challenge-form" || strings.Contains(class, "anomaly-modal") || strings.Contains(class, "captcha") ||
				strings.Contains(attrs["action"], "/anomaly.js") {
				return nil, errWebUnavailable
			}
			_, hidden := attrs["hidden"]
			if hidden || attrs["aria-hidden"] == "true" || tag == "script" || tag == "style" || tag == "template" || tag == "noscript" || tag == "iframe" {
				ignored = depth
				continue
			}
			if strings.Contains(class, "result--ad") || strings.Contains(class, "results--ads") || strings.Contains(class, "badge--ad") ||
				strings.Contains(class, "sponsored") || strings.Contains(strings.ToLower(attrs["rel"]), "sponsored") {
				if card != nil {
					card.skip = true
				}
				ignored = depth
				continue
			}
			classes := strings.Fields(class)
			if slices.Contains(classes, "no-results") || slices.Contains(classes, "no-results__message") || slices.Contains(classes, "result--no-result") {
				noResults = true
			}
			if tag == "div" && slices.Contains(classes, "result") && slices.Contains(classes, "web-result") {
				if card != nil {
					return nil, errWebUnavailable
				}
				card = &webCard{depth: depth}
			}
			if card != nil {
				card.field(tag, attrs["href"], classes, depth)
			}
		case xml.CharData:
			if len(stack) == 0 && len(bytes.TrimSpace(t)) != 0 {
				return nil, errWebUnavailable
			}
			if ignored == 0 && card != nil && card.capture != nil && !card.skip {
				if card.capture.Len()+len(t) > 16<<10 {
					card.skip = true
				} else {
					card.capture.Write(t)
				}
			}
		case xml.EndElement:
			tag, depth := strings.ToLower(t.Name.Local), len(stack)
			if slices.Contains(xml.HTMLAutoClose, tag) {
				continue
			}
			if depth == 0 || stack[depth-1] != tag {
				return nil, errWebUnavailable
			}
			stack = stack[:depth-1]
			if ignored == depth {
				ignored = 0
			}
			if body == depth {
				body = 0
			}
			if card != nil && card.captureDepth == depth {
				card.capture = nil
			}
			if card != nil && card.depth == depth {
				if !card.skip && len(results) < maxWebResults && !seen[card.url] {
					r := webResult{Title: webLabel(card.title.String(), 140), URL: card.url, Snippet: webLabel(card.snippet.String(), 400)}
					if r.Title != "" && r.URL != "" && r.Snippet != "" {
						seen[r.URL] = true
						results = append(results, r)
					}
				}
				card = nil
			}
		}
	}
	return nil, errWebUnavailable
}
