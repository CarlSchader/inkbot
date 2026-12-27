# Choose an InkBot provider

For a manual or Vellum installation, [get the offline demo working](../README.md#start-the-offline-demo) first. Run the commands below in a **private, interactive SSH shell on the tablet**. Close the chat and save anything you need before switching.

| Mode | Destination and account | Setup |
| --- | --- | --- |
| `demo` | Offline; no model calls | `inkbot.sh start demo` |
| `chatgpt` | OpenAI, using an eligible ChatGPT plan | [Sign in through InkBot](../README.md#use-your-chatgpt-plan), then `start chatgpt` to reconnect |
| `live` | Anthropic Claude API | [Set up the Claude key](../README.md#switch-to-live-claude), then `start live` |
| `openai` | OpenAI API at `https://api.openai.com/v1` | `configure openai`, then `start openai` |
| `openrouter` | OpenRouter at `https://openrouter.ai/api/v1` | `configure openrouter`, then `start openrouter` |
| `custom` | An OpenAI-compatible server you explicitly trust | `configure custom`, then `start custom` |

**OpenAI API billing is separate from your ChatGPT plan.** OpenRouter can route data to other model providers. Check the service's costs, routing, retention and privacy settings. InkBot uses just one mode at a time; it never substitutes another provider, key or plan authorization.

## Save settings and start

For example, to use OpenAI API billing:

```sh
cd /home/root/inkbot
./inkbot.sh configure openai
./inkbot.sh start openai
```

For OpenRouter or your own server, replace `openai` in **both** commands with `openrouter` or `custom`.

1. Enter a model ID available to that account or server. OpenRouter typically uses `vendor/model`. Choose a model with image input for handwriting and page images.
2. Answer **yes** for document tools if the model and endpoint support function calling. Answer **no** for plain chat or to disable saved-document access for this profile. This doesn't turn off ordinary page details, the ink pad or attachments you send yourself.
3. For `custom`, enter the [API base URL](#connect-to-your-own-server) and review any HTTP warning.
4. Paste the **selected provider's own API key only at the hidden prompt**. Wait for that prompt; don't paste multiple answers at once. For `custom`, press Enter for no authentication or use a dedicated key issued by that server. Never enter a ChatGPT token or a key for a different server. Don't put keys in URLs, command arguments, chat, shell history or bug reports.

`configure` replaces just that saved profile. It makes no network request and **does not change the running bridge**. Ctrl+C cancels. `start` checks the local settings before switching, but only a successful reply confirms network access, credentials and model support. After switching, reopen InkBot, start a new chat if prompted, check the provider label and test with non-sensitive text. No XOVI restart is needed just to change providers.

Run `start` again after edits or a reboot; you don't need to re-enter the key. `start demo` switches back to offline mode. If a check fails, the previous mode may still be running. Use `/home/root/inkbot/inkbot.sh stop` to stop it.

## Connect to your own server

`custom` uses non-streaming **Chat Completions**. Include the server's API prefix (often `/v1`) but **not** `/chat/completions`; InkBot appends that suffix. For example, `https://model.example.org/v1` sends requests to `https://model.example.org/v1/chat/completions`. The server must support system and user messages. Tool calls and image inputs require additional support. If the server rejects tools, configure the profile again and answer **no**. InkBot won't silently resend a failed question without tools.

- Prefer **HTTPS** with a certificate trusted by the tablet. Set the tablet clock correctly. Use the final address: no redirects, proxy environment variables, URL credentials, query strings or fragments. Keep the path simple, without escapes or `..` segments.
- **HTTP is unencrypted.** An observer on the network path can read or change notebook data, conversation history, responses and any server key. The SSH session used to configure InkBot does **not** protect a separate HTTP connection. Only use HTTP on a trusted, protected route. You must type `YES` to opt in.
- HTTP requires a numeric loopback, private LAN, IPv6 unique-local or Tailscale-range address. Examples: `http://192.168.1.25:11434/v1`, `http://100.64.0.5:1234/v1`, `http://[::1]:8080/v1`. Loopback means the **tablet**, not your computer. An address in `100.64.0.0/10` alone does not establish a Tailscale connection. HTTP hostnames and public IPs are refused. Don't expose a local model server to the internet.

A custom server need not be local and can log or forward data. As with other live modes, messages can include recent history, ink and available title, page and position. When enabled, document tools can share the logical notebook path and return excerpts on demand. Broader library search and saved-page images need separate permission for that question. Tool rounds can cause multiple billable model requests. Review [what leaves the tablet](../README.md#using-the-panel-and-what-leaves-the-tablet) before using sensitive material.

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

To validate without starting the bridge or contacting a provider, run e.g. `/home/root/inkbot/inkbot -provider custom -check-profile`. Success is silent. The equivalent standalone setup and run flags are `-provider custom -configure` and `-provider custom`.

**Removal:** `stop`, manual uninstall and normal Vellum removal preserve profiles. To forget just one, stop the bridge and remove that profile's JSON file. `vellum purge inkbot` also removes recognized private profiles, the Claude key and local ChatGPT settings. Deleting a local file doesn't revoke a key or plan grant. Revoke unused API keys with their issuers and use `inkbot.sh logout` for ChatGPT before uninstalling.
