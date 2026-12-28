package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Exercise the listener as a browser, without invoking OpenAI, a real SSH
// tunnel, an installed bridge, or the caller's home directory.
type setupBrowser struct {
	t      *testing.T
	flow   *planLogin
	cookie *http.Cookie
}

func openSetup(t *testing.T, transport loginTransport) *setupBrowser {
	t.Helper()
	if transport == nil {
		transport = func(*http.Request) *http.Response { t.Fatal("unexpected network request"); return nil }
	}
	client := openAIHTTP()
	client.Transport = transport
	b := &setupBrowser{t: t, flow: newSetupLogin(client)}
	b.flow.wizard.loadRouter = nil // No catalog traffic without an injected fixture.
	invite := b.flow.invite
	if len(invite) != len("/connect/")+48 || b.get("/").Code != 403 || b.get(invite+"?extra").Code != 403 {
		t.Fatal("invitation not private or accepted a query")
	}
	response := b.get(invite)
	if response.Code != 303 || response.Header().Get("Location") != "/" || response.Header().Get("Referrer-Policy") != "no-referrer" {
		t.Fatal("invitation did not redirect to clean URL")
	}
	b.cookie = response.Result().Cookies()[0]
	if !b.cookie.HttpOnly || b.cookie.SameSite != http.SameSiteLaxMode || b.cookie.Path != "/" || b.cookie.MaxAge > 600 || b.get(invite).Code != 404 {
		t.Fatal("insecure cookie or invitation replay")
	}
	return b
}

func (b *setupBrowser) visit(r *http.Request) *httptest.ResponseRecorder {
	b.t.Helper()
	if b.cookie != nil {
		r.AddCookie(b.cookie)
	}
	w := httptest.NewRecorder()
	b.flow.ServeHTTP(w, r)
	if w.Header().Get("Cache-Control") != "no-store" || w.Header().Get("Access-Control-Allow-Origin") != "" ||
		!strings.Contains(w.Header().Get("Content-Security-Policy"), "frame-ancestors 'none'") {
		b.t.Fatal("unsafe response headers")
	}
	for _, sensitive := range []string{"test-key-private", "submitted-model", "private-base", "private-code", "fake-user-grant", "fake-renewal"} {
		if strings.Contains(w.Body.String(), sensitive) || strings.Contains(fmt.Sprint(w.Header()), sensitive) {
			b.t.Fatal("echoed submitted settings or authorization data")
		}
	}
	return w
}

func (b *setupBrowser) get(path string) *httptest.ResponseRecorder {
	return b.visit(httptest.NewRequest("GET", loginBase+path, nil))
}

func (b *setupBrowser) post(path string, values url.Values) *httptest.ResponseRecorder {
	b.t.Helper()
	if values == nil {
		values = make(url.Values)
	}
	if !values.Has("form") {
		values.Set("form", b.flow.wizard.form)
	}
	r := httptest.NewRequest("POST", loginBase+path, strings.NewReader(values.Encode()))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	r.Header.Set("Origin", loginBase)
	return b.visit(r)
}

func (b *setupBrowser) step(path string, values url.Values, want string) {
	b.t.Helper()
	stamp := b.flow.wizard.form
	res := b.post(path, values)
	if res.Code != 303 || res.Header().Get("Location") != "/" || b.flow.wizard.step != want || b.flow.wizard.form == stamp {
		b.t.Fatalf("unexpected wizard transition %s (%d)", path, res.Code)
	}
	page := b.get("/")
	if page.Code != 200 || !strings.Contains(page.Body.String(), `name="form" value="`+b.flow.wizard.form+`"`) {
		b.t.Fatal("missing fresh form")
	}
}

func (b *setupBrowser) finished(res *httptest.ResponseRecorder, mode string) {
	b.t.Helper()
	select {
	case <-b.flow.done:
	default:
		b.t.Fatal("wizard did not complete")
	}
	if res.Code != 200 || b.flow.result != mode || b.flow.cookie != "" || b.flow.tokens != nil || b.flow.pending != nil ||
		res.Result().Cookies()[0].MaxAge >= 0 || b.get("/").Code != 403 || b.post("/cancel", nil).Code != 403 {
		b.t.Fatal("incorrect selection or terminal state was reusable")
	}
}

