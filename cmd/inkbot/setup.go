package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
)

// Only public presentation state crosses the template boundary. Never put a
// settings object, submitted field, OAuth grant or callback URL in the view.
type wizardView struct {
	Step, Mode, Error, Form string
	Saved                   map[string]bool
	Selected, Email         string
	Models                  []planModel
	Accounts                []registration
	Catalog                 []openRouterModel
	RouterID                string // public catalog selection, never a submitted setting
}

var errSetupChanged = errors.New("Saved settings changed. Go back and select the provider again.")

type setupState struct {
	step, mode, form, message string
	saved                     bool
	previous                  os.FileInfo
	loadRouter                openRouterLoader
	catalog                   []openRouterModel
	routerID                  string
}

func runSetup(args []string) error {
	var mode string
	var err error
	switch {
	case len(args) == 0:
		mode, err = runBrowser("")
	case len(args) == 1 && args[0] == "--cli":
		mode, err = runSetupCLI()
	default:
		return errors.New("usage: inkbot setup [--cli]")
	}
	if err != nil {
		return err
	}
	if !validSetupMode(mode) || !setupModeSaved(mode) {
		return errors.New("could not verify selected settings; setup did not start a provider")
	}
	// This one machine-readable line is consumed by inkbot.sh, not a shell
	// command. The shell will check and start the requested bridge separately.
	if _, err := fmt.Fprintln(os.Stdout, mode); err != nil {
		return errors.New("could not deliver the selected mode")
	}
	return nil
}

func newSetupLogin(client *http.Client) *planLogin {
	f := newBrowserFlow(client)
	f.wizard = &setupState{step: "pick", form: randomHex(24), loadRouter: openRouterCatalog}
	return f
}

func (f *planLogin) finish(w http.ResponseWriter, mode string) {
	f.result, f.cookie = mode, ""
	f.pending, f.tokens, f.models, f.identity = nil, nil, nil, registration{}
	http.SetCookie(w, &http.Cookie{Name: "inkbot_login", Path: "/", HttpOnly: true, MaxAge: -1})
	if f.wizard == nil {
		renderLogin(w, loginView{Done: true})
	} else if mode == "" {
		renderWizard(w, wizardView{Step: "canceled"})
	} else {
		renderWizard(w, wizardView{Step: "done", Mode: mode})
	}
	close(f.done)
}

func (f *planLogin) pickProvider(mode string) error {
	// Invalidate any unconfirmed OAuth response, including when going Back.
	f.pending, f.tokens, f.models, f.identity = nil, nil, nil, registration{}
	f.path, f.hostID, f.selected, f.generation, f.accounts = "", "", "", "", nil
	s := f.wizard
	*s = setupState{step: "pick", form: randomHex(24), loadRouter: s.loadRouter}
	if mode == "" {
		return nil
	}
	if mode == "chatgpt" {
		dir, err := configDir()
		if err != nil {
			return err
		}
		f.path = dir
		// Merely viewing the ChatGPT choice must not create a registration.
		if err := f.loadPlan(dir, false); err != nil && !errors.Is(err, errLogin) {
			return err
		}
		s.step = "chatgpt"
	} else {
		s.step = "settings"
	}
	s.mode, s.saved = mode, setupModeSaved(mode)
	if s.saved && mode != "chatgpt" {
		s.previous = settingsFile(mode)
	}
	return nil
}

// Detect replacement of the selected settings while a tab is open. Check
// metadata only, via the same private directories used by the shared CLI.
func settingsFile(mode string) os.FileInfo {
	var path, dir string
	var err error
	switch mode {
	case "chatgpt":
		if _, err := profileConfigDir(false); err != nil {
			return nil
		}
		dir, err = configDir()
		if err != nil || checkProfileDir(dir, false, true) != nil {
			return nil
		}
		path = filepath.Join(dir, "config.json")
	case "live":
		dir, err = profileConfigDir(false)
		path = filepath.Join(dir, "inkbot.env")
	default:
		path, err = providerProfilePath(mode, false)
	}
	if err != nil {
		return nil
	}
	st, _ := os.Lstat(path)
	return st
}

func (f *planLogin) unchanged() bool {
	s := f.wizard
	if s.saved != setupModeSaved(s.mode) {
		return false
	}
	if !s.saved {
		return true
	}
	if s.mode == "chatgpt" {
		plan, err := newChatGPTClient(f.path)
		return err == nil && plan.generation == f.generation
	}
	st := settingsFile(s.mode)
	return st != nil && s.previous != nil && os.SameFile(st, s.previous) &&
		st.ModTime().Equal(s.previous.ModTime()) && st.Size() == s.previous.Size()
}

func setupFields(values url.Values, names ...string) bool {
	for key, v := range values {
		if len(v) != 1 || (key != "form" && !slices.Contains(names, key)) {
			return false
		}
		switch key {
		case "tools", "allow_http", "consent", "disable_streaming":
			if v[0] != "yes" {
				return false
			}
		}
	}
	return true
}

// Fetch only after an explicit new/replacement selection, never on GET,
// saved-profile reuse or while processing a credential-bearing form.
func (s *setupState) browseRouter(ctx context.Context) {
	s.step, s.routerID = "catalog", ""
	if s.catalog == nil && s.loadRouter != nil {
		if models, err := s.loadRouter(ctx); err == nil {
			s.catalog = models
		}
	}
}

