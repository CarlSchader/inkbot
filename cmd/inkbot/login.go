package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"html/template"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	loginAddr     = "127.0.0.1:47832"
	loginBase     = "http://" + loginAddr
	callbackURL   = loginBase + "/auth/callback"
	dynamicClient = "dynamic_agent_client"
	loginTTL      = 10 * time.Minute
)

// This listener exists only for the duration of a user-initiated SSH login.
// Neither the model nor the notebook UI can start a login or read credentials.
type planLogin struct {
	mu                           sync.Mutex
	client                       *http.Client
	path, hostID, invite, cookie string
	accounts                     []registration
	selected                     string
	pending                      *authorization
	identity                     registration
	tokens                       *planTokens
	models                       []planModel
	generation, result           string
	expires                      time.Time
	wizard                       *setupState // nil for the dedicated ChatGPT login
	done                         chan struct{}
}

type authorization struct {
	state, nonce, verifier, clientID string
	askConsent                       bool
}
type planModel struct {
	Slug       string `json:"slug"`
	Name       string `json:"display_name"`
	Visibility string `json:"visibility"`
}

func newBrowserFlow(client *http.Client) *planLogin {
	return &planLogin{
		client: client, expires: time.Now().Add(loginTTL),
		invite: "/connect/" + randomHex(24), cookie: randomHex(32), done: make(chan struct{}),
	}
}

func newPlanLogin(path string, client *http.Client) (*planLogin, error) {
	f := newBrowserFlow(client)
	if err := f.loadPlan(path, true); err != nil {
		return nil, err
	}
	return f, nil
}

func (f *planLogin) loadPlan(path string, create bool) error {
	s, err := openPlanStore(path, create)
	if err != nil {
		return err
	}
	defer s.dir.Close()
	f.path, f.hostID, f.generation = path, s.HostID, s.Generation
	f.accounts, f.selected = s.Accounts, s.Active
	return nil
}

func runPlanCommand(command string) error {
	dir, err := configDir()
	if err != nil {
		return err
	}
	switch command {
	case "chatgpt-status":
		_, err := newChatGPTClient(dir)
		if err != nil {
			return err
		}
		fmt.Println("ChatGPT plan configured. Manage usage: " + usageURL)
		return nil
	case "chatgpt-logout":
		if err := logoutPlan(context.Background(), dir, openAIHTTP()); err != nil {
			return err
		}
		fmt.Println("Signed out. This installation's registration is retained for future sign-in.")
		return nil
	case "chatgpt-login":
		return loginInBrowser(dir)
	}
	return errors.New("unknown ChatGPT command")
}

func loginInBrowser(dir string) error {
	if _, err := runBrowser(dir); err != nil {
		return err
	}
	fmt.Fprintln(os.Stderr, "InkBot is authorized to use your ChatGPT plan. Manage usage: "+usageURL)
	return nil
}

// An empty plan directory selects the provider wizard, which must not open
// any provider's settings until that provider is explicitly selected.
func runBrowser(planDir string) (string, error) {
	ln, err := net.Listen("tcp4", loginAddr)
	if err != nil {
		return "", errors.New("InkBot sign-in port 47832 is busy. Close the other login first.")
	}
	defer ln.Close()
	var flow *planLogin
	if planDir != "" {
		flow, err = newPlanLogin(planDir, openAIHTTP())
		if err != nil {
			return "", err
		}
	} else {
		flow = newSetupLogin(openAIHTTP())
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer cancel()
	return flow.listen(ctx, ln, os.Stderr)
}

func (f *planLogin) listen(ctx context.Context, ln net.Listener, prompts io.Writer) (string, error) {
	ctx, cancel := context.WithDeadline(ctx, f.expires)
	defer cancel()
	server := http.Server{
		Handler: f, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second,
		WriteTimeout: 75 * time.Second, IdleTimeout: 15 * time.Second, MaxHeaderBytes: 16 << 10,
		BaseContext: func(net.Listener) context.Context { return ctx },
		ErrorLog:    log.New(io.Discard, "", 0), // never log callback URLs
	}
	defer server.Close()
	link := loginBase + f.invite
	failed := make(chan error, 1)
	go func() { failed <- server.Serve(ln) }()
	if _, err := fmt.Fprintln(prompts, "Open this private link on your computer (expires in 10 minutes):\n"+link); err != nil {
		return "", errors.New("Could not deliver the private setup link.")
	}
	select {
	case <-f.done:
		shutdown, stop := context.WithTimeout(ctx, 3*time.Second)
		defer stop()
		_ = server.Shutdown(shutdown)
		if ctx.Err() == nil && f.result != "" {
			return f.result, nil
		}
	case <-ctx.Done():
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return "", errors.New("InkBot setup timed out. Start again.")
		}
	case <-failed:
		return "", errors.New("InkBot sign-in listener stopped.")
	}
	return "", errors.New("InkBot setup canceled. No provider was started.")
}