func TestSetupSaveAndReuse(t *testing.T) {
	for _, mode := range []string{"live", "openai", "openrouter", "custom"} {
		t.Run(mode, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			b := openSetup(t, nil)
			if mode == "openrouter" {
				b.step("/select", url.Values{"mode": {mode}}, "catalog")
				b.step("/manual", nil, "settings")
			} else {
				b.step("/select", url.Values{"mode": {mode}}, "settings")
			}
			if b.flow.wizard.saved || strings.Contains(b.get("/").Body.String(), `action="/reuse"`) {
				t.Fatal("offered reuse before setup")
			}
			b.step("/save", url.Values{"model": {"submitted-model"}, "api_key": {"test-key-private\ninvalid"}}, "settings")
			if b.flow.wizard.message == "" || setupModeSaved(mode) {
				t.Fatal("invalid settings were persisted")
			}
			settings := url.Values{"model": {"submitted-model"}, "api_key": {"test-key-private"}}
			if mode == "custom" {
				settings.Set("base_url", "http://127.0.0.1:1234/private-base/v1")
				b.step("/save", settings, "settings")
				if setupModeSaved(mode) {
					t.Fatal("plaintext HTTP without consent")
				}
				settings.Del("form")
				settings.Set("allow_http", "yes")
				settings.Set("disable_streaming", "yes")
				settings.Set("api_key", "")
			}
			if mode == "openai" {
				settings.Set("tools", "yes")
			}
			b.finished(b.post("/save", settings), mode)
			if !setupModeSaved(mode) {
				t.Fatal("no settings saved")
			}
			if mode != "live" {
				p, err := loadProviderProfile(mode)
				if err != nil || p.Model != "submitted-model" || p.APIKey != settings.Get("api_key") || p.Tools != (mode == "openai") || p.DisableStreaming != (mode == "custom") {
					t.Fatal("saved profile did not match explicit settings")
				}
			}
			prior := settingsFile(mode)
			b = openSetup(t, nil)
			step := "settings"
			if mode == "openrouter" {
				step = "routerSaved"
			}
			b.step("/select", url.Values{"mode": {mode}}, step)
			if !b.flow.wizard.saved || !strings.Contains(b.get("/").Body.String(), `action="/reuse"`) {
				t.Fatal("missing reuse choice")
			}
			b.finished(b.post("/reuse", nil), mode)
			if !os.SameFile(prior, settingsFile(mode)) {
				t.Fatal("reuse modified the selected profile")
			}
			if _, err := os.Lstat(filepath.Join(home, ".config", "inkbot-chatgpt")); !os.IsNotExist(err) {
				t.Fatal("created unrelated ChatGPT files")
			}
		})
	}
}

