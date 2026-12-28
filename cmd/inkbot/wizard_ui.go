package main

import (
	"crypto/sha256"
	"encoding/base64"
	"html/template"
	"net/http"
)

// This view is deliberately separate from providerSettings: there is no
// submitted key, endpoint, or saved profile to put back into a form.
func renderWizard(w http.ResponseWriter, v wizardView) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("X-DNS-Prefetch-Control", "off")
	if v.Picker() {
		// Extend the listener's default-deny policy only on the credential-free
		// list. Neither the catalog nor any form value is interpolated into JS.
		digest := sha256.Sum256([]byte(routerFilter))
		const csp = "Content-Security-Policy"
		w.Header().Set(csp, w.Header().Get(csp)+"; form-action 'self'; script-src 'sha256-"+base64.StdEncoding.EncodeToString(digest[:])+"'")
	}
	_ = wizardPage.Execute(w, v)
}

func (v wizardView) Picker() bool {
	return v.Step == "catalog" && v.Mode == "openrouter" && v.Form != "" && len(v.Catalog) != 0
}

// Progressive enhancement of ordinary submit buttons. The unnamed search box
// lives outside every form. It never submits a query or picks the first match.
const routerFilter = `(() => {
  const input = document.getElementById('filter');
  const list = document.getElementById('models');
  const status = document.getElementById('count');
  const fold = text => text.normalize('NFKD').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
  const rows = Array.from(list.children, el => ({el, keys: [el.value, el.dataset.vendor, el.querySelector('.name').textContent].map(fold)}));
  let matches = rows, active = -1;
  function score(key, query) {
    if (key === query) return 0;
    if (key.startsWith(query)) return 1;
    if (key.includes(query)) return 2;
    let end = -1;
    for (const ch of query) {
      end = key.indexOf(ch, end + 1);
      if (end < 0) return Infinity;
    }
    return 3 + end;
  }
  function highlight(i) {
    if (active >= 0) matches[active].el.setAttribute('aria-selected', 'false');
    active = i;
    if (i < 0) { input.removeAttribute('aria-activedescendant'); return; }
    const item = matches[i].el;
    item.setAttribute('aria-selected', 'true');
    input.setAttribute('aria-activedescendant', item.id);
    item.scrollIntoView({block: 'nearest'});
  }
  input.addEventListener('input', () => {
    highlight(-1);
    const query = fold(input.value);
    matches = rows.filter(row => {
      row.rank = query ? Math.min(...row.keys.map(key => score(key, query))) : 0;
      return Number.isFinite(row.rank);
    }).sort((a, b) => a.rank - b.rank);
    list.replaceChildren(...matches.map(row => row.el));
    list.scrollTop = 0;
    const n = matches.length;
    status.textContent = n ? n + (n === 1 ? ' match' : ' matches') : 'No matches. Try another name or enter an ID.';
  });
  input.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Enter') {
      event.preventDefault();
      if (active >= 0 && !event.repeat) matches[active].el.click();
    } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      const n = matches.length;
      if (n) highlight(event.key === 'ArrowDown' ? (active + 1) % n : active <= 0 ? n - 1 : active - 1);
    }
  });
  document.getElementById('search').hidden = false;
  for (const row of rows) row.el.tabIndex = -1;
})();`