func (s *setupState) save(v url.Values) error {
	fields := []string{"api_key"}
	model := s.routerID
	if model == "" {
		fields = append(fields, "model")
		model = v.Get("model")
	}
	if s.mode == "openrouter" && (!validOpenRouterID(model) || model == v.Get("api_key")) {
		return errors.New("Enter a valid OpenRouter model ID, not a key or URL.")
	}
	if s.mode != "live" {
		fields = append(fields, "tools")
	}
	if s.mode == "custom" {
		fields = append(fields, "base_url", "allow_http", "disable_streaming")
	}
	if !setupFields(v, fields...) {
		return errors.New("Invalid settings form. Check the options and try again.")
	}
	return saveSetupProfile(s.mode, providerSettings{
		Model: model, APIKey: v.Get("api_key"), BaseURL: v.Get("base_url"),
		AllowHTTP: v.Has("allow_http"), Tools: v.Has("tools"), DisableStreaming: v.Has("disable_streaming"),
	})
}

// ServeHTTP holds the flow lock and has already checked host, invitation,
// cookie, exact POST origin, encoding, body size and expiry. Only the current
// form can act on the current provider; all transitions invalidate older tabs.
func (f *planLogin) serveSetup(w http.ResponseWriter, r *http.Request) {
	s := f.wizard
	if r.Method == "GET" && r.URL.Path == "/" {
		v := wizardView{Step: s.step, Mode: s.mode, Form: s.form, Error: s.message,
			Saved: map[string]bool{s.mode: s.saved}}
		if s.step == "chatgpt" {
			v.Accounts, v.Selected = f.accounts, f.selected
		} else if s.step == "models" {
			v.Models, v.Email = f.models, f.identity.Email
		} else if s.step == "catalog" {
			v.Catalog = s.catalog
		} else if s.step == "settings" {
			v.RouterID = s.routerID
		}
		renderWizard(w, v)
		return
	}
	if r.Method == "GET" && r.URL.Path == "/auth/callback" && s.step == "chatgpt" && f.pending != nil {
		if err := f.callback(r.Context(), r.URL.Query()); err != nil {
			s.message = err.Error()
		} else {
			s.step, s.message = "models", ""
		}
		s.form = randomHex(24)
		http.Redirect(w, r, "/", http.StatusSeeOther)
		return
	}
	if r.Method != "POST" {
		http.NotFound(w, r)
		return
	}
	v := r.PostForm
	if len(v["form"]) != 1 || v.Get("form") != s.form {
		http.Error(w, "This page is out of date. Return to InkBot setup and refresh.", http.StatusConflict)
		return
	}
	s.form, s.message = randomHex(24), ""
	var err error
	switch path := r.URL.Path; {
	case path == "/cancel" && setupFields(v):
		f.finish(w, "")
		return
	case path == "/back" && setupFields(v):
		err = f.pickProvider("")
	case path == "/select" && s.step == "pick" && setupFields(v, "mode") && validSetupMode(v.Get("mode")):
		mode := v.Get("mode")
		if mode == "demo" {
			f.finish(w, mode)
			return
		}
		err = f.pickProvider(mode)
		if err == nil && mode == "openrouter" {
			if s.saved {
				s.step = "routerSaved"
			} else {
				s.browseRouter(r.Context())
			}
		}
	case path == "/catalog" && s.mode == "openrouter" && (s.step == "routerSaved" || s.step == "settings") && setupFields(v):
		if f.unchanged() {
			s.browseRouter(r.Context())
		} else {
			err = errSetupChanged
		}
	case s.step == "catalog" && path == "/manual" && setupFields(v):
		s.step = "settings"
	case s.step == "catalog" && path == "/model" && setupFields(v, "model"):
		err = errors.New("Choose a listed model or enter the ID manually.")
		for _, m := range s.catalog {
			if m.ID == v.Get("model") && validOpenRouterID(m.ID) {
				s.step, s.routerID, err = "settings", m.ID, nil
				break
			}
		}
	case path == "/reuse" && s.saved && setupFields(v) &&
		(s.step == "chatgpt" || s.step == "routerSaved" || (s.step == "settings" && s.mode != "openrouter")):
		if f.unchanged() {
			f.finish(w, s.mode)
			return
		}
		err = errSetupChanged
	case path == "/save" && s.step == "settings":
		if !f.unchanged() {
			err = errSetupChanged
		} else if err = s.save(v); err == nil {
			f.finish(w, s.mode)
			return
		}
	case path == "/authorize" && s.step == "chatgpt" && setupFields(v, "account", "consent"):
		if !f.unchanged() {
			err = errSetupChanged
		} else if f.hostID == "" {
			err = f.loadPlan(f.path, true)
		}
		if err == nil {
			f.authorize(w, r)
			return
		}
	case path == "/activate" && s.step == "models" && f.tokens != nil && setupFields(v, "model"):
		if err = f.activate(v.Get("model")); err == nil {
			f.finish(w, "chatgpt")
			return
		}
	default:
		err = errors.New("Invalid setup step. Use the current form and try again.")
	}
	if err != nil {
		s.message = err.Error() // only fixed errors from the local validators
	}
	// Do not leave a key-bearing POST in the address bar or a callback URL
	// as the source of the next form. Nothing submitted is repopulated.
	http.Redirect(w, r, "/", http.StatusSeeOther)
}
