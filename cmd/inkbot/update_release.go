package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	appVersion             = "0.12.0"
	maxReleaseBytes  int64 = 32 << 20
	maxReleaseJSON         = 1 << 20
	maxReleaseNotes        = 600
	releaseRepoID          = "1513158259"
	releaseRepo            = "CarlSchader/inkbot"
	latestReleaseURL       = "https://api.github.com/repositories/" + releaseRepoID + "/releases/latest"
	releaseAPI             = "https://api.github.com/repos/" + releaseRepo + "/releases/"
	releaseWeb             = "https://github.com/" + releaseRepo + "/releases/"
)

type releaseInfo struct {
	Version, Notes, SHA256 string
	Bytes                  int64
}

var (
	errReleaseNetwork = errors.New("Could not reach GitHub for updates. Check Wi-Fi and try again later.")
	errReleaseLimit   = errors.New("GitHub is limiting update checks. Try again later.")
	errReleaseInvalid = errors.New("Could not verify the official InkBot release. Use the desktop installer.")
	errReleaseFile    = errors.New("The update download was incomplete or did not match GitHub’s checksum. Nothing was installed.")
	errReleaseStorage = errors.New("Could not save the update. Check available space and permissions.")
	releaseField      = regexp.MustCompile(`^[a-z][a-z0-9_]{0,63}$`)
	releaseCDNPath    = regexp.MustCompile(`^/github-production-release-asset/` + releaseRepoID + `/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
)

func releaseVersion(s string) ([3]uint32, bool) {
	var version [3]uint32
	if len(s) < 5 || len(s) > 32 {
		return version, false
	}
	for i := range version {
		part, rest, more := strings.Cut(s, ".")
		if more != (i < 2) || len(part) == 0 || (len(part) > 1 && part[0] == '0') {
			return version, false
		}
		n, err := strconv.ParseUint(part, 10, 32)
		if err != nil {
			return version, false
		}
		version[i], s = uint32(n), rest
	}
	return version, true
}

func newerVersion(candidate, current string) bool {
	a, okA := releaseVersion(candidate)
	b, okB := releaseVersion(current)
	return okA && okB && slices.Compare(a[:], b[:]) > 0
}

func releaseArchive(version string) string { return "inkbot-" + version + ".tar.gz" }

func releaseDownloadURL(version string) string {
	return releaseWeb + "download/v" + version + "/" + releaseArchive(version)
}

// Share neither credentials nor HTTP state with the model providers. There is
// no configured URL, environment proxy, cookie jar or user-specific identifier.
type releaseClient struct{ transport http.RoundTripper }

func officialReleases() releaseClient {
	return releaseClient{transport: &http.Transport{
		DisableKeepAlives: true, DisableCompression: true, MaxResponseHeaderBytes: 64 << 10,
		TLSHandshakeTimeout: 8 * time.Second, ResponseHeaderTimeout: 12 * time.Second,
	}}
}

// Empty version means metadata, otherwise fetch only that exact release's
// archive. Never follow a URL supplied by release notes or the asset list.
func (c releaseClient) get(ctx context.Context, version string) (*http.Response, error) {
	if ctx.Err() != nil {
		return nil, errReleaseNetwork
	}
	endpoint := latestReleaseURL
	if version != "" {
		endpoint = releaseDownloadURL(version)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil || c.transport == nil {
		return nil, errReleaseInvalid
	}
	req.Header.Set("User-Agent", "InkBot")
	if version == "" {
		req.Header.Set("Accept", "application/vnd.github+json")
		req.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	}
	client := http.Client{Transport: c.transport, CheckRedirect: func(next *http.Request, via []*http.Request) error {
		u := next.URL
		if version == "" || len(via) != 1 || len(next.Response.Header.Values("Location")) != 1 ||
			u.Scheme != "https" || u.Host != "release-assets.githubusercontent.com" ||
			u.User != nil || u.Fragment != "" || u.RawPath != "" || !releaseCDNPath.MatchString(u.Path) {
			return http.ErrUseLastResponse
		}
		next.Header = req.Header.Clone() // omit Go's automatic Referer
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errReleaseNetwork // error may contain a signed asset URL
	}
	if resp.StatusCode != http.StatusOK || resp.Uncompressed || len(resp.Header.Values("Content-Encoding")) != 0 {
		resp.Body.Close()
		switch resp.StatusCode {
		case 403, 429:
			return nil, errReleaseLimit
		case 500, 502, 503, 504:
			return nil, errReleaseNetwork
		}
		return nil, errReleaseInvalid
	}
	return resp, nil
}

func checkRelease(ctx context.Context) (releaseInfo, error) {
	return officialReleases().check(ctx)
}

func (c releaseClient) check(ctx context.Context) (releaseInfo, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	resp, err := c.get(ctx, "")
	if err != nil {
		return releaseInfo{}, err
	}
	defer resp.Body.Close()
	if resp.ContentLength > maxReleaseJSON {
		return releaseInfo{}, errReleaseInvalid
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxReleaseJSON+1))
	if err != nil || ctx.Err() != nil || resp.ContentLength >= 0 && resp.ContentLength != int64(len(data)) {
		return releaseInfo{}, errReleaseNetwork
	}
	return parseRelease(data)
}

// Reject duplicate keys (including escaped spellings) instead of trusting a
// last-wins interpretation of a version, digest, state or download URL.
func releaseObject(data []byte, dst any) bool {
	d := json.NewDecoder(bytes.NewReader(data))
	if start, err := d.Token(); err != nil || start != json.Delim('{') {
		return false
	}
	seen := make(map[string]bool)
	for d.More() {
		field, err := d.Token()
		key, ok := field.(string)
		if err != nil || !ok || !releaseField.MatchString(key) || seen[key] || len(seen) >= 128 {
			return false
		}
		seen[key] = true
		var skip json.RawMessage
		if d.Decode(&skip) != nil {
			return false
		}
	}
	return json.Unmarshal(data, dst) == nil
}

func parseRelease(data []byte) (releaseInfo, error) {
	var meta struct {
		ID                int64
		URL, Body         string
		Tag               string `json:"tag_name"`
		Page              string `json:"html_url"`
		AssetsURL         string `json:"assets_url"`
		Draft, Prerelease *bool
		Assets            json.RawMessage
	}
	var none releaseInfo
	if len(data) > maxReleaseJSON || !utf8.Valid(data) || !releaseObject(data, &meta) || meta.ID <= 0 ||
		meta.Draft == nil || *meta.Draft || meta.Prerelease == nil || *meta.Prerelease {
		return none, errReleaseInvalid
	}
	version, tagged := strings.CutPrefix(meta.Tag, "v")
	if _, ok := releaseVersion(version); !ok || !tagged || meta.Page != releaseWeb+"tag/"+meta.Tag ||
		meta.URL != releaseAPI+strconv.FormatInt(meta.ID, 10) || meta.AssetsURL != meta.URL+"/assets" {
		return none, errReleaseInvalid
	}
	var assets []json.RawMessage
	if err := decodeList(meta.Assets, &assets, 128); err != nil {
		return none, errReleaseInvalid
	}
	var result releaseInfo
	seen := make(map[int64]bool)
	name, download := releaseArchive(version), releaseDownloadURL(version)
	for _, raw := range assets {
		var a struct {
			ID, Size                 int64
			Name, State, Digest, URL string
			Download                 string `json:"browser_download_url"`
		}
		if !releaseObject(raw, &a) || a.ID <= 0 || a.Name == "" || seen[a.ID] {
			return none, errReleaseInvalid
		}
		seen[a.ID] = true
		if !strings.EqualFold(strings.TrimSpace(a.Name), name) && a.Download != download {
			continue
		}
		digest, prefixed := strings.CutPrefix(a.Digest, "sha256:")
		if result.Version != "" || a.Name != name || a.Download != download ||
			a.URL != releaseAPI+"assets/"+strconv.FormatInt(a.ID, 10) || a.State != "uploaded" ||
			a.Size < 1 || a.Size > maxReleaseBytes || !prefixed || !validReleaseDigest(digest) {
			return none, errReleaseInvalid
		}
		result = releaseInfo{Version: version, Notes: releaseNotes(meta.Body), SHA256: strings.ToLower(digest), Bytes: a.Size}
	}
	if result.Version == "" {
		return none, errReleaseInvalid
	}
	return result, nil
}

func validReleaseDigest(digest string) bool {
	if len(digest) != 2*sha256.Size {
		return false
	}
	_, err := hex.DecodeString(digest)
	return err == nil
}

// Use only the introductory prose. Do not present code blocks, installation
// commands, markup, URLs or download instructions as part of the update UI.
var releaseBoilerplate = regexp.MustCompile(`(?i)://|www\.|\b(mailto|javascript|file|data):|([a-z0-9-]+\.)+[a-z]{2,}\b|\b(curl|wget|ssh|sh|bash|sudo|scp|chmod|inkbot-setup|sha256sums?)\b|^(back up|install|download|checksums?|setup)\b`)

func releaseNotes(body string) string {
	var lines []string
	for scanned := 0; scanned < 16 && len(lines) < 6 && body != ""; scanned++ {
		var line string
		line, body, _ = strings.Cut(body, "\n")
		if len(line) > 8192 || strings.HasPrefix(line, "    ") || strings.HasPrefix(line, "\t") {
			break
		}
		line = strings.Map(func(r rune) rune {
			if unicode.Is(unicode.Cf, r) {
				return -1
			}
			if !unicode.IsPrint(r) {
				return ' '
			}
			return r
		}, line)
		line = strings.ReplaceAll(strings.Join(strings.Fields(line), " "), "**", "")
		if line == "" || strings.HasPrefix(line, "#") {
			if len(lines) != 0 {
				break
			}
			continue
		}
		if strings.ContainsAny(line, "`[]<>|$\\") || strings.Contains(line, "&&") || strings.HasPrefix(line, "~~~") ||
			releaseBoilerplate.MatchString(strings.TrimLeft(line, "-*• ")) {
			break
		}
		lines = append(lines, line)
	}
	text := []rune(strings.Join(lines, "\n"))
	if len(text) > maxReleaseNotes {
		return string(text[:maxReleaseNotes-1]) + "…"
	}
	return string(text)
}

// The staging owner must discard dst on any error, including cancellation.
func downloadRelease(ctx context.Context, rel releaseInfo, dst io.Writer) error {
	return officialReleases().download(ctx, rel, dst)
}

func (c releaseClient) download(ctx context.Context, rel releaseInfo, dst io.Writer) error {
	if dst == nil || !newerVersion(rel.Version, appVersion) || rel.Bytes <= 0 || rel.Bytes > maxReleaseBytes || !validReleaseDigest(rel.SHA256) {
		return errReleaseInvalid
	}
	ctx, cancel := context.WithTimeout(ctx, 120*time.Second)
	defer cancel()
	resp, err := c.get(ctx, rel.Version)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.ContentLength >= 0 && resp.ContentLength != rel.Bytes {
		return errReleaseFile
	}
	h := sha256.New()
	buf := make([]byte, 32<<10)
	for left := rel.Bytes; left > 0; {
		chunk := buf[:min(int64(len(buf)), left)]
		if _, err := io.ReadFull(resp.Body, chunk); err != nil || ctx.Err() != nil {
			return errReleaseFile
		}
		if n, err := dst.Write(chunk); err != nil || n != len(chunk) {
			return errReleaseStorage
		}
		h.Write(chunk)
		left -= int64(len(chunk))
	}
	// Even a chunked response must end at precisely the authenticated length.
	var extra [1]byte
	if _, err := io.ReadFull(resp.Body, extra[:]); err != io.EOF || ctx.Err() != nil ||
		!strings.EqualFold(hex.EncodeToString(h.Sum(nil)), rel.SHA256) {
		return errReleaseFile
	}
	return nil
}
