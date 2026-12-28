package main

import (
	"errors"
	"net/url"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	maxWebQuery   = 256 // UTF-8 bytes
	maxWebPage    = 512 << 10
	maxWebResults = 4
)

type webResult struct {
	Title         string `json:"title"`
	URL           string `json:"url"`
	Snippet       string `json:"snippet"`
	PublishedDate string `json:"publishedDate,omitempty"`
}

var errWebUnavailable = errors.New("Web search unavailable.")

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

// Results are passive references. Keep only absolute public-looking HTTP(S)
// URLs without credentials, tracking or fragments. Never follow or resolve them.
func webTarget(raw string) string {
	if len(raw) > 4096 {
		return ""
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || u.Host != u.Hostname() || len(u.Host) > 253 ||
		(u.Scheme != "https" && u.Scheme != "http") || strings.ContainsAny(raw, "\\<>\" \t\n\r") {
		return ""
	}
	u.Host = strings.ToLower(u.Host)
	labels := strings.Split(u.Host, ".")
	if len(labels) < 2 {
		return ""
	}
	for _, label := range labels {
		if !hostLabel.MatchString(label) {
			return ""
		}
	}
	// Only DNS names, not an IP literal or an intranet name.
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