var loginPage = template.Must(template.New("connect").Parse(`<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>InkBot · ChatGPT</title><style>
body{font:17px/1.5 system-ui,sans-serif;color:#181818;margin:10vh auto;padding:0 24px;max-width:34rem}h1{font-size:1.6rem}a{color:inherit}select,button{font:inherit;padding:.6rem 1rem;border-radius:.5rem;border:1px solid #555;display:block;max-width:100%;margin:1rem 0}button{background:#151515;color:white;cursor:pointer}small{color:#545454}</style>
<main><strong>InkBot · reMarkable</strong>
{{if .Error}}<h1>Not connected</h1><p>{{.Error}}</p><p><a href="/">Return to sign-in</a></p>
{{else if .Done}}<h1>Using ChatGPT plan</h1><p>Connection saved on your tablet. You can close this tab and check the terminal for the bridge status. Reopen InkBot and check the provider before sending a question.</p>
{{else if .Models}}<h1>Use your ChatGPT plan?</h1><p>Connected {{if .Email}}as <strong>{{.Email}}</strong>{{end}}. Eligible requests use your plan allowance or permitted credits. There is no API-key fallback.</p>
<form method="post" action="/activate"><label>Choose a model<select name="model">{{range .Models}}<option value="{{.Slug}}">{{.Name}} · {{.Slug}}</option>{{end}}</select></label>
<p>` + webSearchNotice + `</p>
<p>` + localChatNotice + `</p>
<p>Choose a model with tool support and image input for handwriting. Each question shares recent chat, available document path or title, page and position. Unless you turn off saved text, the model can request excerpts from the open document. Other documents and saved page images require separate permission for each question. A question can use multiple requests against your plan.</p>
<button type="submit">Use ChatGPT plan</button></form>
{{else}}<h1>Connect InkBot to ChatGPT</h1>
<p>Sign in on OpenAI’s site and allow ChatGPT plan usage. InkBot cannot read your ChatGPT conversations. Your tablet will store its own authorization. No API key is needed.</p>
<form method="post" action="/authorize">{{if .Accounts}}<label>ChatGPT registration<select name="account">{{range $i,$a := .Accounts}}<option value="{{$a.ClientID}}" {{if eq $a.ClientID $.Selected}}selected{{end}}>Profile {{$i}} {{if $a.Email}}· {{$a.Email}}{{end}} {{if eq $a.ClientID $.Selected}}(active){{end}}</option>{{end}}<option value="">Add another account or workspace</option></select></label><label><input type="checkbox" name="consent" value="yes"> Ask again for plan access if previously declined</label>{{end}}
<button type="submit">Continue with ChatGPT</button></form>{{end}}
<p><a href="https://chatgpt.com/settings/usage" rel="noreferrer" target="_blank">Manage usage</a></p>
<small>InkBot is an independent open-source application. Keep your SSH connection open until setup finishes.</small></main></html>`))

type loginView struct {
	Error, Selected, Email string
	Done                   bool
	Models                 []planModel
	Accounts               []registration
}

func renderLogin(w http.ResponseWriter, view loginView) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_ = loginPage.Execute(w, view)
}