func TestSetupRouterPicker(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := openSetup(t, nil)
	calls := 0
	const chosen = "example/second:free"
	b.flow.wizard.loadRouter = func(context.Context) ([]openRouterModel, error) {
		calls++
		return []openRouterModel{
			{ID: "vendor/first", Name: `</script><img src="https://example.invalid/">`, Vendor: `a" onclick="alert(1)`, Images: "no"},
			{ID: chosen, Name: "Sample & Co", Vendor: "example", Images: "yes", Tools: "yes"},
		}, nil
	}
	b.step("/select", url.Values{"mode": {"openai"}}, "settings")
	b.step("/back", nil, "pick")
	if calls != 0 {
		t.Fatal("catalog requested for a different provider")
	}
	b.step("/select", url.Values{"mode": {"openrouter"}}, "catalog")
	page := b.get("/")
	markup := page.Body.String()
	policy := page.Header().Get("Content-Security-Policy")
	digest := sha256.Sum256([]byte(routerFilter))
	if strings.Count(markup, "<script") != 1 || !strings.Contains(markup, "<script>"+routerFilter+"</script>") ||
		!strings.Contains(policy, "default-src 'none'") || !strings.Contains(policy, "form-action 'self'") ||
		!strings.HasSuffix(policy, "script-src 'sha256-"+base64.StdEncoding.EncodeToString(digest[:])+"'") {
		t.Fatal("expected exactly the pinned inline script and no other script capability")
	}
	for _, want := range []string{`action="/manual"`, `action="/model"`, `name="model" value="` + chosen + `"`,
		"<code>" + chosen + "</code>", "Sample &amp; Co", "&lt;/script&gt;", ">No images<", ">Images<", ">Tools<"} {
		if !strings.Contains(markup, want) {
			t.Errorf("missing picker markup %q", want)
		}
	}
	for _, bad := range []string{`name="api_key"`, `action="/save"`, ` onclick="`, `<img`, `aria-selected="true"`, `fetch(`, `innerHTML`} {
		if strings.Contains(markup, bad) {
			t.Errorf("unexpected picker markup %q", bad)
		}
	}
	// Model rows are ordinary POST buttons, including without JavaScript.
	// Only the current public catalog can populate the review step.
	for _, v := range []url.Values{
		{}, {"model": {"submitted-model"}}, {"model": {chosen, chosen}},
		{"model": {chosen}, "api_key": {"test-key-private"}},
	} {
		b.step("/model", v, "catalog")
	}
	old := b.flow.wizard.form
	b.step("/model", url.Values{"model": {chosen}}, "settings")
	if b.post("/model", url.Values{"form": {old}, "model": {"vendor/first"}}).Code != 409 {
		t.Fatal("stale model choice was accepted")
	}
	key := b.get("/")
	if strings.Contains(key.Header().Get("Content-Security-Policy"), "script-src") ||
		strings.Contains(key.Body.String(), "<script") || strings.Contains(key.Body.String(), "vendor/first") ||
		!strings.Contains(key.Body.String(), "<code>"+chosen+"</code>") || !strings.Contains(key.Body.String(), `name="api_key"`) {
		t.Fatal("review must show the exact choice and no catalog or filter")
	}
	b.step("/catalog", nil, "catalog")
	b.step("/model", url.Values{"model": {chosen}}, "settings")
	b.step("/save", url.Values{"model": {"vendor/first"}, "api_key": {"test-key-private"}}, "settings")
	if setupModeSaved("openrouter") || calls != 1 {
		t.Fatal("choice was overridden or catalog was fetched again")
	}
	b.finished(b.post("/save", url.Values{"api_key": {"test-key-private"}, "tools": {"yes"}}), "openrouter")
	p, err := loadProviderProfile("openrouter")
	if err != nil || p.Model != chosen || !p.Tools {
		t.Fatal("did not save the explicitly reviewed ID")
	}
}

func TestSetupRouterOfflineAndReuse(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	calls := 0
	open := func() *setupBrowser {
		b := openSetup(t, nil)
		b.flow.wizard.loadRouter = func(context.Context) ([]openRouterModel, error) {
			calls++
			return nil, errors.New("private-base")
		}
		return b
	}
	b := open()
	b.step("/select", url.Values{"mode": {"openrouter"}}, "catalog")
	if body := b.get("/").Body.String(); !strings.Contains(body, "Enter ID manually") || strings.Contains(body, "<script") || strings.Contains(body, "api_key") {
		t.Fatal("no script-free fallback")
	}
	b.step("/manual", nil, "settings")
	for _, id := range []string{"sk-private", "https://example.invalid", "test-key-private"} {
		b.step("/save", url.Values{"model": {id}, "api_key": {"test-key-private"}}, "settings")
	}
	b.finished(b.post("/save", url.Values{"model": {"vendor/model:nitro"}, "api_key": {"test-key-private"}}), "openrouter")
	for _, action := range []string{"reuse", "replace"} {
		b = open()
		b.step("/select", url.Values{"mode": {"openrouter"}}, "routerSaved")
		if body := b.get("/").Body.String(); strings.Contains(body, "vendor/model:nitro") || strings.Contains(body, "<script") || calls != 1 {
			t.Fatal("saved choice exposed profile or triggered a lookup")
		}
		if action == "reuse" {
			b.finished(b.post("/reuse", nil), "openrouter")
			continue
		}
		b.step("/catalog", nil, "catalog")
		b.step("/manual", nil, "settings")
		if err := saveSetupProfile("openrouter", providerSettings{Model: "different", APIKey: "test-key-private"}); err != nil {
			t.Fatal(err)
		}
		b.step("/save", url.Values{"model": {"submitted-model"}, "api_key": {"test-key-private"}}, "settings")
		b.finished(b.post("/cancel", nil), "")
	}
	p, err := loadProviderProfile("openrouter")
	if err != nil || p.Model != "different" || calls != 2 {
		t.Fatal("stale replacement or cancellation changed settings")
	}
}

