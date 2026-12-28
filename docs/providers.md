# Choose an InkBot provider

Start with the **offline demo** in [quick install](../README.md#quick-install-from-macos-or-linux). To change provider later, save any draft you need, close the panel and run **one** of these commands on your computer using the `inkbot-setup` script for the installed version:

```sh
bash inkbot-setup --login        # browser wizard
bash inkbot-setup --login --cli  # terminal picker
```

**Local history is on by default** on supported tablets, including demo. InkBot saves recent chat text, pen prompts and replies per document and profile, without encryption. Use **History → Turn off & delete** to stop saving the current chat. Live questions include up to five recent exchanges, including previous ink, even with saving off. [What is saved and how to clear it](manual.md#local-chat-history)

For Vellum or manual installations outside the standalone installer's checks, [open the same wizard through SSH](setup.md#use-the-wizard-without-the-installer). The commands in the table are direct alternatives in a **private tablet SSH shell**, from `/home/root/inkbot`.

| Mode | Destination and account | Setup |
| --- | --- | --- |
| `demo` | Offline; no model calls | `./inkbot.sh start demo` |
| `chatgpt` | OpenAI, using an eligible ChatGPT plan | [Sign in through InkBot](manual.md#use-your-chatgpt-plan), then `./inkbot.sh start chatgpt` to reconnect |
| `live` | Anthropic Claude API | [Set up the Claude key](manual.md#switch-to-live-claude), then `./inkbot.sh start live` |
| `openai` | OpenAI API at `https://api.openai.com/v1` | `./inkbot.sh configure openai`, then `./inkbot.sh start openai` |
| `openrouter` | OpenRouter at `https://openrouter.ai/api/v1` | `./inkbot.sh configure openrouter`, then `./inkbot.sh start openrouter` |
| `custom` | An OpenAI-compatible server you explicitly trust | `./inkbot.sh configure custom`, then `./inkbot.sh start custom` |

**OpenAI API billing is separate from your ChatGPT plan.** OpenRouter can route data to other model providers. Check the service's costs, routing, retention and privacy settings. InkBot uses just one mode at a time; it never substitutes another provider, key or plan authorization.

Even with a local model, an eligible standalone install can contact GitHub for [release checks](setup.md#in-app-updates) when you open InkBot. Turn off **Daily checks** in **Updates** to prevent automatic checks. The offline demo only checks on request.

## In the wizard

- Pick one connection. **Use saved** restarts the bridge with that provider's saved settings. **Replace saved settings** requires entering the model, key and other options again; the browser doesn't display previously saved secrets or restore rejected form data. Check for unwanted autofill and do not let the browser remember API keys.
- **ChatGPT plan** uses **Continue with ChatGPT**. Enter login details only on OpenAI's site. Check the account and model before clicking **Use ChatGPT plan**, even if there's only one eligible model. A new sign-in requires a browser even in CLI mode.
- **Claude API**, **OpenAI API** and **OpenRouter** link to their own key and model pages. Paste only a key for the selected service in the masked field. **Custom server** accepts its own optional key. Use image-capable models for ink. Turn off **Allow document tools** for plain chat models. The CLI asks about streaming separately for custom servers.
- Selecting a provider is not a live model test. Return to the terminal for startup status, reopen InkBot and [check the connection](manual.md#choose-a-provider). If canceled or interrupted, check the running mode before sending anything.
- **Check History after switching.** Changing the account, model, key, endpoint or profile options, or signing in to ChatGPT again, can start a separate history with saving on. Earlier chats aren't erased or copied to the new profile. A matching saved profile can reopen its own conversation.

## Save settings and start manually

For example, to use OpenAI API billing:

```sh
cd /home/root/inkbot
./inkbot.sh configure openai
./inkbot.sh start openai
```

For OpenRouter or your own server, replace `openai` in **both** commands with `openrouter` or `custom`.

1. Enter a model ID available to that account or server. OpenRouter typically uses `vendor/model`. Choose a model with image input for handwriting and page images.
2. Answer **yes** for document tools if the model and endpoint support function calling. Answer **no** for plain chat or to disable saved-document access for this profile. This doesn't turn off local history, ordinary page details, the ink pad or attachments you send yourself.
3. For `custom`, enter the [API base URL](#connect-to-your-own-server) and review any HTTP warning.
4. Paste the **selected provider's own API key only at the hidden prompt**. Wait for that prompt; don't paste multiple answers at once. For `custom`, press Enter for no authentication or use a dedicated key issued by that server. Never enter a ChatGPT token or a key for a different server. Don't put keys in URLs, command arguments, chat, shell history or bug reports.

`configure` replaces just that saved profile. It makes no network request and **does not change the running bridge**. Ctrl+C cancels. `start` checks the local settings before switching, but only a successful reply confirms network access, credentials and model support. After switching, reopen InkBot, check the provider and History labels and test with non-sensitive text. No XOVI restart is needed just to change providers.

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
   - In 0.7.1 and 0.8.0, enter the [OpenRouter model ID](https://openrouter.ai/models) (`vendor/model`) at `Model ID:`. If your version offers a model picker, select the model or enter the ID manually. Choose a model with image input for **Ink**.
   - At the tools prompt (`Enable document tools for a tool-capable model? [Y/n]` in 0.7.1 and 0.8.0), enter `y` only if the model supports tool calling and you want those tools. Otherwise enter `n`. If the prompt also mentions web search, `n` disables both for this profile.
   - Paste your [OpenRouter API key](https://openrouter.ai/settings/keys) only at `Provider API key (hidden):`, never in a command.
   - Enter `y` to save the profile on the tablet and use it now.

6. When the wizard prints `openrouter`, type `exit` and press Enter to return to your computer.

### Check the switch

Reopen InkBot and check that the provider label shows **OpenRouter**. Check the model ID if shown, review document access and any Web setting, then try a non-sensitive question in a test notebook to confirm model access.

**To switch back**, [connect over USB](#use-ssh-over-usb) and run `/home/root/inkbot/inkbot.sh start chatgpt` in the **tablet shell** instead of the wizard. Type `exit` and reopen InkBot. This reuses your saved ChatGPT sign-in; a [new sign-in](manual.md#use-your-chatgpt-plan) requires a browser.

## Connect to your own server

`custom` uses **Chat Completions**. Include the server's API prefix (often `/v1`) but **not** `/chat/completions`; InkBot appends that suffix. For example, `https://model.example.org/v1` sends requests to `https://model.example.org/v1/chat/completions`. The server must support system and user messages. Tool calls and image inputs require additional support. If the server rejects tools, configure the profile again and answer **no**. InkBot won't silently resend a failed question without tools.

- **Streaming:** InkBot normally requests Server-Sent Events (`stream: true`) and shows answer text as it arrives. An ordinary JSON completion is also accepted and appears at the end. If the server rejects streaming, select **Disable streaming** in the browser, answer **no** to the CLI wizard's streaming prompt or set `disable_streaming` in the private JSON profile. The older `configure custom` command keeps streaming on. InkBot never silently resends a failed question in another mode.
- **Visible content:** InkBot does not display structured reasoning or tool arguments. Anything the server puts in the public `content` field, including embedded reasoning tags, can appear in the panel, be saved locally and be sent again with later questions. Final replies can display Markdown and math, but follow-ups use the original text. Keep private reasoning out of that field.
- Prefer **HTTPS** with a certificate trusted by the tablet. Set the tablet clock correctly. Use the final address: no redirects, proxy environment variables, URL credentials, query strings or fragments. Keep the path simple, without escapes or `..` segments.
- **HTTP is unencrypted.** An observer on the network path can read or change notebook data, conversation history, responses and any server key. The SSH session used to configure InkBot does **not** protect a separate HTTP connection. Only use HTTP on a trusted, protected route. You must check **Allow unencrypted HTTP** in the browser or type `YES` at the terminal prompt to opt in.
- HTTP requires a numeric loopback, private LAN, IPv6 unique-local or Tailscale-range address. Examples: `http://192.168.1.25:11434/v1`, `http://100.64.0.5:1234/v1`, `http://[::1]:8080/v1`. Loopback means the **tablet**, not your computer. An address in `100.64.0.0/10` alone does not establish a Tailscale connection. HTTP hostnames and public IPs are refused. Don't expose a local model server to the internet.

A custom server need not be local and can log or forward data. As with other live modes, messages can include recent history, ink and available title, page and position. When enabled, document tools can share the logical notebook path and return excerpts on demand. Broader library search and saved-page images need separate permission for that question. Tool rounds can cause multiple billable model requests. Review [what leaves the tablet](manual.md#using-the-panel-and-what-leaves-the-tablet) before using sensitive material.

## Private files and offline validation

Neither QML nor a local chat request supplies keys or server addresses. The bridge reads the selected profile once at startup. The helper's generated mode file contains only the provider flag. The three profile files are separate from Claude's `inkbot.env` and the ChatGPT sign-in directory:

```text
/home/root/.config/inkbot-providers/openai.json
/home/root/.config/inkbot-providers/openrouter.json
/home/root/.config/inkbot-providers/custom.json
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
| `tools` | Optional boolean, defaults to `true`. Set `false` to omit document tools. |
| `base_url` | Required only for `custom`. Do not set for public API profiles. |
| `allow_http` | `custom` only: must be `true` to acknowledge plaintext HTTP. Omit for HTTPS. |
| `disable_streaming` | `custom` only: set `true` for a server that requires non-streaming requests. Default `false`. |

To validate without starting the bridge or contacting a provider, run e.g. `/home/root/inkbot/inkbot -provider custom -check-profile`. Success is silent. The equivalent standalone setup and run flags are `-provider custom -configure` and `-provider custom`.

**Removal:** `stop`, manual uninstall and normal Vellum removal preserve profiles and local chat history. To forget just one API profile, stop the bridge and remove its JSON file. This does **not** delete its chats. Clear them in the panel first or [erase all histories](manual.md#stop-roll-back-or-uninstall) before uninstalling. `vellum purge inkbot` also removes recognized local chats, private profiles, the Claude key and local ChatGPT settings. Deleting a local file doesn't revoke a key or plan grant. Revoke unused API keys with their issuers and use `inkbot.sh logout` for ChatGPT before uninstalling.
