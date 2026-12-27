package main

import (
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type loginTransport func(*http.Request) *http.Response

func (f loginTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r), nil }
func testPlanResponse(status int, body string) *http.Response {
	return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}
}
func testID(t *testing.T, key *rsa.PrivateKey, claims map[string]any) string {
	t.Helper()
	encode := base64.RawURLEncoding.EncodeToString
	data, err := json.Marshal(claims)
	if err != nil {
		t.Fatal(err)
	}
	input := encode([]byte(`{"alg":"RS256","kid":"test"}`)) + "." + encode(data)
	h := sha256.Sum256([]byte(input))
	sig, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, h[:])
	if err != nil {
		t.Fatal(err)
	}
	return input + "." + encode(sig)
}
func publicJWKS(k *rsa.PrivateKey) string {
	return `{"keys":[{"kid":"test","kty":"RSA","use":"sig","alg":"RS256","e":"AQAB","n":"` + base64.RawURLEncoding.EncodeToString(k.N.Bytes()) + `"}]}`
}
func testClaims(nonce string) map[string]any {
	return map[string]any{"iss": issuer, "sub": "user", "email": "me@example.invalid", "nonce": nonce, "aud": "oaiapp_test", "exp": time.Now().Unix() + 100, "iat": time.Now().Unix()}
}

func TestIdentityValidation(t *testing.T) {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	h := openAIHTTP()
	h.Transport = loginTransport(func(r *http.Request) *http.Response {
		if r.URL.String() != issuer+"/.well-known/jwks.json" || r.Header.Get("Authorization") != "" {
			t.Fatal("wrong JWKS request")
		}
		return testPlanResponse(200, publicJWKS(k))
	})
	check := func(token string, ok bool) {
		t.Helper()
		_, err := verifyIdentity(context.Background(), h, token, "oaiapp_test", "nonce")
		if (err == nil) != ok {
			t.Fatalf("unexpected identity verdict: %v", err)
		}
	}
	valid := testID(t, k, testClaims("nonce"))
	check(valid, true)
	check(valid+"xx", false)
	check("not.a.token", false)
	for field, value := range map[string]any{"iss": "other", "aud": "other", "azp": "other", "nonce": "other", "sub": "", "exp": 0, "nbf": time.Now().Unix() + 3600} {
		t.Run(field, func(t *testing.T) {
			claims := testClaims("nonce")
			claims[field] = value
			check(testID(t, k, claims), false)
		})
	}
}