func TestSetupBackCancelAndStaleForms(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	b := openSetup(t, nil)
	b.step("/select", url.Values{"mode": {"chatgpt"}}, "chatgpt")
	b.step("/back", nil, "pick")
	b.step("/select", url.Values{"mode": {"custom"}}, "settings")
	stamp := b.flow.wizard.form
	b.step("/back", nil, "pick")
	b.step("/select", url.Values{"mode": {"live"}}, "settings")
	if b.post("/save", url.Values{"form": {stamp}, "api_key": {"test-key-private"}}).Code != 409 {
		t.Fatal("stale provider form accepted")
	}
	b.step("/save", url.Values{"api_key": {"test-key-private"}, "mode": {"openai"}}, "settings")
	b.step("/save", url.Values{"api_key": {"test-key-private", "duplicate"}}, "settings")
	b.finished(b.post("/cancel", nil), "")
	b = openSetup(t, nil)
	b.finished(b.post("/select", url.Values{"mode": {"demo"}}), "demo")
	if _, err := os.Stat(filepath.Join(home, ".config")); !os.IsNotExist(err) {
		t.Fatal("demo, canceled form or browsing created settings")
	}
}

func TestSetupRejectsProfileReplacement(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	for _, action := range []string{"/reuse", "/save"} {
		settings := providerSettings{Model: "submitted-model", APIKey: "test-key-private"}
		if err := saveSetupProfile("openai", settings); err != nil {
			t.Fatal(err)
		}
		b := openSetup(t, nil)
		b.step("/select", url.Values{"mode": {"openai"}}, "settings")
		settings.Model = "replacement"
		if err := saveSetupProfile("openai", settings); err != nil {
			t.Fatal(err)
		}
		var params url.Values
		if action == "/save" {
			params = url.Values{"api_key": {"test-key-private"}, "model": {"submitted-model"}}
		}
		b.step(action, params, "settings")
		p, err := loadProviderProfile("openai")
		if b.flow.wizard.message == "" || err != nil || p.Model != "replacement" {
			t.Fatal("stale profile accepted or overwritten")
		}
	}
}

func TestSetupRequestGuards(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	b := openSetup(t, nil)
	for _, test := range []struct{ host, origin, media, extra string }{
		{"localhost:47832", loginBase, "application/x-www-form-urlencoded", ""},
		{loginAddr, "", "application/x-www-form-urlencoded", ""},
		{loginAddr, "null", "application/x-www-form-urlencoded", ""},
		{loginAddr, "https://other.invalid", "application/x-www-form-urlencoded", ""},
		{loginAddr, loginBase, "text/plain", ""},
		{loginAddr, loginBase, "application/x-www-form-urlencoded", strings.Repeat("a", 33<<10)},
	} {
		r := httptest.NewRequest("POST", loginBase+"/select", strings.NewReader("form="+b.flow.wizard.form+"&mode=demo"+test.extra))
		r.Host = test.host
		r.Header.Set("Content-Type", test.media)
		if test.origin != "" {
			r.Header.Set("Origin", test.origin)
		}
		if b.visit(r).Code != 403 {
			t.Fatal("unsafe wizard request accepted")
		}
	}
	if b.post("/select", url.Values{"mode": {"demo"}, "form": {""}}).Code != 409 || b.post("/select?mode=demo", nil).Code != 403 {
		t.Fatal("missing form or query accepted")
	}
	r := httptest.NewRequest("POST", loginBase+"/select", strings.NewReader("mode=demo&form="+b.flow.wizard.form))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	r.Header.Add("Origin", loginBase)
	r.Header.Add("Origin", "https://other.invalid")
	if b.visit(r).Code != 403 {
		t.Fatal("duplicate Origin accepted")
	}
	b.flow.expires = time.Now().Add(-time.Second)
	if b.post("/select", url.Values{"mode": {"demo"}}).Code != 410 || b.flow.result != "" {
		t.Fatal("expired form succeeded")
	}
}

