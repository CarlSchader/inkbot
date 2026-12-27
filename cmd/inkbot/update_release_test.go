package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

// All requests, including redirects, terminate in a synthetic RoundTripper.
type releaseTransport func(*http.Request) (*http.Response, error)

func (f releaseTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

const (
	fixtureVersion = "12.34.56"
	fixtureBytes   = "synthetic archive body"
	fixtureCDN     = "https://release-assets.githubusercontent.com/github-production-release-asset/1513158259/10203040-abcd-4000-9000-0123456789ab?sig=private-fixture"
)

func fixtureRelease(version string) releaseInfo {
	return releaseInfo{Version: version, Bytes: int64(len(fixtureBytes)), SHA256: fmt.Sprintf("%x", sha256.Sum256([]byte(fixtureBytes)))}
}

func releaseFixture(version string) string {
	info := fixtureRelease(version)
	return fmt.Sprintf(`{
		"id":123,"url":"https://api.github.com/repos/CarlSchader/inkbot/releases/123",
		"assets_url":"https://api.github.com/repos/CarlSchader/inkbot/releases/123/assets",
		"html_url":"https://github.com/CarlSchader/inkbot/releases/tag/v%[1]s",
		"tag_name":"v%[1]s","draft":false,"prerelease":false,
		"body":"New **pen** strokes.\n\nBack up first.\n\ncurl https://example.invalid/private-fixture",
		"assets":[{"id":41,"name":"inkbot-setup"},{
			"id":42,"url":"https://api.github.com/repos/CarlSchader/inkbot/releases/assets/42",
			"name":"inkbot-%[1]s.tar.gz","size":%[2]d,"digest":"sha256:%[3]s","state":"uploaded",
			"browser_download_url":"https://github.com/CarlSchader/inkbot/releases/download/v%[1]s/inkbot-%[1]s.tar.gz"
		}]
	}`, version, info.Bytes, info.SHA256)
}

func releaseResponse(code int, data string) *http.Response {
	return &http.Response{StatusCode: code, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(data)), ContentLength: int64(len(data))}
}

func TestReleaseVersionOrder(t *testing.T) {
	for _, pair := range [][2]string{{"0.0.1", "0.0.0"}, {"0.10.0", "0.9.99"}, {"1.0.0", "0.999.999"}, {"4294967295.0.0", "42.0.0"}} {
		a, b := pair[0], pair[1]
		if !newerVersion(a, b) || newerVersion(b, a) || newerVersion(a, a) {
			t.Fatal("incorrect version ordering")
		}
	}
	for _, bad := range []string{"", "v1.0.0", "1.2", "1.2.3.4", "01.0.0", "1.02.0", "1.2.03", "1..3", "+1.0.0", "-1.0.0", "1.0.0-rc1", "1.0.0+build", "1.0.0\n", "4294967296.0.0", "1.0.18446744073709551616", "../1.0.0", "١.0.0"} {
		if _, ok := releaseVersion(bad); ok || newerVersion(bad, "0.0.0") || newerVersion("1.2.3", bad) {
			t.Errorf("accepted invalid version %q", bad)
		}
	}
}

