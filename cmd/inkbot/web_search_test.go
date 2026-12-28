package main

import (
	"encoding/json"
	"strings"
	"testing"
	"unicode/utf8"
)

func TestWebSearchTargetsAndLimits(t *testing.T) {
	for _, target := range []string{"", "#relative", "/where", "//example.org/", "data:text/plain,private", "javascript:abc", "file:///tmp/private",
		"https://example.org/path?access_token=private", "https://user:private@example.org", "https://user@host.example/", "https://127.0.0.1/", "http://localhost:1234/",
		"http://[::1]/", "http://host.local/", "https://host..example/", "https://host.invalid:bad", "https://example.org/a\nb", "https://example.org/" + strings.Repeat("a", 1025),
		"https://host.internal/", "https://host.example/?%61pi_key=private", "https://host.example/?TOKEN=private", "https://host.example/?x=%ZZ"} {
		if webTarget(target) != "" {
			t.Error("unsafe or ambiguous URL accepted")
		}
	}
	if webTarget("https://Sky.Example/news?utm_source=private&id=7&gclid=x#fragment") != "https://sky.example/news?id=7" || webTarget("http://example.org") != "http://example.org/" {
		t.Fatal("unusable or unfiltered reference")
	}
	for _, n := range []int{140, 400} {
		label := webLabel("\t<東京>\u202e  \n"+strings.Repeat("⚡", n), n)
		if !strings.HasPrefix(label, "東京 ⚡") || !strings.HasSuffix(label, "…") || utf8.RuneCountInString(label) != n || !utf8.ValidString(label) {
			t.Fatal("bad Unicode label or limit")
		}
	}
	data, _ := json.Marshal(webResult{Title: "T", URL: "https://site.example/", Snippet: "S"})
	if strings.Contains(string(data), "publishedDate") {
		t.Fatal("missing date should be omitted")
	}
}
