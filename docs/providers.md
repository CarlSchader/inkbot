# Choose an InkBot provider

Start with the **offline demo** in [quick install](../README.md#quick-install-from-macos-or-linux). On a supported tablet, tap the **provider name → [Connections](#connections-on-the-tablet)** to switch later. To use the computer wizard instead, save any draft you need, close the panel and run **one** of these commands on your computer using the `inkbot-setup` script for the installed standalone version:

```sh
bash inkbot-setup --login        # browser wizard
bash inkbot-setup --login --cli  # terminal picker
```

**Check permissions before your first live question, even if you’re reusing saved settings.** With tools enabled, [Saved text, Search library and Saved images](manual.md#ask-about-saved-documents) default on when available. For ordinary questions, the model can request excerpts from other files and images of **one saved page per question**, including scans or handwriting, without preview. Turn off **Sharing → Document access → Saved text** to block all three. [Web search](#web-search-and-document-access) requires a separate choice. Even with a local model, search terms sent to Exa may reveal chat or notes. Check **Sharing → Web**. A saved **Off** stays off; an older **On** isn’t permission to use Exa.

**Local history is on by default** on supported tablets, including demo. InkBot saves recent text, pen input, replies, activity times and page associations without encryption. **Chats** shows only the current profile’s chats. Turning saving off in **Chats → Settings** or **Sharing → Chat history** deletes all chats for that document and profile. Ordinary live questions include up to five recent exchanges from the active chat, including previous ink, even with saving off. [Browse, continue or delete a chat](manual.md#local-chat-history)

For Vellum or manual installations outside the standalone installer's checks, [open the same wizard through SSH](setup.md#use-the-wizard-without-the-installer). The commands in the table are direct alternatives in a **private tablet SSH shell**, from `/home/root/inkbot`.

| Mode | Destination and account | Setup |
| --- | --- | --- |
| `demo` | Offline; no model calls or web searches | `./inkbot.sh start demo` |
| `chatgpt` | OpenAI, using an eligible ChatGPT plan | [Sign in through InkBot](manual.md#use-your-chatgpt-plan), then `./inkbot.sh start chatgpt` to reconnect |
| `live` | Anthropic Claude API | [Set up the Claude key](manual.md#switch-to-live-claude), then `./inkbot.sh start live` |
| `openai` | OpenAI API at `https://api.openai.com/v1` | `./inkbot.sh configure openai`, then `./inkbot.sh start openai` |
| `openrouter` | OpenRouter at `https://openrouter.ai/api/v1` | `./inkbot.sh configure openrouter`, then `./inkbot.sh start openrouter` |
| `custom` | An OpenAI-compatible server you explicitly trust | `./inkbot.sh configure custom`, then `./inkbot.sh start custom` |

**OpenAI API billing is separate from your ChatGPT plan.** OpenRouter can route data to other model providers. Check the service's costs, routing, retention and privacy settings. InkBot uses just one mode at a time; it never substitutes another provider, key or plan authorization.

Even with a local model, an eligible standalone install can contact GitHub for [release checks](setup.md#in-app-updates) when you open InkBot. Turn off **Daily checks** in **Menu → Updates** to prevent automatic checks. The offline demo only checks on request.

## In the wizard

- Pick one connection. **Use saved** restarts the bridge with that provider's saved settings. **Replace saved settings** requires entering the model, key and other options again; the browser doesn't display previously saved secrets or restore rejected form data. Check for unwanted autofill and do not let the browser remember API keys.
- **ChatGPT plan** uses **Continue with ChatGPT**. Enter login details only on OpenAI's site. Check the account and model before clicking **Use ChatGPT plan**, even if there's only one eligible model. A new sign-in requires a browser even in CLI mode.
- **Claude API**, **OpenAI API** and **OpenRouter** link to their own key and model pages. Paste only a key for the selected service in the masked field. **Custom server** accepts its own optional key. Use image-capable models for ink. Clear **Allow document tools and web search** for plain chat models. This disables both for that profile without changing the tablet’s Document access or Web preferences. Allowing tools in setup doesn’t grant Exa access. The CLI asks about streaming separately for custom servers.
- Selecting a provider is not a live model test. Return to the terminal for startup status, reopen InkBot and [check the connection](manual.md#choose-a-provider). If canceled or interrupted, check the running mode before sending anything.
- **Check Sharing after switching.** Look at the history status and permissions for the new profile. Changing the account, model, key, endpoint or profile options, or signing in to ChatGPT again, can start a separate history with saving on. Earlier chats aren't erased or copied to the new profile. Return to the same profile and original document to continue an earlier chat. **All chats** never combines profiles.

## Connections on the tablet

Tap the active **provider name → Connections**. This option requires a matching InkBot panel and verified standalone or Vellum service. If it's missing, use your original setup method. Home Manager and directly launched bridges keep their own provider configuration.

- **Switch:** Choose a saved provider or **Offline demo**. Review the destination, model when shown, tool access, any custom timeout or token limit, and billing. Scroll through the notice, then tap the confirmation button, for example **Use OpenRouter**. No test question is sent. A successful switch starts a new session, clears the previous draft and any prepared saved-content review, and opens the selected profile’s history, queued drafts and study deck. Copy unsaved replies or drafts first. **Cancel** keeps the current chat. Finish any pending update or history save before switching.
- **Test connection (non-sending):** Tap **Test connection** on the review or active connection screen to run a bounded, read-only `GET /models` reachability check against that saved profile (offline demo and ChatGPT plan are checked locally only). No prompt is sent, no inference is billed, redirects are not followed, and API keys are never echoed. Testing does not activate a profile or invalidate a pending review.
- **ChatGPT plan:** Only an existing sign-in can be reused. For a new sign-in, use the computer wizard or [setup over SSH](setup.md#use-the-wizard-without-the-installer). Never type a ChatGPT token into an API key field.
- **First API profile & named custom presets:** Choose Claude API, OpenAI API, OpenRouter or Custom server, then **Create profile**. Under **Custom server**, you can also save up to **8 named custom presets** (for example `spark` or `ollama`), each with its own isolated chat history, queued drafts and study decks, plus optional bounded **timeout** (`30`–`600` seconds; default `95`s) and **max tokens** (`256`–`16384`; default `1024`) for slower local reasoning models. Inactive named custom presets can be deleted from Connections without affecting chat history. Enter the model ID, not a key. For a custom server enter its trusted API base URL first. The tablet editor restricts unencrypted HTTP to approved private, loopback or Tailscale IPv4 literals with separate consent. Use computer setup for IPv6. **Tools** starts off where offered; enabling it still respects your Sharing settings and does not grant Exa Web access. Use only that provider’s own key in the **hidden** key field. A custom server can be keyless.
- **Save profile only** stores the new settings locally without encryption. It does not switch connections. Tap **Review profile**, then explicitly choose **Use** to switch. To replace an existing profile, use computer setup. Canceling, leaving the editor or losing focus before saving discards the entry. After leaving the form, tap **Type** before using a hardware keyboard in chat again. This keeps stray key presses out of your draft.

If saving or switching is interrupted, reopen InkBot and check the active provider before trying again. A missing confirmation doesn’t prove nothing changed. Don't repeat a live question just to test settings; **Send** may cost money. Switching doesn't revoke credentials. Check **Sharing** and **Chats** before sending.

## Choose an OpenRouter model

Choose **OpenRouter** in the setup wizard. For a new profile, search the list or enter the exact model ID, usually `vendor/model`. If you already have a profile, **Use saved OpenRouter** skips the picker; **Replace saved settings** opens it.

- **Browser:** On **Choose an OpenRouter model**, type part of the vendor, model name or ID. Tap a result or use ↑/↓ and Enter. **Enter ID manually** works without JavaScript or if the catalog is unavailable.
- **Terminal:** Choose `4` in `setup --cli`, or use `./inkbot.sh configure openrouter`. Type to filter, then press ↑/↓ and Enter to select. Press Tab to enter an exact ID instead. If the catalog is unavailable, enter the ID at the prompt. Esc or Ctrl+C cancels the picker without saving.
- **Before saving:** Check the full ID. **Images** indicates image input for ink, scans and attachments; **Tools** indicates function calling for document and web tools. A missing or unknown badge doesn’t confirm support. Check the model’s pricing and routing, then enter your OpenRouter key only in the masked field or at the hidden prompt. Confirm the save explicitly.

When you use the computer wizard or CLI to choose a new model, the tablet fetches OpenRouter’s [public catalog](https://openrouter.ai/api/v1/models) over HTTPS. The tablet’s Connections form instead accepts a manually entered ID. That request includes no API key, filter text, chats or notes. InkBot matches locally and never picks a substitute if the list is unavailable or nothing matches. Manual entry works offline; live questions still need a connection.

**Check what’s running:** Reopen InkBot and tap **OpenRouter** or the abbreviated ID at the top. Look for **Active model ID or alias**, even if tools are off. Tap **Back** to return. It shows the running bridge’s configured ID or alias (for example, `openrouter/auto`), not a later edit on disk or the downstream model chosen by an alias. This display makes no catalog request. InkBot omits values that look like secrets. Never put an API key in the model field.

### If an OpenRouter reply disappears

Text shown while the model is replying is a preview. Even a complete-looking answer can be followed by a [streaming error](https://openrouter.ai/docs/api_reference/errors-and-debugging#mid-stream-errors). InkBot discards an unconfirmed reply. It doesn’t add that exchange to history or the next question. The last **completed** reply can still be visible. Your question returns to the editor or, if you started another draft, to **Other draft**.

- **Reply limit hit:** Ask for a shorter answer or split the question. InkBot requests up to 1,024 output tokens per OpenRouter call. [Reasoning](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens#reasoning-tokens-and-max_tokens) can use part or all of that budget.
- **Reply filtered** or **OpenRouter error:** The service reported filtering or a failure. Check the model’s restrictions, availability and usage limits.
- **Stream cut short**, **Invalid reply ending** or **Invalid or incomplete reply**: InkBot couldn’t confirm the end of the stream. Check connectivity. The message alone doesn’t establish the cause.

**Retry** sends a new request and can cost extra. If a reviewed question failed, use **Review** to check the content again before **Send once**. InkBot doesn’t retry automatically. If reporting a problem, share only the InkBot version, public model ID if appropriate, tool settings and what happened to the draft. Don’t share prompts, replies, screenshots, account details, keys or raw logs.

## Web search and document access

**Web: Choose** means Web is off until you decide. In an eligible live profile, tap **Sharing → Web: Choose → Use Exa** or **Keep Web off**. If the choice opens on an ordinary **Send**, no question has been sent. Return to your draft and tap **Send** again. To change a saved choice, open **Sharing → Web: Off → Use Exa** or **Sharing → Web: On → Turn off**. The choice applies across eligible providers and restarts. Demo and profiles with tools disabled never use InkBot’s Web search.

With Web on, the model can ask InkBot for up to two [Exa searches](https://exa.ai/docs/get-started/exa-mcp) per ordinary question. Exa sees your IP address, model-written terms and any requested publication date cutoff, not your provider key or attachments. Keyless access requires direct IPv4 and can be rate-limited or denied; availability and current results aren’t guaranteed. InkBot doesn’t open result links or fall back to another search engine. A tool round can add a billable model request even if the lookup fails.

**Web: On** doesn’t mean the model searched. Check [notices and sources](manual.md#web-search) on the latest reply. A search failure is different from no matches, a model skipping Web or a provider denying a chat request. A listed publication date is not proof that the result is current.

**OpenRouter:** For ordinary questions with Web on, the panel requires an endpoint that [supports the request parameters](https://openrouter.ai/docs/guides/routing/provider-selection#requiring-providers-to-support-all-parameters), including tools. Filtering eligible endpoints can change the route and price. InkBot keeps your model ID or alias; an alias can still select different models. Tool support doesn’t guarantee the model will search. If OpenRouter can’t serve the request, check the model and tool support or turn off Web and Saved text for plain chat. InkBot doesn’t retry without tools.

**Sharing → Document access** is independent of Web. To keep reads in the open document, turn **Search library** off. For ordinary text-only reads, turn **Saved images** off. **Saved text: Off** pauses both without forgetting their settings. With [Tools → Circle](manual.md#circle-and-ask), ordinary saved reads are limited to the outlined box, with no library search. An image requires **Sharing → Selection access → Crop image** for that question, without preview. **Tools → Attach view** is a separate choice and unavailable with a selection. Turning Web off does **not** prevent your selected provider from receiving the question, chat context or permitted excerpts.

**[Tools → Review saved content](manual.md#review-saved-content)** requires a live profile with document tools and **Saved text** on. **Preview** reads locally. A crop needs its own **Crop image** choice here and an image-capable model. **Send once** sends your draft and the reviewed content to the selected provider. InkBot omits earlier messages and automatic document location details, and offers no Web or document tools for this request. Your provider’s data policy and charges still apply. A later ordinary question can include this exchange, even if the answer quotes the reviewed material.

If saving a Web change fails or another panel changed it, search stays off in that panel. Use **Save Off instead** (or **Retry saving Off**) before restarting, then choose **Use Exa** only if you want it. See [rollback to 0.13.0](setup.md#upgrades-cancellation-and-recovery). [GitHub release checks](setup.md#in-app-updates) have their own switch.

## Save settings and start manually

For example, to use OpenAI API billing:

```sh
cd /home/root/inkbot
./inkbot.sh configure openai
./inkbot.sh start openai
```

For OpenRouter or your own server, replace `openai` in **both** commands with `openrouter` or `custom`.

1. Enter a model ID available to that account or server. For OpenRouter, [pick a model or enter its ID](#choose-an-openrouter-model). Choose image input for handwriting and page images.
2. Answer **yes** for document tools and web search only if the model and endpoint support function calling. **Yes** respects the tablet’s Document access and Web settings. **No** disables both tools for this profile. This doesn't turn off local history, ordinary page details, the ink pad or attachments you send yourself.
3. For `custom`, enter the [API base URL](#connect-to-your-own-server) and review any HTTP warning.
4. Paste the **selected provider's own API key only at the hidden prompt**. Wait for that prompt; don't paste multiple answers at once. For `custom`, press Enter for no authentication or use a dedicated key issued by that server. Never enter a ChatGPT token or a key for a different server. Don't put keys in URLs, command arguments, chat, shell history or bug reports.

`configure` replaces just that saved profile. It **does not change the running bridge** or call a model. Only the OpenRouter picker requests a public model list. Ctrl+C cancels. `start` checks the local settings before switching, but only a successful reply confirms network access, credentials and model support. After switching, reopen InkBot, check the provider name and the history status in **Sharing**, then test with non-sensitive text. No XOVI restart is needed just to change providers.

Run `start` again after edits or a reboot; you don't need to re-enter the key. `start demo` switches back to offline mode. If a check fails, the previous mode may still be running. Use `/home/root/inkbot/inkbot.sh stop` to stop it.

## Switch from ChatGPT to OpenRouter

You don’t need to reinstall InkBot or sign out of ChatGPT. Each profile keeps its own [chat history](manual.md#local-chat-history). **OpenRouter bills separately** from your ChatGPT plan and may route requests to other providers.

Copy any draft, close the InkBot panel and connect the unlocked tablet to your computer with a USB data cable.

**Standalone shortcut:** On your **computer**, run `bash inkbot-setup --login` from the folder with the installer matching your InkBot version. Choose **OpenRouter** in the browser and use saved settings or set up a profile. Enter your API key only in the masked key field. Finish in the terminal and [check the switch](#check-the-switch). For a terminal-only switch, follow the USB steps below.

### Find the SSH password

On the tablet, open **Menu → Settings → Help → Copyright and licenses → GPLv3 Compliance**. If **Help** isn’t in the sidebar, try **Settings → General → Help → About → Copyrights and licenses → GPLv3 Compliance** ([reMarkable Support](https://support.remarkable.com/articles/Knowledge/Developer-mode)). Use the tablet’s unique SSH password, not your reMarkable account password or lock PIN.

### Use SSH over USB

1. On your **computer**, open a private terminal and run (no Wi-Fi SSH needed):

   ```sh
   ssh root@10.11.99.1
   ```

2. Verify the tablet’s host key fingerprint before typing `yes` if prompted. Stop if the key changed unexpectedly. Enter the [tablet’s SSH password](#find-the-ssh-password) **only at the SSH password prompt**, then press Enter. Nothing appears as you type.

3. The same terminal now runs commands **on the tablet**. Start the wizard:

   ```sh
   /home/root/inkbot/inkbot.sh setup --cli
   ```

4. Enter `4` for **OpenRouter**. If offered, choose `1` to use saved settings (skip to step 6) or `2` to replace them.

5. For new or replacement settings, wait for each prompt:
   - [Pick an OpenRouter model](#choose-an-openrouter-model) or press Tab to enter the [model ID](https://openrouter.ai/models) (`vendor/model`) manually. Choose a model with image input for **Ink**. In 0.7.1 and 0.8.0, enter the ID directly at `Model ID:`.
   - At `Allow document tools and web search for this profile?`, enter `n` to disable both. Choose `y` only if your model supports tool calling and you want those tools. Review [document and Web permissions](#web-search-and-document-access). In 0.7.1 and 0.8.0 the prompt is `Enable document tools for a tool-capable model? [Y/n]`.
   - Paste your [OpenRouter API key](https://openrouter.ai/settings/keys) only at `Provider API key (hidden):`, never in a command.
   - Check the model ID, then enter `y` to save the profile on the tablet and use it now.

6. When the wizard prints `openrouter`, type `exit` and press Enter to return to your computer.

### Check the switch

Reopen InkBot. If it reports a changed connection, [reset the stale panel](manual.md#choose-a-provider) first. Check that the header shows **OpenRouter** and tap it to check the full ID when available. Review **Document access**, **Web** and **Chat history** under **Sharing**, then try a non-sensitive question in a test notebook to confirm model access.

**To switch back**, [connect over USB](#use-ssh-over-usb) and run `/home/root/inkbot/inkbot.sh start chatgpt` in the **tablet shell** instead of the wizard. Type `exit` and reopen InkBot. This reuses your saved ChatGPT sign-in; a [new sign-in](manual.md#use-your-chatgpt-plan) requires a browser.

## Connect to your own server

`custom` uses **Chat Completions**. Include the server's API prefix (often `/v1`) but **not** `/chat/completions`; InkBot appends that suffix. For example, `https://model.example.org/v1` sends requests to `https://model.example.org/v1/chat/completions`. The server must support system and user messages. Tool calls and image inputs require additional support. If the server rejects tools, configure the profile again and answer **no**. InkBot won't silently resend a failed question without tools.

- **Streaming:** InkBot normally requests Server-Sent Events (`stream: true`) and shows answer text as it arrives. An ordinary JSON completion is also accepted and appears at the end. If the server rejects streaming, select **Disable streaming** in the browser, answer **no** to the CLI wizard's streaming prompt or set `disable_streaming` in the private JSON profile. The older `configure custom` command keeps streaming on. InkBot never silently resends a failed question in another mode.
- **Visible content:** InkBot does not display structured reasoning or tool arguments. Anything the server puts in the public `content` field, including embedded reasoning tags, can appear in the panel, be saved locally and be sent again with later questions. Final replies can display Markdown and math, but follow-ups use the original text. Keep private reasoning out of that field.
- Prefer **HTTPS** with a certificate trusted by the tablet. Set the tablet clock correctly. Use the final address: no redirects, proxy environment variables, URL credentials, query strings or fragments. Keep the path simple, without escapes or `..` segments.
- **HTTP is unencrypted.** An observer on the network path can read or change notebook data, conversation history, responses and any server key. The SSH session used to configure InkBot does **not** protect a separate HTTP connection. Only use HTTP on a trusted, protected route. You must check **Allow unencrypted HTTP** in the browser or type `YES` at the terminal prompt to opt in.
- HTTP requires a numeric loopback, private LAN, IPv6 unique-local or Tailscale-range address. Examples: `http://192.168.1.25:11434/v1`, `http://100.64.0.5:1234/v1`, `http://[::1]:8080/v1`. Loopback means the **tablet**, not your computer. An address in `100.64.0.0/10` alone does not establish a Tailscale connection. HTTP hostnames and public IPs are refused. Don't expose a local model server to the internet.

A custom server need not be local and can log or forward data. As with other live modes, ordinary requests can include recent history, ink and available title, page and position. When enabled, document tools can share the logical notebook path and return excerpts on demand. Unlike 0.7.1 and 0.8.0, **Search library** and **Saved images** now start on when available and follow your saved preferences. Set `tools` to `false` to disable both document tools and web search for this profile. Tool rounds can cause multiple billable model requests. Review [what leaves the tablet](manual.md#using-the-panel-and-what-leaves-the-tablet) before using sensitive material.

### Tailscale / DGX Spark local companion recipe

To pair InkBot with a local OpenAI-compatible server (such as vLLM, llama.cpp or Ollama on a DGX Spark or workstation over Tailscale):

1. Start your server on the companion machine bound to its Tailscale interface (for example `100.64.0.12:8000` exposing `/v1/models` and `/v1/chat/completions`), and verify the tablet can reach it over Tailscale.
2. On the tablet, open **provider name → Connections → Custom server → Add custom profile**, or create `/home/root/.config/inkbot-custom/spark.json` (`0700` dir, `0600` file):

   ```json
   {
     "model": "qwen3-32b",
     "base_url": "http://100.64.0.12:8000/v1",
     "allow_http": true,
     "tools": true,
     "timeout_seconds": 300,
     "max_tokens": 4096
   }
   ```

   Use HTTPS when serving with a trusted Tailscale/TLS certificate (omit `allow_http`). Set `timeout_seconds` (`30`–`600`) and `max_tokens` (`256`–`16384`) higher if your local reasoning model needs longer thinking budgets; existing profiles keep the `95`s / `1024`-token defaults so cloud APIs never incur surprise billing.
3. Tap **Test connection** to verify `GET /v1/models` reachability and confirm your model ID is listed (zero prompt sent), then tap **Use** to activate the preset.
4. **For strictly local-only usage (zero external internet requests):**
   - Turn **Daily checks** off under **Menu → Updates** so standalone InkBot does not contact GitHub on panel open.
   - Keep **Sharing → Web** set to **Off** (or set `"tools": false` in the preset) so InkBot never sends search queries to Exa.

## Private files and offline validation

Chat requests never supply keys or server addresses. The separate Connections form can submit a new API profile to the local bridge, but it never receives saved keys. The bridge reads the selected profile at startup or when you explicitly review and switch. Generated mode files contain only the provider flag. The profile files are separate from Claude's `inkbot.env` and the ChatGPT sign-in directory:

```text
/home/root/.config/inkbot-providers/openai.json
/home/root/.config/inkbot-providers/openrouter.json
/home/root/.config/inkbot-providers/custom.json
/home/root/.config/inkbot-custom/<name>.json
```

The hidden prompt requires an interactive terminal and `stty` (use `ssh -t` for a remote command). Alternatively, create just the file you need using a private editor over SSH. Use a **root-owned directory, mode `0700`**, and **root-owned regular files, mode `0600` from creation**. Don't use links, shared writable parents, editor backups or a synced folder. Anyone with root access can read the settings. On a computer the same paths are relative to your own home directory, owned by your user.

Example `custom.json` for a trusted, keyless LAN server with no tools:

```json
{
  "model": "your-local-model",
  "base_url": "http://192.168.1.25:11434/v1",
  "allow_http": true,
  "tools": false
}
```

Use one JSON object, at most 16 KiB, with unique, case-sensitive fields:

| Field | Meaning |
| --- | --- |
| `model` | Required ID, up to 256 ASCII letters, digits or characters from `_@./:+~-`. |
| `api_key` | Required string for `openai` and `openrouter`; optional for `custom`. A single token, without `Bearer ` or whitespace. |
| `tools` | Optional boolean, defaults to `true`. Set `false` to disable both document tools and web search for this profile. |
| `base_url` | Required only for `custom`. Do not set for public API profiles. |
| `allow_http` | `custom` only: must be `true` to acknowledge plaintext HTTP. Omit for HTTPS. |
| `disable_streaming` | `custom` only: set `true` for a server that requires non-streaming requests. Default `false`. |
| `timeout_seconds` | `custom` only: optional integer `30`–`600` seconds for slower local or reasoning models. Default `95`. |
| `max_tokens` | `custom` only: optional integer `256`–`16384` output token budget. Default `1024`. |

To validate without starting the bridge or contacting a provider, run e.g. `/home/root/inkbot/inkbot -provider custom -check-profile` (or `-provider custom:spark -check-profile`). Success is silent. The equivalent standalone setup and run flags are `-provider custom -configure` and `-provider custom`.

**Removal & rollback:** `stop`, manual uninstall and normal Vellum removal preserve profiles, custom presets, local chat history, queued drafts and study decks. Older InkBot versions (`0.15.0` and earlier) safely ignore `/home/root/.config/inkbot-custom/`, `inkbot-drafts/` and `inkbot-study/` on rollback (omit `timeout_seconds` and `max_tokens` from default `custom.json` if rolling back directly to `0.15.0` with `custom` active). Before removing an API profile, use **Chats** in the original documents to delete any chats you don’t want to keep while that profile is still active. Then stop the bridge and remove its JSON file. Deleting the file alone does **not** erase chats. To delete saved chats, queued drafts and study decks for every profile, [erase all local data](manual.md#stop-roll-back-or-uninstall) before uninstalling. `vellum purge inkbot` also removes recognized local chats, queued drafts, study decks, private profiles, custom presets, the Claude key and local ChatGPT settings. Ordinary removal and upgrades preserve Web and Document access preferences. An explicit Vellum purge clears recognized preferences. After reinstalling, missing document permissions default on; a missing Web preference requires a new choice. Deleting a local file doesn't revoke a key or plan grant. Revoke unused API keys with their issuers and use `inkbot.sh logout` for ChatGPT before uninstalling.