func TestReleaseMetadataAndAnonymousDownload(t *testing.T) {
	if tr := officialReleases().transport.(*http.Transport); tr.Proxy != nil || !tr.DisableCompression || tr.MaxResponseHeaderBytes == 0 {
		t.Fatal("unexpected environment or response defaults")
	}
	t.Setenv("GITHUB_TOKEN", "private-fixture")
	t.Setenv("HTTPS_PROXY", "http://private-fixture.invalid")
	for _, version := range []string{fixtureVersion, appVersion, "0.0.0"} {
		calls := 0
		c := releaseClient{transport: releaseTransport(func(r *http.Request) (*http.Response, error) {
			calls++
			deadline, ok := r.Context().Deadline()
			if r.Method != "GET" || r.Body != nil || !ok || time.Until(deadline) > 120*time.Second || r.Header.Get("User-Agent") != "InkBot" {
				t.Fatal("unexpected method, body, identifying header or timeout")
			}
			for h := range r.Header {
				if h != "User-Agent" && !(calls == 1 && (h == "Accept" || h == "X-Github-Api-Version")) {
					t.Fatal("unexpected request header")
				}
			}
			switch calls {
			case 1:
				if r.URL.String() != "https://api.github.com/repositories/1513158259/releases/latest" || time.Until(deadline) > 15*time.Second {
					t.Fatal("metadata not pinned to the official repository")
				}
				return releaseResponse(200, releaseFixture(version)), nil
			case 2:
				if r.URL.String() != "https://github.com/CarlSchader/inkbot/releases/download/v12.34.56/inkbot-12.34.56.tar.gz" {
					t.Fatal("wrong release URL")
				}
				resp := releaseResponse(302, "")
				resp.Header.Set("Location", fixtureCDN)
				resp.Header.Set("Set-Cookie", "private-fixture=test")
				return resp, nil
			case 3:
				if r.URL.String() != fixtureCDN {
					t.Fatal("wrong asset route")
				}
				resp := releaseResponse(200, fixtureBytes)
				resp.ContentLength = -1 // chunked
				return resp, nil
			}
			t.Fatal("unexpected retry")
			return nil, nil
		})}
		got, err := c.check(context.Background())
		want := fixtureRelease(version)
		want.Notes = "New pen strokes."
		if err != nil || got != want || calls != 1 {
			t.Fatal("check rejected valid metadata or downloaded an asset")
		}
		var output bytes.Buffer
		err = c.download(context.Background(), got, &output)
		if version == fixtureVersion {
			if err != nil || output.String() != fixtureBytes || calls != 3 {
				t.Fatal("valid download rejected")
			}
		} else if err == nil || calls != 1 || output.Len() != 0 {
			t.Fatal("allowed reinstall or downgrade")
		}
	}
}

func TestReleaseRejectsUntrustedMetadata(t *testing.T) {
	valid := releaseFixture(fixtureVersion)
	for _, pair := range [][2]string{
		{`"draft":false`, `"draft":true`}, {`"draft":false`, `"draft":null`}, {`"draft":false,`, ``},
		{`"prerelease":false`, `"prerelease":true`}, {`"prerelease":false`, `"preRelease":false`},
		{`"draft":false`, `"draft":true,"dr\u0061ft":false`}, {`"id":123`, `"id":124`},
		{`CarlSchader/inkbot`, `private-fixture/inkbot`}, {`/123/assets`, `/124/assets`}, {`https://github.com/`, `https://github.com.evil.invalid/`},
		{`"tag_name":"v12.34.56"`, `"tag_name":"v/absolute"`}, {`v12.34.56`, `v12.34.56-rc`}, {`v12.34.56`, `v12.34.56+meta`},
		{`"assets":[`, `"assets":[{"id":43,"name":"inkbot-12.34.56.tar.gz"},`}, {`"inkbot-setup"`, `"INKBOT-12.34.56.tar.gz"`},
		{`"id":41`, `"id":42`}, {`"size":22`, `"ſize":22`}, {`"assets":[`, `"assets":null,"other":[`},
		{`"name":"inkbot-12.34.56`, `"name":"/absolute/inkbot-12.34.56`}, {`/download/v12.34.56/`, `/download/v12.34.56/../`},
		{`/assets/42`, `/assets/43`}, {`"uploaded"`, `"pending"`}, {`"size":22`, `"size":0`}, {`"size":22`, `"size":33554433`},
		{`"size":22`, `"size":-1`}, {`"size":22`, `"size":1.1`}, {`"digest":`, `"unknown":`}, {`"digest":`, `"digest":"private-fixture","digest":`},
		{`sha256:`, `sha512:`}, {`sha256:`, `sha256:0`}, {`sha256:`, `sha256:!`},
	} {
		bad := strings.Replace(valid, pair[0], pair[1], 1)
		if bad == valid {
			t.Fatalf("bad test fixture %s", pair[0])
		}
		info, err := parseRelease([]byte(bad))
		if err == nil || info != (releaseInfo{}) || strings.Contains(err.Error(), "private-fixture") {
			t.Errorf("accepted invalid field %s", pair[0])
		}
	}
	for _, bad := range []string{`{}`, valid + valid, valid + strings.Repeat(" ", maxReleaseJSON), strings.Replace(valid, "New", "\xff", 1)} {
		if _, err := parseRelease([]byte(bad)); err == nil {
			t.Fatal("accepted invalid JSON or oversized response")
		}
	}
}