func (f *planLogin) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	// Same-origin form posts need an Origin. Do not leak the invitation or
	// the authorization code through a Referer on redirects.
	w.Header().Set("Referrer-Policy", "same-origin")
	if r.URL.Path == "/auth/callback" || strings.HasPrefix(r.URL.Path, "/connect/") {
		w.Header().Set("Referrer-Policy", "no-referrer")
	}
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
	origins := r.Header.Values("Origin")
	if r.Host != loginAddr || r.URL.RawPath != "" || (r.URL.Path != "/auth/callback" && r.URL.RawQuery != "") ||
		len(origins) > 1 || (len(origins) == 1 && origins[0] != loginBase) || (r.Method == "POST" && len(origins) != 1) {
		http.Error(w, "Invalid setup request", 403)
		return
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if !time.Now().Before(f.expires) || r.Context().Err() != nil {
		http.Error(w, "InkBot setup expired. Start again.", http.StatusGone)
		return
	}
	if f.invite != "" && r.URL.Path == f.invite && r.Method == "GET" {
		f.invite = ""
		http.SetCookie(w, &http.Cookie{Name: "inkbot_login", Value: f.cookie, Path: "/", HttpOnly: true, SameSite: http.SameSiteLaxMode, MaxAge: 600})
		http.Redirect(w, r, "/", http.StatusSeeOther)
		return
	}
	cookie, err := r.Cookie("inkbot_login")
	if err != nil || f.invite != "" || f.cookie == "" || cookie.Value != f.cookie {
		http.Error(w, "Use the private link from your InkBot login command.", 403)
		return
	}
	if r.Method == "POST" {
		media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
		r.Body = http.MaxBytesReader(w, r.Body, 32<<10)
		if err != nil || media != "application/x-www-form-urlencoded" || r.ParseForm() != nil ||
			!time.Now().Before(f.expires) || r.Context().Err() != nil {
			http.Error(w, "Invalid or expired form", 403)
			return
		}
	}
	if f.wizard != nil {
		f.serveSetup(w, r)
		return
	}
	switch {
	case r.Method == "GET" && r.URL.Path == "/":
		renderLogin(w, loginView{Accounts: f.accounts, Selected: f.selected})
	case r.Method == "POST" && r.URL.Path == "/authorize":
		f.authorize(w, r)
	case r.Method == "GET" && r.URL.Path == "/auth/callback":
		if err := f.callback(r.Context(), r.URL.Query()); err != nil {
			renderLogin(w, loginView{Error: err.Error()})
			return
		}
		http.Redirect(w, r, "/choose", http.StatusSeeOther)
	case r.Method == "GET" && r.URL.Path == "/choose" && f.tokens != nil:
		renderLogin(w, loginView{Models: f.models, Email: f.identity.Email})
	case r.Method == "POST" && r.URL.Path == "/activate" && f.tokens != nil:
		if err := f.activate(r.PostForm.Get("model")); err != nil {
			renderLogin(w, loginView{Error: err.Error()})
			return
		}
		f.finish(w, "chatgpt")
	default:
		http.NotFound(w, r)
	}
}

func (f *planLogin) authorize(w http.ResponseWriter, r *http.Request) {
	id := r.PostForm.Get("account")
	if id != "" && (&planConfig{Accounts: f.accounts}).account(id) == nil {
		http.Error(w, "Unknown account", 400)
		return
	}
	f.tokens, f.models = nil, nil
	f.pending = &authorization{
		clientID: id, state: randomHex(32), nonce: randomHex(32), verifier: randomHex(32),
		askConsent: r.PostForm.Get("consent") == "yes",
	}
	http.Redirect(w, r, f.pending.authorize(f.hostID), http.StatusSeeOther)
}