func TestBrowserConnectionAndTurn(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("ANTHROPIC_API_KEY", "must-not-use")
	path, err := configDir()
	if err != nil {
		t.Fatal(err)
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	client := openAIHTTP()
	var auth url.Values
	var exchanges, turns, refreshes, revocations int
	client.Transport = loginTransport(func(r *http.Request) *http.Response {
		switch r.URL.String() {
		case tokenURL:
			if err := r.ParseForm(); err != nil {
				t.Fatal(err)
			}
			p := r.PostForm
			if p.Get("client_id") != "oaiapp_test" || p.Get("resource") != resourceURL || r.Header.Get("Authorization") != "" {
				t.Fatal("incorrect grant client or resource")
			}
			if p.Get("grant_type") == "refresh_token" {
				refreshes++
				if p.Get("refresh_token") != "renew-test" || p.Has("scope") {
					t.Fatal("incorrect refresh grant")
				}
				return testPlanResponse(200, `{"token_type":"Bearer","access_token":"access-two","refresh_token":"renew-two","expires_in":3600}`)
			}
			exchanges++
			verifier := sha256.Sum256([]byte(p.Get("code_verifier")))
			if base64.RawURLEncoding.EncodeToString(verifier[:]) != auth.Get("code_challenge") || p.Get("grant_type") != "authorization_code" || p.Get("redirect_uri") != callbackURL || p.Get("code") != "test-code" {
				t.Fatal("incorrect PKCE or grant")
			}
			return testPlanResponse(200, fmt.Sprintf(`{"token_type":"Bearer","access_token":"access-one","refresh_token":"renew-test","expires_in":30,"scope":%q,"id_token":%q}`, planScopes, testID(t, key, testClaims(auth.Get("nonce")))))
		case issuer + "/.well-known/jwks.json":
			return testPlanResponse(200, publicJWKS(key))
		case resourceURL + "/models":
			if r.Header.Get("Authorization") != "Bearer access-one" {
				t.Fatal("model catalog grant")
			}
			return testPlanResponse(200, `{"models":[{"slug":"ignored","visibility":"hide"},{"slug":"test-model","display_name":"Example","visibility":"list"}]}`)
		case resourceURL + "/responses":
			turns++
			if r.Header.Get("Authorization") != "Bearer access-two" {
				t.Fatal("expected rotated token")
			}
			var req struct {
				Model         string
				Store, Stream bool
			}
			if json.NewDecoder(r.Body).Decode(&req) != nil || req.Model != "test-model" || req.Store || !req.Stream {
				t.Fatal("wrong Responses model or flags")
			}
			return testPlanResponse(200, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Answer\"}\n\ndata: {\"type\":\"response.completed\"}\n\n")
		case issuer + "/api/accounts/oauth/revoke":
			revocations++
			if r.ParseForm() != nil || r.PostForm.Get("token") != "renew-two" {
				t.Fatal("did not revoke the rotated grant")
			}
			return testPlanResponse(200, "")
		default:
			t.Fatal("unknown endpoint")
			return nil
		}
	})
	f, err := newPlanLogin(path, client)
	if err != nil {
		t.Fatal(err)
	}
	var cookie *http.Cookie
	visit := func(method, target string, body url.Values) *httptest.ResponseRecorder {
		t.Helper()
		r := httptest.NewRequest(method, loginBase+target, strings.NewReader(body.Encode()))
		if cookie != nil {
			r.AddCookie(cookie)
		}
		if method == "POST" {
			r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
			r.Header.Set("Origin", loginBase)
		}
		w := httptest.NewRecorder()
		f.ServeHTTP(w, r)
		for _, s := range []string{"access-one", "access-two", "renew-test", "renew-two", "test-code"} {
			if strings.Contains(w.Body.String(), s) {
				t.Fatal("credentials in browser response")
			}
		}
		return w
	}
	if visit("GET", "/", nil).Code != 403 {
		t.Fatal("expected private login page")
	}
	invite := f.invite
	w := visit("GET", invite, nil)
	if w.Code != 303 {
		t.Fatal("bad invitation")
	}
	cookie = w.Result().Cookies()[0]
	if !cookie.HttpOnly || visit("GET", invite, nil).Code != 404 || !strings.Contains(visit("GET", "/", nil).Body.String(), "Continue with ChatGPT") {
		t.Fatal("invalid login welcome page")
	}
	w = visit("POST", "/authorize", nil)
	location, err := url.Parse(w.Header().Get("Location"))
	if err != nil {
		t.Fatal(err)
	}
	auth = location.Query()
	if w.Code != 303 || location.Scheme != "https" || location.Host != "auth.openai.com" || auth.Get("client_id") != dynamicClient || auth.Get("agent_name_hint") != "InkBot" || auth.Get("scope") != planScopes || auth.Get("redirect_uri") != callbackURL || auth.Get("code_challenge_method") != "S256" || auth.Get("nonce") == "" || !strings.HasPrefix(auth.Get("ext_agent_host_id"), "urn:uuid:") {
		t.Fatal("incorrect auth request")
	}
	visit("GET", "/auth/callback?state=wrong&code=test-code&client_id=oaiapp_test", nil)
	if exchanges != 0 {
		t.Fatal("state not verified")
	}
	cb := "/auth/callback?client_id=oaiapp_test&code=test-code&state=" + auth.Get("state")
	if res := visit("GET", cb, nil); res.Code != 303 || res.Header().Get("Location") != "/choose" {
		t.Fatalf("callback failed: %d %s", res.Code, res.Body.String())
	}
	visit("GET", cb, nil)
	if exchanges != 1 {
		t.Fatal("callback replay")
	}
	page := visit("GET", "/choose", nil).Body.String()
	if !strings.Contains(page, "test-model") || strings.Contains(page, "ignored") || !strings.Contains(page, "me@example.invalid") {
		t.Fatal("incorrect account or model choices")
	}
	visit("POST", "/activate", url.Values{"model": {"ignored"}})
	if _, err := newPlanBridge(); !errors.Is(err, errLogin) {
		t.Fatal("activated before model confirmation")
	}
	res := visit("POST", "/activate", url.Values{"model": {"test-model"}})
	if !strings.Contains(res.Body.String(), "Using ChatGPT plan") {
		t.Fatal("did not activate")
	}
	b, err := newPlanBridge()
	if err != nil {
		t.Fatal(err)
	}
	b.plan.client = client
	if b.provider() != "chatgpt" || b.api.key != "" || b.demo {
		t.Fatal("provider fallback")
	}
	checkResponse(t, post(b, textChat), 409, "changed")
	body := strings.Replace(textChat, "{", `{"session":"`+b.session+`",`, 1)
	checkResponse(t, post(b, body), 200, "Answer")
	checkResponse(t, post(b, body), 200, "Answer")
	if turns != 2 || refreshes != 1 {
		t.Fatal("unexpected refresh or inference count")
	}
	if err := logoutPlan(context.Background(), path, client); err != nil {
		t.Fatal(err)
	}
	checkResponse(t, post(b, body), 503, "Sign in")
	if revocations != 1 || turns != 2 {
		t.Fatal("logout did not stop plan use")
	}
	info, err := os.Stat(filepath.Join(path, "config.json"))
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("insecure config")
	}
	next, err := newPlanLogin(path, client)
	if err != nil {
		t.Fatal(err)
	}
	if next.hostID != f.hostID || len(next.accounts) != 1 || next.accounts[0].ClientID != "oaiapp_test" {
		t.Fatal("did not retain host and issued ID")
	}
	data, _ := os.ReadFile(filepath.Join(path, "config.json"))
	if strings.Contains(string(data), "renew-") || strings.Contains(string(data), "access-") {
		t.Fatal("credentials retained after logout")
	}
}