func TestReleaseRedirectsAndErrorsStayPrivate(t *testing.T) {
	for _, target := range []string{
		strings.Replace(fixtureCDN, "https:", "http:", 1), strings.Replace(fixtureCDN, ".com/", ".com.evil.invalid/", 1),
		strings.Replace(fixtureCDN, ".com/", ".com:443/", 1), strings.Replace(fixtureCDN, "https://", "https://user:private-fixture@", 1),
		strings.Replace(fixtureCDN, "1513158259", "123", 1), strings.Replace(fixtureCDN, "10203040", "%310203040", 1),
		"https://github.com/private-fixture", "https://127.0.0.1/private-fixture", fixtureCDN + "#private-fixture", "/private-fixture",
	} {
		hits := 0
		c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
			hits++
			resp := releaseResponse(302, "private-fixture")
			resp.Header.Set("Location", target)
			return resp, nil
		})}
		err := c.download(context.Background(), fixtureRelease(fixtureVersion), io.Discard)
		if hits != 1 || err == nil || strings.Contains(err.Error(), "private-fixture") {
			t.Fatal("unsafe redirect followed or exposed")
		}
	}
	for _, code := range []int{0, 301, 403, 429, 503} {
		hits := 0
		c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
			hits++
			if code == 0 {
				return nil, errors.New("private-fixture")
			}
			resp := releaseResponse(code, "private-fixture")
			resp.Header.Set("Location", fixtureCDN)
			return resp, nil
		})}
		if _, err := c.check(context.Background()); err == nil || hits != 1 || strings.Contains(err.Error(), "private-fixture") {
			t.Fatal("metadata redirect, retry or error disclosure")
		}
	}
}

func TestReleaseSizeAndChecksumLimits(t *testing.T) {
	rel := fixtureRelease(fixtureVersion)
	for _, body := range []string{fixtureBytes[:8], fixtureBytes + strings.Repeat("x", 256), strings.ToUpper(fixtureBytes)} {
		r := strings.NewReader(body)
		c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, ContentLength: -1, Body: io.NopCloser(r)}, nil
		})}
		var out bytes.Buffer
		if c.download(context.Background(), rel, &out) == nil || int64(out.Len()) > rel.Bytes || int64(len(body)-r.Len()) > rel.Bytes+1 {
			t.Fatal("accepted corrupt data or exceeded byte budget")
		}
	}
	c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
		t.Fatal("network reached for invalid input")
		return nil, nil
	})}
	for _, bad := range []releaseInfo{{}, {Version: "../../etc", SHA256: rel.SHA256, Bytes: 1}, {Version: rel.Version, Bytes: 1, SHA256: "invalid"}, {Version: rel.Version, SHA256: rel.SHA256, Bytes: maxReleaseBytes + 1}} {
		if c.download(context.Background(), bad, io.Discard) == nil {
			t.Fatal("unvalidated download")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := c.check(ctx); err == nil || c.download(ctx, rel, io.Discard) == nil {
		t.Fatal("cancellation ignored")
	}
}

func TestReleaseCancellationAfterWrite(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	body := strings.Repeat("b", 128<<10)
	rel := releaseInfo{Version: fixtureVersion, Bytes: int64(len(body)), SHA256: fmt.Sprintf("%x", sha256.Sum256([]byte(body)))}
	c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) { return releaseResponse(200, body), nil })}
	var out bytes.Buffer
	err := c.download(ctx, rel, releaseSink(func(p []byte) (int, error) { cancel(); return out.Write(p) }))
	if err == nil || out.Len() == 0 || out.Len() >= len(body) {
		t.Fatal("canceled download did not stop writing partial data")
	}
}

