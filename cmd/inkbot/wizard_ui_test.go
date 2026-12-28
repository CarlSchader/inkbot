package main

import (
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
)

func wizardMarkup(t *testing.T, v wizardView) string {
	t.Helper()
	w := httptest.NewRecorder()
	renderWizard(w, v)
	s := w.Body.String()
	if !strings.HasPrefix(s, "<!doctype html>") || !strings.Contains(s, "</html>") ||
		w.Header().Get("Content-Type") != "text/html; charset=utf-8" || w.Header().Get("X-DNS-Prefetch-Control") != "off" {
		t.Fatal("incomplete setup page")
	}
	for _, forbidden := range []string{"<script", "<iframe", "<img", "<link", " src=", "@import", "url(", "javascript:", "ZgotmplZ"} {
		if strings.Contains(strings.ToLower(s), strings.ToLower(forbidden)) {
			t.Errorf("unexpected active content or resource: %s", forbidden)
		}
	}
	for _, link := range regexp.MustCompile(`<a [^>]+>`).FindAllString(s, -1) {
		if !strings.Contains(link, `href="https://`) || !strings.Contains(link, `target="_blank" rel="noopener noreferrer"`) {
			t.Error("external link without privacy guards")
		}
	}
	return s
}

func TestWizardPrivacyNotices(t *testing.T) {
	// Demo activates on the first choice, saved profiles skip new settings,
	// and dedicated ChatGPT sign-in bypasses the wizard altogether.
	web := strings.Join(strings.Fields(webSearchNotice), " ")
	if strings.Contains(web, "on by default") || strings.Contains(web, "to DuckDuckGo") {
		t.Fatal("obsolete Web default or search recipient")
	}
	for _, text := range []string{"Exa replaces DuckDuckGo", "no fallback", "Setup does not approve Exa", "Saved Web Off stays off",
		"Use Exa or Keep Web off", "tap Send again", "old Web On", "live chats with tools", "local models",
		"send Exa terms from your chat or notes", "IP address", "date filter", "no API key", "model requests may cost more",
		"OpenRouter routes and prices", "Sharing → Web: On → Turn off", "across providers"} {
		if !strings.Contains(web, text) {
			t.Errorf("missing web search disclosure: %q", text)
		}
	}
	signIn := httptest.NewRecorder()
	renderLogin(signIn, loginView{})
	if before, _, found := strings.Cut(signIn.Body.String(), `action="/authorize"`); !found || !strings.Contains(before, webSearchNotice) {
		t.Fatal("explain Web before starting dedicated ChatGPT sign-in")
	}
	login := httptest.NewRecorder()
	renderLogin(login, loginView{Models: []planModel{{Slug: "test"}}})
	for _, tc := range []struct{ page, action string }{
		{setupMenu, "Choose 1"},
		{wizardMarkup(t, wizardView{Step: "pick"}), `value="demo"`},
		{wizardMarkup(t, wizardView{Step: "settings", Mode: "live", Saved: map[string]bool{"live": true}}), `action="/reuse"`},
		{wizardMarkup(t, wizardView{Step: "routerSaved", Mode: "openrouter"}), `action="/reuse"`},
		{wizardMarkup(t, wizardView{Step: "settings", Mode: "custom"}), `action="/save"`},
		{wizardMarkup(t, wizardView{Step: "chatgpt", Mode: "chatgpt", Saved: map[string]bool{"chatgpt": true}}), `action="/reuse"`},
		{wizardMarkup(t, wizardView{Step: "models", Mode: "chatgpt"}), ">Use ChatGPT plan</button>"},
		{login.Body.String(), ">Use ChatGPT plan</button>"},
	} {
		before, _, found := strings.Cut(tc.page, tc.action)
		if !found || !strings.Contains(before, localChatNotice) || !strings.Contains(before, webSearchNotice) || !strings.Contains(before, documentAccessNotice) {
			t.Errorf("local saving and web search must be explained before %s", tc.action)
		}
		notice := strings.Join(strings.Fields(before), " ")
		for _, text := range []string{"Ordinary live questions include up to five recent exchanges", "Tools → Review saved content",
			"Preview reads locally", "Send once includes your draft and reviewed content without earlier messages",
			"automatic location details, Web or document tools", "Your history setting still applies", "Sending can cost extra"} {
			if !strings.Contains(notice, text) {
				t.Errorf("missing disclosure before %s: %q", tc.action, text)
			}
		}
		if tc.action != `value="demo"` && !strings.Contains(notice, "Ordinary live questions can include recent chat, ink and") {
			t.Errorf("ordinary chat context must be distinguished before %s", tc.action)
		}
	}
}