func TestLoginReauthorization(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "settings")
	client := openAIHTTP()
	calls := 0
	client.Transport = loginTransport(func(r *http.Request) *http.Response {
		calls++
		if r.URL.String() != tokenURL || r.ParseForm() != nil || r.PostForm.Get("client_id") != "issued" {
			t.Fatal("unexpected token request")
		}
		return testPlanResponse(400, `{"error":"invalid_grant"}`)
	})
	f, err := newPlanLogin(path, client)
	if err != nil {
		t.Fatal(err)
	}
	f.pending = &authorization{state: "state"}
	if err := f.callback(ctx, url.Values{"state": {"state"}, "code": {"code"}, "client_id": {"issued"}}); !errors.Is(err, errLogin) || calls != 1 {
		t.Fatal("invalid grant not handled")
	}
	f, err = newPlanLogin(path, client)
	if err != nil || len(f.accounts) != 1 || f.accounts[0].ClientID != "issued" {
		t.Fatal("lost registration on failed exchange")
	}
	a := &authorization{state: "other", clientID: "issued", askConsent: true}
	urlOut, _ := url.Parse(a.authorize(f.hostID))
	if urlOut.Query().Has("agent_name_hint") || urlOut.Query().Get("client_id") != "issued" || urlOut.Query().Get("prompt") != "consent" {
		t.Fatal("incorrect returning registration")
	}
	for _, args := range []url.Values{
		{"state": {"other"}, "error": {"access_denied"}, "code": {"code"}},
		{"state": {"other"}, "client_id": {"changed"}, "code": {"code"}},
		{"state": {"other", "other"}, "code": {"code"}},
	} {
		f.pending = a
		if f.callback(ctx, args) == nil || calls != 1 {
			t.Fatal("invalid callback accepted")
		}
	}
	f.pending = a
	if err := f.callback(ctx, url.Values{"state": {"other"}, "code": {"code"}}); !errors.Is(err, errLogin) || calls != 2 {
		t.Fatal("returning callback without ID did not reuse registration")
	}
	for _, host := range []string{loginAddr, "other.invalid"} {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", loginBase+"/authorize", nil)
		r.Host = host
		r.AddCookie(&http.Cookie{Name: "inkbot_login", Value: f.cookie})
		r.Header.Set("Origin", "https://other.invalid")
		f.ServeHTTP(w, r)
		if w.Code != 403 {
			t.Fatal("accepted cross-site login")
		}
	}
}

func TestPlanRefreshErrors(t *testing.T) {
	path := filepath.Join(t.TempDir(), "settings")
	s, err := openPlanStore(path, true)
	if err != nil {
		t.Fatal(err)
	}
	s.Accounts = []registration{{ClientID: "client", Subject: "user"}}
	s.Active, s.Model, s.Generation = "client", "model", "generation"
	s.Tokens = &planTokens{Access: "old", Refresh: "refresh", Scope: planScopes}
	if err := s.save(); err != nil {
		t.Fatal(err)
	}
	s.dir.Close()
	provider, err := newChatGPTClient(path)
	if err != nil {
		t.Fatal(err)
	}
	status := 503
	transport := loginTransport(func(r *http.Request) *http.Response {
		if status == 503 {
			return testPlanResponse(503, `{"error":"unavailable"}`)
		}
		return testPlanResponse(400, `{"error":{"code":"refresh_token_reused"}}`)
	})
	provider.client.Transport = transport
	_, _, err = provider.credentials(context.Background())
	if err == nil {
		t.Fatal("temporary error ignored")
	}
	if _, err := newChatGPTClient(path); err != nil {
		t.Fatal("temporary failure removed authorization")
	}
	status = 400
	_, _, err = provider.credentials(context.Background())
	if !errors.Is(err, errLogin) {
		t.Fatal("invalid refresh not handled")
	}
	if _, err := newChatGPTClient(path); !errors.Is(err, errLogin) {
		t.Fatal("terminal failure did not clear tokens")
	}
}

func TestPlanStorageAndConsent(t *testing.T) {
	path := filepath.Join(t.TempDir(), "plan")
	store, err := openPlanStore(path, true)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := openPlanStore(path, false); !errors.Is(err, errAuthBusy) {
		t.Fatal("concurrent refresh permitted")
	}
	store.dir.Close()
	if err := os.Chmod(filepath.Join(path, "config.json"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := openPlanStore(path, false); !errors.Is(err, errStorage) {
		t.Fatal("loose permissions accepted")
	}
	client := openAIHTTP()
	client.Transport = loginTransport(func(r *http.Request) *http.Response {
		return testPlanResponse(200, `{"access_token":"test","refresh_token":"test","token_type":"Bearer","expires_in":3600,"scope":"openid chatgpt.tokens.use.direct.suffix"}`)
	})
	if _, err := exchange(context.Background(), client, url.Values{}, nil); !errors.Is(err, errConsent) {
		t.Fatal("identity-only permission accepted")
	}
}