type releaseSink func([]byte) (int, error)

func (f releaseSink) Write(data []byte) (int, error) { return f(data) }

func TestReleaseStorageFailures(t *testing.T) {
	c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
		return releaseResponse(200, fixtureBytes), nil
	})}
	for _, sink := range []releaseSink{
		func(p []byte) (int, error) { return len(p) - 1, nil },
		func(p []byte) (int, error) { return len(p), errors.New("private-fixture: disk full") },
	} {
		if err := c.download(context.Background(), fixtureRelease(fixtureVersion), sink); err != errReleaseStorage {
			t.Fatal("expected a fixed local storage error")
		}
	}
}

func TestReleaseResponseGuards(t *testing.T) {
	for _, n := range []int64{-1, maxReleaseJSON + 1} {
		r := strings.NewReader(strings.Repeat(" ", maxReleaseJSON*2))
		c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, ContentLength: n, Body: io.NopCloser(r)}, nil
		})}
		if _, err := c.check(context.Background()); err != errReleaseInvalid || r.Len() < maxReleaseJSON-1 || n > 0 && r.Len() != maxReleaseJSON*2 {
			t.Fatal("metadata read exceeded limit")
		}
	}
	c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
		resp := releaseResponse(200, releaseFixture(fixtureVersion))
		resp.ContentLength++
		return resp, nil
	})}
	if _, err := c.check(context.Background()); err != errReleaseNetwork {
		t.Fatal("truncated metadata accepted")
	}
	for _, variant := range []string{"length", "compression", "chain", "duplicate-location"} {
		calls := 0
		c := releaseClient{transport: releaseTransport(func(*http.Request) (*http.Response, error) {
			calls++
			resp := releaseResponse(200, fixtureBytes)
			switch variant {
			case "length":
				resp.ContentLength++
			case "compression":
				resp.Header.Set("Content-Encoding", "gzip")
			default:
				resp.StatusCode = 302
				resp.Header.Set("Location", fixtureCDN)
				if variant == "duplicate-location" {
					resp.Header.Add("Location", "https://example.invalid")
				}
			}
			return resp, nil
		})}
		var out bytes.Buffer
		err := c.download(context.Background(), fixtureRelease(fixtureVersion), &out)
		if err == nil || out.Len() != 0 || (variant == "chain" && calls != 2) || (variant != "chain" && calls != 1) {
			t.Errorf("unsafe response accepted: %s", variant)
		}
	}
}

func TestReleaseNotesPlainSummary(t *testing.T) {
	for _, line := range []string{"```sh", "~~~", "    do-this", "curl something", "[Update](https://example.invalid)", "https://example.invalid", "<b>not HTML</b>", "**Install**", "example.invalid", "# Instructions", "`bash inkbot-setup`"} {
		if releaseNotes("## Changes\n\nA **better** \u202eview.\r\n"+line+"\nprivate-fixture") != "A better view." {
			t.Errorf("unexpected markup in notes for %q", line)
		}
	}
	text := releaseNotes(strings.Repeat("⛰", maxReleaseNotes*2))
	if !utf8.ValidString(text) || utf8.RuneCountInString(text) != maxReleaseNotes || !strings.HasSuffix(text, "…") {
		t.Fatal("notes not bounded on Unicode characters")
	}
}