func TestWizardUIForms(t *testing.T) {
	for _, tc := range []struct {
		step, mode string
		actions    string
	}{
		{"pick", "", "cancel select"},
		{"settings", "custom", "cancel reuse save back"},
		{"routerSaved", "openrouter", "cancel reuse catalog back"},
		{"catalog", "openrouter", "cancel manual back"},
		{"settings", "openrouter", "cancel catalog save back"},
		{"chatgpt", "chatgpt", "cancel reuse authorize back"},
		{"models", "chatgpt", "cancel activate back"},
		{"done", "live", ""},
		{"canceled", "", ""},
	} {
		t.Run(tc.step, func(t *testing.T) {
			v := wizardView{Step: tc.step, Mode: tc.mode, Saved: map[string]bool{tc.mode: true}, Form: "fixture-only"}
			s := wizardMarkup(t, v)
			forms := regexp.MustCompile(`(?s)<form method="post" action="/([a-z]+)"[^>]*>(.*?)</form>`).FindAllStringSubmatch(s, -1)
			if len(forms) != strings.Count(s, "<form") || len(forms) != strings.Count(s, v.Form) {
				t.Fatal("expected only same-origin POST forms with private form fields")
			}
			var actions []string
			for _, f := range forms {
				if strings.Count(f[2], `<input type="hidden" name="form" value="fixture-only">`) != 1 {
					t.Error("missing or repeated form token")
				}
				actions = append(actions, f[1])
			}
			if strings.Join(actions, " ") != tc.actions {
				t.Errorf("got actions %q, expected %q", actions, tc.actions)
			}
			if tc.step == "pick" {
				for _, mode := range []string{"demo", "chatgpt", "live", "openai", "openrouter", "custom"} {
					if strings.Count(s, `name="mode" value="`+mode+`"`) != 1 {
						t.Errorf("expected one explicit choice for %s", mode)
					}
				}
				if !strings.Contains(s, "separately from your ChatGPT plan") || strings.Contains(s, `type="password"`) {
					t.Error("provider choice should distinguish billing before collecting a key")
				}
			}
			if tc.step == "done" && !strings.Contains(s, "until it confirms startup") {
				t.Error("browser cannot claim a successful bridge start")
			}
		})
	}
}

func TestWizardUISettings(t *testing.T) {
	for _, mode := range []string{"live", "openai", "openrouter", "custom"} {
		t.Run(mode, func(t *testing.T) {
			v := wizardView{Step: "settings", Mode: mode, Form: "fixture"}
			s := wizardMarkup(t, v)
			key := regexp.MustCompile(`<input type="password"[^>]+>`).FindString(s)
			if !strings.Contains(key, `name="api_key"`) || strings.Contains(key, "value=") ||
				!strings.Contains(key, `autocomplete="section-`+mode+` new-password"`) ||
				strings.Contains(key, "required") != (mode != "custom") {
				t.Error("wrong password field or key prefilled")
			}
			if !strings.Contains(s, `name="model"`) || strings.Contains(s, `action="/reuse"`) ||
				strings.Contains(s, `name="tools" value="yes" checked`) != (mode != "live") ||
				strings.Contains(s, "Allow document tools and web search") != (mode != "live") ||
				strings.Contains(s, "Checking this box does not approve Exa") != (mode != "live") {
				t.Error("unexpected model or tools settings")
			}
			for _, field := range []string{`name="base_url"`, `name="allow_http" value="yes">`, `name="disable_streaming" value="yes">`, "unencrypted HTTP"} {
				if strings.Contains(s, field) != (mode == "custom") {
					t.Errorf("wrong custom-only option: %s", field)
				}
			}
			if strings.Contains(s, "<a href=") != (mode != "custom") {
				t.Error("unexpected provider links")
			}
			v.Saved = map[string]bool{mode: true}
			if mode == "openrouter" {
				v.Step = "routerSaved"
			}
			v.Error = `<script>unsafe & private</script>`
			s = wizardMarkup(t, v)
			if !strings.Contains(s, `action="/reuse"`) || !strings.Contains(s, "Replace saved settings") ||
				!strings.Contains(s, `role="alert"`) || !strings.Contains(s, "&lt;script&gt;") {
				t.Error("expected separate reuse/replace choices and escaped error")
			}
		})
	}
}

func TestWizardUIPlanConsent(t *testing.T) {
	v := wizardView{Step: "chatgpt", Mode: "chatgpt", Form: "fixture", Selected: "registration",
		Accounts: []registration{{ClientID: "registration", Email: "<b>example</b>"}}}
	s := wizardMarkup(t, v)
	if strings.Contains(s, `name="api_key"`) || !strings.Contains(s, "Continue with ChatGPT") ||
		!strings.Contains(s, `name="consent" value="yes">`) || !strings.Contains(s, "&lt;b&gt;example&lt;/b&gt;") {
		t.Fatal("ChatGPT must use browser authorization and escape registration labels")
	}
	v.Step = "models"
	v.Models = []planModel{{Slug: "only-model", Name: `<i>model</i>`}}
	s = wizardMarkup(t, v)
	if !strings.Contains(s, `<option value="only-model" selected>`) || !strings.Contains(s, "&lt;i&gt;model&lt;/i&gt;") ||
		!strings.Contains(s, `>Use ChatGPT plan</button>`) || !strings.Contains(s, "permitted credits") {
		t.Error("single choice must be visible but still require consent")
	}
	v.Models = append(v.Models, planModel{Slug: "another"})
	s = wizardMarkup(t, v)
	if !strings.Contains(s, `<option value="" disabled selected>`) || strings.Contains(s, `value="only-model" selected`) {
		t.Error("do not silently choose between eligible models")
	}
}