func TestSetupChatGPTConsentAndReuse(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	var auth url.Values
	requests := 0
	client := func(r *http.Request) *http.Response {
		requests++
		switch r.URL.String() {
		case tokenURL:
			if r.ParseForm() != nil || r.PostForm.Get("code") != "private-code" || r.PostForm.Get("client_id") != "oaiapp_test" {
				t.Fatal("wrong code exchange")
			}
			return testPlanResponse(200, fmt.Sprintf(`{"token_type":"Bearer","access_token":"fake-user-grant","refresh_token":"fake-renewal","id_token":%q,"expires_in":3600,"scope":%q}`, testID(t, key, testClaims(auth.Get("nonce"))), planScopes))
		case issuer + "/.well-known/jwks.json":
			return testPlanResponse(200, publicJWKS(key))
		case resourceURL + "/models":
			if r.Header.Get("Authorization") != "Bearer fake-user-grant" {
				t.Fatal("wrong model catalog authorization")
			}
			return testPlanResponse(200, `{"models":[{"slug":"eligible","visibility":"list"},{"slug":"not-listed","visibility":"hide"}]}`)
		default:
			t.Fatal("unexpected service or inference")
		}
		return nil
	}
	b := openSetup(t, client)
	b.step("/select", url.Values{"mode": {"chatgpt"}}, "chatgpt")
	start := b.post("/authorize", nil)
	destination, err := url.Parse(start.Header().Get("Location"))
	if err != nil {
		t.Fatal("invalid authorization redirect")
	}
	auth = destination.Query()
	if start.Code != 303 || destination.Scheme != "https" || destination.Host != "auth.openai.com" || auth.Get("nonce") == "" || auth.Get("code_challenge_method") != "S256" || requests != 0 {
		t.Fatal("invalid initial OAuth request")
	}
	callback := "/auth/callback?state=" + auth.Get("state") + "&client_id=oaiapp_test&code=private-code"
	if w := b.get(callback); w.Code != 303 || w.Header().Get("Location") != "/" || requests != 3 || setupModeSaved("chatgpt") {
		t.Fatal("premature activation or callback failure")
	}
	if b.get(callback).Code != 404 || requests != 3 {
		t.Fatal("callback replayed")
	}
	if page := b.get("/").Body.String(); !strings.Contains(page, "eligible") || strings.Contains(page, "not-listed") {
		t.Fatal("model filtering failed")
	}
	b.step("/activate", url.Values{"model": {"submitted-model"}}, "models")
	if setupModeSaved("chatgpt") {
		t.Fatal("accepted unlisted model")
	}
	b.finished(b.post("/activate", url.Values{"model": {"eligible"}}), "chatgpt")
	if !setupModeSaved("chatgpt") || requests != 3 {
		t.Fatal("missing saved authorization or unexpected calls")
	}
	b = openSetup(t, nil)
	b.step("/select", url.Values{"mode": {"chatgpt"}}, "chatgpt")
	b.finished(b.post("/reuse", nil), "chatgpt")
	b = openSetup(t, nil)
	b.step("/select", url.Values{"mode": {"chatgpt"}}, "chatgpt")
	b.post("/authorize", url.Values{"account": {"oaiapp_test"}})
	stale := b.flow.pending.state
	b.step("/back", nil, "pick")
	if b.get("/auth/callback?state="+stale+"&code=private-code").Code != 404 {
		t.Fatal("stale OAuth callback accepted")
	}
	b.finished(b.post("/cancel", nil), "")
	if !setupModeSaved("chatgpt") {
		t.Fatal("cancel removed previous authorization")
	}
	b = openSetup(t, nil)
	b.step("/select", url.Values{"mode": {"chatgpt"}}, "chatgpt")
	store, err := openPlanStore(b.flow.path, false)
	if err != nil {
		t.Fatal(err)
	}
	store.Generation = "new-sign-in"
	err = store.save()
	store.dir.Close()
	if err != nil {
		t.Fatal(err)
	}
	b.step("/reuse", nil, "chatgpt")
	if b.flow.wizard.message == "" || b.flow.result != "" {
		t.Fatal("stale account reuse accepted")
	}
}

func TestSetupListenerCancellation(t *testing.T) {
	for _, expired := range []bool{false, true} {
		f := newSetupLogin(openAIHTTP())
		ctx, cancel := context.WithCancel(context.Background())
		if expired {
			f.expires = time.Now().Add(-time.Second)
		} else {
			cancel()
		}
		ln, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		var prompts bytes.Buffer
		mode, err := f.listen(ctx, ln, &prompts)
		cancel()
		ln.Close()
		if err == nil || mode != "" || !strings.HasSuffix(prompts.String(), "\n"+loginBase+f.invite+"\n") || strings.Contains(err.Error(), f.invite) {
			t.Fatal("cancellation did not fail privately")
		}
	}
	if err := runSetup([]string{"--invalid-private"}); err == nil || strings.Contains(err.Error(), "private") {
		t.Fatal("invalid setup argument accepted or echoed")
	}
}
