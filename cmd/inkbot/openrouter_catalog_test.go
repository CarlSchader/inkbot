package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

const routerFixture = `{"data":[
 {"id":"vendor/mist:free","name":"Vendor:   Mist","architecture":{"input_modalities":["text","image"]},"supported_parameters":["tools","stop"],"description":"private-fixture"},
 {"id":"other/cloud-2","name":"Cloud 二","architecture":{"input_modalities":["text"]},"supported_parameters":[]},
 {"id":"openrouter/auto","name":"\u001b[31mCONTROL","supported_parameters":null},
 {"id":"~vendor/alias:nitro","name":"bad\nlabel","supported_parameters":[false]},
 {"id":"plain","name":"bad\u202elabel"},
 {"id":"vendor/mist:free","name":"ignored duplicate"},
 {"id":"unsafe/\u001b[32m"},{"id":"../escape"},{"id":"not an id"},null
]}`

type routerTransportStub func(*http.Request) (*http.Response, error)

func (f routerTransportStub) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func routerResponse(data string) *http.Response {
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(data)), ContentLength: int64(len(data)),
		Header: http.Header{"Content-Type": {"application/json; charset=utf-8"}}}
}

func TestOpenRouterCatalogAnonymous(t *testing.T) {
	profileHome(t)
	t.Setenv("HTTPS_PROXY", "https://proxy.invalid")
	tr := openRouterTransport()
	if tr.Proxy != nil || tr.TLSClientConfig != nil || !tr.DisableKeepAlives || tr.MaxResponseHeaderBytes == 0 {
		t.Fatal("expected bounded independent HTTPS transport")
	}
	calls := 0
	rows, err := fetchOpenRouterCatalog(context.Background(), routerTransportStub(func(r *http.Request) (*http.Response, error) {
		calls++
		deadline, ok := r.Context().Deadline()
		if !ok || time.Until(deadline) > 5*time.Second || r.Method != "GET" || r.Body != nil ||
			r.URL.String() != "https://openrouter.ai/api/v1/models" || len(r.Header) != 2 ||
			r.Header.Get("Accept") != "application/json" || r.UserAgent() != "InkBot" {
			t.Fatal("unexpected request data, credentials, endpoint or timeout")
		}
		return routerResponse(routerFixture), nil
	}))
	want := []openRouterModel{
		{"vendor/mist:free", "Vendor: Mist", "vendor", "yes", "yes"},
		{"other/cloud-2", "Cloud 二", "other", "no", "no"},
		{"openrouter/auto", "openrouter/auto", "openrouter", "", ""},
		{"~vendor/alias:nitro", "~vendor/alias:nitro", "~vendor", "", ""},
		{"plain", "plain", "", "", ""},
	}
	if err != nil || calls != 1 || !slices.Equal(rows, want) {
		t.Fatal("catalog order, deduplication, badges or sanitized labels incorrect")
	}
	if label := catalogName(strings.Repeat("木", 400), "id"); !utf8.ValidString(label) || utf8.RuneCountInString(label) > 100 {
		t.Fatal("long name exceeded character limit")
	}
}

func TestOpenRouterCatalogErrors(t *testing.T) {
	for _, status := range []int{0, 301, 302, 307, 401, 429, 503} {
		calls := 0
		got, err := fetchOpenRouterCatalog(context.Background(), routerTransportStub(func(*http.Request) (*http.Response, error) {
			calls++
			if status == 0 {
				return nil, errors.New("private-fixture")
			}
			resp := routerResponse(routerFixture)
			resp.StatusCode = status
			resp.Header.Set("Location", "https://redirect.invalid/private-fixture")
			return resp, nil
		}))
		if calls != 1 || got != nil || err != errOpenRouterCatalog {
			t.Fatalf("status %d: retried, redirected or returned an unsanitized error", status)
		}
	}
	for _, data := range []string{"", "{}", "{", routerFixture + routerFixture, `{"data":[]}`, `{"data":[{"id":"invalid id"}]}`,
		`{"data":[` + strings.Repeat("{},", maxCatalogModels) + `{"id":"last"}]}`, routerFixture + strings.Repeat(" ", maxCatalogBytes)} {
		body := strings.NewReader(data)
		got, err := fetchOpenRouterCatalog(context.Background(), routerTransportStub(func(*http.Request) (*http.Response, error) {
			resp := routerResponse("")
			resp.Uncompressed, resp.ContentLength, resp.Body = true, -1, io.NopCloser(body)
			return resp, nil
		}))
		if err != errOpenRouterCatalog || got != nil || len(data)-body.Len() > maxCatalogBytes+1 {
			t.Fatal("accepted malformed, empty or oversized response")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := fetchOpenRouterCatalog(ctx, routerTransportStub(func(*http.Request) (*http.Response, error) {
		t.Fatal("network reached after cancellation")
		return nil, nil
	})); err != errOpenRouterCatalog {
		t.Fatal("cancellation ignored")
	}
}

func TestOpenRouterCatalogIDs(t *testing.T) {
	for _, id := range []string{"openrouter/auto", "provider/model:free", "~vendor/alias:nitro", "model:floor", strings.Repeat("a", 256)} {
		if !validOpenRouterID(id) {
			t.Error("rejected a valid ID")
		}
	}
	for _, id := range []string{"", " ", "vendor/", "/path", "~/private", "vendor/../name", "v//x", "./m", "sk-or-test-value", "vendor/sk-test", "https://example", "v/name\n", "v/\x1b[33m", strings.Repeat("b", 257)} {
		if validOpenRouterID(id) {
			t.Error("accepted unsafe ID")
		}
	}
}