var wizardPage = template.Must(template.New("setup").Funcs(template.FuncMap{
	"number": func(i int) int { return i + 1 },
}).Parse(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>InkBot · Tablet setup</title>
<style>
*{box-sizing:border-box}
body{margin:0;background:#f6f6f2;color:#20221f;font:1rem/1.45 system-ui,sans-serif;overflow-wrap:anywhere}
.wrap{width:min(100% - 2rem,37rem);margin:0 auto;padding:1.25rem 0}
header,.brand,.option,.saved{display:flex;align-items:center;gap:.75rem}
header,.saved{justify-content:space-between;flex-wrap:wrap}
header{border-bottom:1px solid #c9cbc4;padding-bottom:.85rem}
.brand{font-size:1.25rem;font-weight:750;letter-spacing:-.04em}
.brand span{font-size:.87rem;letter-spacing:normal;font-weight:500;color:#565c55}
.brand:before{content:"";width:1.8rem;height:2rem;border-radius:.2rem .55rem .55rem .2rem;background:linear-gradient(to right,#173d32 20%,#fff 20% 25%,#173d32 25%)}
h1,h2,p{margin:0 0 .8rem}
h1{font-size:clamp(1.65rem,5vw,2.05rem);line-height:1.18;letter-spacing:-.035em;margin-top:1.4rem}
h2{font-size:1.05rem}
button,input,select,summary{font:inherit;accent-color:#173d32}
code{display:block;font:normal .93rem/1.4 monospace;color:#173d32;overflow-wrap:anywhere}
button,summary{cursor:pointer;font-weight:650}
button{min-height:44px;background:#173d32;color:white;border:1px solid transparent;border-radius:.65rem;padding:.7rem 1.1rem}
button:hover{background:#225c4b}
button.link{background:none;padding:0;color:#38493f;font-size:.92rem;font-weight:550}
a,summary{color:#14523e;text-underline-offset:.18rem}
button.link:hover,summary:hover{text-decoration:underline}
:focus-visible{outline:3px solid #116ba1;outline-offset:3px}
.choices{display:grid;gap:.5rem;margin:1.2rem 0}
.option{justify-content:space-between;width:100%;text-align:left;background:white;border-color:#c6cac2;color:inherit;padding:.75rem 1rem}
.option:after{content:"›";font-size:1.5rem;font-weight:400;color:#526054}
.option:hover,.option:focus-visible{background:#edf5ef;border-color:#346550}
small,footer,.note{display:block;font-size:.9rem;font-weight:400;color:#4e574f}
footer{border-top:1px solid #c9cbc4;margin-top:1.35rem;padding:.95rem 0}
.note,.error,.saved{border-radius:.65rem;padding:1rem;margin:1rem 0}
.note{background:#e9ede7}
.error{background:#fff0e5;color:#802910;border:1px solid #bb6f45}
.saved{background:#e0efe5;color:#183f2f}
.fields,label,details{display:block;margin:1rem 0}
label{font-weight:600}
input:not([type=checkbox]),select{display:block;margin:.3rem 0;width:100%;min-width:0;padding:.65rem .7rem;border:1px solid #878d84;border-radius:.45rem;background:white;color:inherit;font-weight:400}
input::placeholder{color:#646962}
input[type=checkbox]{margin:.24rem .55rem 0 0;flex:none;width:1.18rem;height:1.18rem}
.check{display:flex;align-items:flex-start}
.danger{color:#803606}
.fields button{width:100%}
{{if .Picker}}
.catalog-tools,.caps{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:.4rem}
#models{display:grid;grid-template-columns:minmax(0,1fr);gap:.4rem;max-height:min(46vh,28rem);overflow:auto;padding:.25rem}
#models button{background:white;color:inherit;text-align:left;border-color:#c6cac2;padding:.65rem .8rem;overflow-wrap:anywhere}
#models button:hover,#models [aria-selected=true]{background:#edf5ef;border-color:#346550}
#models [aria-selected=true]{box-shadow:inset .25rem 0 #173d32}
.caps{justify-content:flex-start;font-size:.8rem}
.caps span{background:#e5eee7;padding:.1rem .45rem;border-radius:.4rem;margin-top:.35rem}
.caps .no{background:#efece5;color:#65563f}
{{end}}
@media(max-width:28rem){.saved button{width:100%}.option{padding:.7rem}.wrap{padding:.7rem 0}}
</style>
</head>
<body><div class="wrap">
{{$active := and .Form (ne .Step "done") (ne .Step "canceled")}}
<header>
  <div class="brand">InkBot <span>Tablet setup</span></div>
  {{if $active}}<form method="post" action="/cancel">{{template "stamp" .}}<button class="link" type="submit">Cancel setup</button></form>{{end}}
</header>
<main>
{{if .Error}}<p class="error" role="alert">{{.Error}}</p>{{end}}
{{if eq .Step "pick"}}
  <h1>Choose how to chat</h1>
  <p>Use one provider at a time. InkBot never switches to a paid API if your plan runs out.</p>
  {{template "privacy" .}}
  <form method="post" action="/select" class="choices" aria-label="Choose a provider">
    {{template "stamp" .}}
    <button class="option" type="submit" name="mode" value="demo"><span>Use offline demo<small>No account, model requests or web searches.</small></span></button>
    <button class="option" type="submit" name="mode" value="chatgpt"><span>ChatGPT plan<small>Sign in with OpenAI. Uses plan allowance or permitted credits.</small></span></button>
    <button class="option" type="submit" name="mode" value="live"><span>Claude API<small>Use an Anthropic API key. Separate from a Claude subscription.</small></span></button>
    <button class="option" type="submit" name="mode" value="openai"><span>OpenAI API<small>Pay for API usage separately from your ChatGPT plan.</small></span></button>
    <button class="option" type="submit" name="mode" value="openrouter"><span>OpenRouter<small>Use OpenRouter credits. Other providers may receive requests.</small></span></button>
    <button class="option" type="submit" name="mode" value="custom"><span>Custom server<small>Connect to a trusted OpenAI-compatible endpoint.</small></span></button>
  </form>
{{else if eq .Step "routerSaved"}}
  <h1>Use your saved OpenRouter settings?</h1>
  <p>OpenRouter may send requests to other providers. Check routing, retention and costs first.</p>
  {{template "sharing" .}}
  {{template "reuse" .}}
  <form method="post" action="/catalog">{{template "stamp" .}}<button type="submit" class="link">Replace saved settings</button></form>
{{else if eq .Step "catalog"}}
  <h1>Choose an OpenRouter model</h1>
  {{if .Picker}}
    <p>Review the exact model ID before entering your key. Image input supports handwriting. Tools work with your tablet’s Document access and Web choices.</p>
    <div id="search" hidden>
      <label for="filter">Filter by provider, name or model ID</label>
      <input id="filter" type="search" role="combobox" aria-autocomplete="list" aria-expanded="true" aria-controls="models" aria-describedby="hint" placeholder="Try a few letters" autocomplete="off" autocapitalize="none" spellcheck="false" maxlength="256">
      <small id="hint">Filtering stays in your browser. Use ↑ or ↓ then Enter, or select a row.</small>
    </div>
  {{else}}
    <p class="note">The public model list is unavailable. You can still enter an exact model ID.</p>
  {{end}}
  <div class="catalog-tools">
    {{if .Picker}}<small id="count" role="status">{{len .Catalog}} model{{if ne (len .Catalog) 1}}s{{end}}</small>{{end}}
    <form method="post" action="/manual">{{template "stamp" .}}<button type="submit" {{if .Picker}}class="link"{{end}}>Enter ID manually</button></form>
  </div>
  {{if .Picker}}
    <form method="post" action="/model">
      {{template "stamp" .}}
      <div id="models" role="listbox" aria-label="OpenRouter models">
        {{range $i,$m := .Catalog}}
          <button type="submit" role="option" id="option-{{$i}}" name="model" value="{{$m.ID}}" data-vendor="{{$m.Vendor}}" aria-selected="false">
            <span class="name">{{$m.Name}}</span><code>{{$m.ID}}</code>
            <span class="caps">
              {{if eq $m.Images "yes"}}<span>Images</span>{{else if eq $m.Images "no"}}<span class="no">No images</span>{{end}}
              {{if eq $m.Tools "yes"}}<span>Tools</span>{{else if eq $m.Tools "no"}}<span class="no">No tools</span>{{end}}
            </span>
          </button>
        {{end}}
      </div>
    </form>
    <script>` + routerFilter + `</script>
  {{end}}
{{else if eq .Step "settings"}}
  <h1>Set up {{if eq .Mode "custom"}}your server{{else}}{{template "provider" .Mode}}{{end}}</h1>
  {{if eq .Mode "live"}}<p>Claude API usage is billed by Anthropic, not covered by your Claude subscription.</p>
  {{else if eq .Mode "openai"}}<p>OpenAI API usage is billed separately. This does not use your ChatGPT plan.</p>
  {{else if eq .Mode "openrouter"}}<p>OpenRouter can send your requests to other providers. Check routing, retention and costs first.</p>
  {{else}}<p>Use a server you trust with your messages, documents and any key. It may store or forward requests.</p>
  {{if index .Saved .Mode}}<p class="danger">Reuse only if you trust the saved address. If it uses HTTP, requests and any key are unencrypted.</p>{{end}}{{end}}
  {{template "dashboards" .Mode}}
  {{template "sharing" .}}
  {{if eq .Mode "openrouter"}}
    {{if index .Saved .Mode}}<p>Saving replaces this provider’s settings and key.</p>{{end}}
    <div class="saved">
      {{if .RouterID}}<div>Selected model<code>{{.RouterID}}</code></div>{{else}}<strong>Manual model ID</strong>{{end}}
      <form method="post" action="/catalog">{{template "stamp" .}}<button class="link" type="submit">Change model</button></form>
    </div>
    {{template "settings" .}}
  {{else if index .Saved .Mode}}
    {{template "reuse" .}}
    <details {{if .Error}}open{{end}}><summary>Replace saved settings</summary>
    <p>Enter all settings again. Saving replaces this provider's profile, including its key.</p>
    {{template "settings" .}}</details>
  {{else}}{{template "settings" .}}{{end}}
{{else if eq .Step "chatgpt"}}
  <h1>Connect your ChatGPT plan</h1>
  <p>Sign in only on OpenAI’s site and allow plan usage. InkBot stores its own authorization on the tablet. It can't read your ChatGPT conversations. No API key is needed.</p>
  {{template "plan" .}}
  {{template "sharing" .}}
  {{if index .Saved .Mode}}{{template "reuse" .}}<h2>Sign in again or switch accounts</h2>{{end}}
  <form method="post" action="/authorize" class="fields">
    {{template "stamp" .}}
    {{if .Accounts}}
      <label>ChatGPT registration
        <select name="account">{{range $i,$a := .Accounts}}
          <option value="{{$a.ClientID}}" {{if eq $a.ClientID $.Selected}}selected{{end}}>{{if $a.Email}}{{$a.Email}}{{else}}Profile {{number $i}}{{end}}{{if eq $a.ClientID $.Selected}} (active){{end}}</option>{{end}}
          <option value="">Add another account or workspace</option>
        </select>
      </label>
      <label class="check"><input type="checkbox" name="consent" value="yes">Ask for plan access again if previously declined</label>
    {{end}}
    <button type="submit">Continue with ChatGPT</button>
  </form>
{{else if eq .Step "models"}}
  <h1>Use your ChatGPT plan?</h1>
  {{if .Email}}<p>Signed in as <strong>{{.Email}}</strong>.</p>{{end}}
  {{template "plan" .}}
  <form method="post" action="/activate" class="fields">
    {{template "stamp" .}}
    <label>Choose a model
      <select name="model" required>
        {{if ne (len .Models) 1}}<option value="" disabled selected>Select a model</option>{{end}}
        {{range .Models}}<option value="{{.Slug}}"{{if eq (len $.Models) 1}} selected{{end}}>{{if .Name}}{{.Name}} · {{end}}{{.Slug}}</option>{{end}}
      </select>
      <small>Choose a model with tools for documents and web search, and image input for handwriting.</small>
    </label>
    {{template "sharing" .}}
    <button type="submit">Use ChatGPT plan</button>
  </form>
{{else if eq .Step "done"}}
  <h1>Return to your terminal</h1>
  <p><strong>{{template "provider" .Mode}} selected.</strong> You can close this tab. Keep the terminal open until it confirms startup and follow any remaining prompts.</p>
  <p>Then open a document, tap <strong>InkBot</strong> and check the provider label before sending a question.</p>
{{else if eq .Step "canceled"}}
  <h1>Setup canceled</h1>
  <p>This setup won't start a provider. Close this tab and return to the terminal.</p>
{{else}}
  <h1>Setup unavailable</h1><p>Return to your terminal and start setup again.</p>
{{end}}
{{if and $active (ne .Step "pick")}}
  <form method="post" action="/back">{{template "stamp" .}}<button type="submit" class="link">← Back to providers</button></form>
{{end}}
</main>
<footer>InkBot is an independent app for reMarkable.{{if $active}} Keep your terminal open and this private setup link to yourself.{{end}}</footer>
</div></body></html>

{{define "stamp"}}<input type="hidden" name="form" value="{{.Form}}">{{end}}
{{define "provider"}}{{if eq . "live"}}Claude API{{else if eq . "chatgpt"}}ChatGPT plan{{else if eq . "openai"}}OpenAI API{{else if eq . "openrouter"}}OpenRouter{{else if eq . "custom"}}Custom server{{else if eq . "demo"}}Offline demo{{end}}{{end}}
{{define "privacy"}}<div class="note"><p>` + webSearchNotice + `</p><p>` + documentAccessNotice + `</p>` + localChatNotice + `</div>{{end}}
{{define "sharing"}}{{template "privacy" .}}<p>Ordinary live questions can include recent chat, ink and available document path or title, page and position.</p>{{end}}
{{define "plan"}}<p>Requests count against your plan or permitted credits, with no API-key fallback. <a href="https://chatgpt.com/settings/usage" target="_blank" rel="noopener noreferrer">Manage usage</a></p>{{end}}
{{define "reuse"}}
  <div class="saved"><strong>Saved on this tablet</strong>
    <form method="post" action="/reuse">{{template "stamp" .}}<button type="submit">Use saved {{template "provider" .Mode}}</button></form>
  </div>
{{end}}
{{define "dashboards"}}
  {{if eq . "live"}}
    <p><a href="https://platform.claude.com/settings/keys" target="_blank" rel="noopener noreferrer">Anthropic API keys</a> · <a href="https://platform.claude.com/docs/en/about-claude/models/overview" target="_blank" rel="noopener noreferrer">Claude models</a></p>
  {{else if eq . "openai"}}
    <p><a href="https://platform.openai.com/api-keys" target="_blank" rel="noopener noreferrer">OpenAI API keys</a> · <a href="https://developers.openai.com/api/docs/models" target="_blank" rel="noopener noreferrer">OpenAI models</a></p>
  {{else if eq . "openrouter"}}
    <p><a href="https://openrouter.ai/settings/keys" target="_blank" rel="noopener noreferrer">OpenRouter API keys</a> · <a href="https://openrouter.ai/models" target="_blank" rel="noopener noreferrer">OpenRouter models</a></p>
  {{end}}
{{end}}
{{define "settings"}}
  <form method="post" action="/save" class="fields" autocomplete="off">
    {{template "stamp" .}}
    {{if eq .Mode "custom"}}
      <label>API base URL
        <input type="url" name="base_url" maxlength="2048" placeholder="https://server.example/v1" autocapitalize="none" spellcheck="false" required>
        <small>Include the API prefix, often /v1. InkBot adds /chat/completions.</small>
      </label>
      <label class="check danger"><input type="checkbox" name="allow_http" value="yes"><span>Allow unencrypted HTTP for a private IP
        <small class="danger">Anyone on the network path could read or change messages, documents and your key. Prefer HTTPS.</small></span>
      </label>
    {{end}}
    {{if not .RouterID}}
    <label>Model ID{{if eq .Mode "live"}} (optional){{end}}
      <input type="text" name="model" maxlength="256" autocapitalize="none" spellcheck="false"
        placeholder="{{if eq .Mode "live"}}claude-sonnet-4-6{{else if eq .Mode "openai"}}e.g. gpt-5-mini{{else if eq .Mode "openrouter"}}e.g. openai/gpt-5-mini{{else}}your-server-model-id{{end}}" {{if ne .Mode "live"}}required{{end}}>
      <small>{{if eq .Mode "live"}}Leave blank for claude-sonnet-4-6. {{else if eq .Mode "openrouter"}}Use the provider/model ID. {{end}}Choose an image-capable model for handwriting.</small>
    </label>
    {{end}}
    <label>API key{{if eq .Mode "custom"}} (optional){{end}}
      <input type="password" name="api_key" maxlength="4096" autocomplete="section-{{.Mode}} new-password"
        data-lpignore="true" data-1p-ignore spellcheck="false" {{if ne .Mode "custom"}}required{{end}}>
      <small>Use only a key issued by this provider. {{if eq .Mode "custom"}}Check the URL and clear any autofill. Leave blank for a keyless server. {{end}}Settings are saved on your tablet.</small>
    </label>
    {{if ne .Mode "live"}}
      <label class="check"><input type="checkbox" name="tools" value="yes" checked><span>Allow document tools and web search
        <small>Clear to disable both for this profile. Otherwise the tablet’s Document access and Web settings still apply. Checking this box does not approve Exa.</small></span>
      </label>
    {{end}}
    {{if eq .Mode "custom"}}
      <label class="check"><input type="checkbox" name="disable_streaming" value="yes"><span>Disable streaming
        <small>Use this if your server rejects streaming. Replies will appear all at once.</small></span>
      </label>
    {{end}}
    <button type="submit">{{if index .Saved .Mode}}Replace settings and use{{else}}Save and use{{end}} {{template "provider" .Mode}}</button>
  </form>
{{end}}`))