func (a *authorization) authorize(hostID string) string {
	challenge := sha256.Sum256([]byte(a.verifier))
	params := url.Values{
		"response_type": {"code"}, "redirect_uri": {callbackURL}, "scope": {planScopes},
		"resource": {resourceURL}, "ext_agent_host_id": {hostID}, "state": {a.state},
		"nonce": {a.nonce}, "code_challenge_method": {"S256"},
		"code_challenge": {base64.RawURLEncoding.EncodeToString(challenge[:])},
	}
	if a.clientID == "" {
		params.Set("client_id", dynamicClient)
		params.Set("agent_name_hint", "InkBot")
	} else {
		params.Set("client_id", a.clientID)
		if a.askConsent {
			params.Set("prompt", "consent")
		}
	}
	return authorizeURL + "?" + params.Encode()
}

var issuedClient = regexp.MustCompile(`^[A-Za-z0-9._-]{1,256}$`)

func (f *planLogin) callback(ctx context.Context, q url.Values) error {
	a := f.pending
	if a == nil || len(q["state"]) != 1 || q.Get("state") != a.state {
		return errors.New("Unexpected sign-in response. Start again from InkBot.")
	}
	f.pending = nil
	if q.Has("error") {
		return errors.New("Sign-in canceled or denied. Nothing was activated.")
	}
	id := q.Get("client_id")
	if id == "" {
		id = a.clientID
	}
	if len(q["client_id"]) > 1 || !issuedClient.MatchString(id) || id == dynamicClient || (a.clientID != "" && a.clientID != id) || len(q["code"]) != 1 || q.Get("code") == "" {
		return errIdentity
	}
	// Persist the registration even if exchanging the short-lived code fails.
	s, err := openPlanStore(f.path, false)
	if err != nil {
		return err
	}
	if s.HostID != f.hostID || s.Generation != f.generation {
		s.dir.Close()
		return errIdentity
	}
	if s.account(id) == nil {
		if a.clientID != "" || len(s.Accounts) >= 64 {
			s.dir.Close()
			return errIdentity
		}
		s.Accounts = append(s.Accounts, registration{ClientID: id})
		err = s.save()
	}
	f.accounts = s.Accounts
	f.selected = id
	s.dir.Close()
	if err != nil {
		return err
	}
	tokens, err := exchange(ctx, f.client, url.Values{
		"grant_type": {"authorization_code"}, "client_id": {id}, "code": {q.Get("code")},
		"code_verifier": {a.verifier}, "redirect_uri": {callbackURL},
	}, nil)
	if err != nil {
		return err
	}
	identity, err := verifyIdentity(ctx, f.client, tokens.ID, id, a.nonce)
	if err != nil {
		return err
	}
	previous := s.account(id)
	if previous.Subject != "" && previous.Subject != identity.Subject {
		return errIdentity
	}
	var list struct {
		Models []planModel `json:"models"`
	}
	status, err := openAIJSON(ctx, f.client, resourceURL+"/models", tokens.Access, nil, &list)
	if err != nil {
		return err
	}
	if status == 401 {
		return errLogin
	}
	if status == 403 {
		return errors.New("This account or workspace cannot use its ChatGPT plan here. Check eligibility in ChatGPT settings.")
	}
	if status != 200 {
		return errors.New("ChatGPT model list unavailable. Try signing in again later.")
	}
	for _, m := range list.Models {
		if m.Visibility == "list" && m.Slug != "" && len(m.Slug) <= 256 {
			f.models = append(f.models, m)
		}
	}
	if len(f.models) == 0 {
		return errors.New("No eligible models are available. Check your ChatGPT plan and workspace permissions.")
	}
	f.identity, f.tokens = identity, tokens
	return nil
}

func (f *planLogin) activate(model string) error {
	found := false
	for _, m := range f.models {
		if m.Slug == model {
			found = true
			break
		}
	}
	if !found {
		return errors.New("Select an available ChatGPT model.")
	}
	s, err := openPlanStore(f.path, false)
	if err != nil {
		return err
	}
	defer s.dir.Close()
	a := s.account(f.identity.ClientID)
	if s.HostID != f.hostID || s.Generation != f.generation || a == nil || (a.Subject != "" && a.Subject != f.identity.Subject) {
		return errIdentity
	}
	*a = f.identity
	s.Active, s.Model, s.Tokens, s.Generation = a.ClientID, model, f.tokens, randomHex(16)
	return s.save()
}
