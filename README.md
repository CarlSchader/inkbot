# InkBot — AI chat for reMarkable

Chat beside a notebook, PDF or EPUB while you write, pan, zoom or turn pages. Type, draw in the ink pad, or combine both. Choose your [ChatGPT plan](#use-your-chatgpt-plan), [Claude API](#switch-to-live-claude), [OpenAI API, OpenRouter or an OpenAI-compatible server](#use-an-api-profile).

## Quick install from macOS or Linux

**Back up first.** [Developer Mode erases local data on newer tablets](#before-installing-on-a-tablet). You need working root SSH, a supported tablet on firmware 3.24–3.30, and a USB cable. Use this for a standalone setup, **not** over [Vellum, Home Manager or customized XOVI](#install-on-the-tablet).

Connect and unlock the tablet. In a new empty folder on your **computer**, run the v0.5.0 installer below, or [verify it first](https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md#verify-the-download). No Git, compiler or `sudo` required.

```sh
curl -qfsSL --proto '=https' --proto-redir '=https' https://github.com/CarlSchader/inkbot/releases/download/v0.5.0/inkbot-setup -o inkbot-setup && bash inkbot-setup
```

Verify the SSH host key. Review the install plan and **save and close documents** before approving any UI restart. The script checks downloaded files and offers XOVI if missing. Choose **Use offline demo** in the browser to try it without a key. Keep the terminal open for the final activation prompt, then open a notebook and tap **InkBot**.

Keep `inkbot-setup` for later. Run only the command you need:

```sh
bash inkbot-setup --login    # choose or change provider; no tablet UI restart
bash inkbot-setup --resume   # after reboot: reuse the last mode without signing in
bash inkbot-setup --cli      # install with terminal picker; new ChatGPT sign-in uses a browser
```

USB defaults to `root@10.11.99.1`. For another address, add `--host root@tablet.example` to the Bash command. Use `--no-open` to open the private link yourself. See the [setup guide](https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md) for checksums, upgrades, recovery and local builds. If the release assets are unavailable, use the [manual source build](#b-manual-archive), not `installer/setup.sh` directly.

**Saved text is on by default** when [document tools](#ask-about-saved-documents) are available. The model gets your location first, not the entire document. It can then request excerpts from the open document. Searching other documents and sharing saved images need separate permission for each question.

This is an **experimental, unofficial** extension, not an app from reMarkable, OpenAI or Anthropic. It uses [XOVI and qt-resource-rebuilder](https://github.com/asivery/rm-xovi-extensions) to add a Qt Quick panel to the existing document view. A small Go service on the tablet contacts only the selected provider. No companion computer is needed unless you run your own model there. The offline demo has run on a physical Paper Pro with OS 3.28.0.172; this does not guarantee compatibility with other firmware, hardware, or live services. Try the demo first.

## Try it on a computer

See the [simulated desktop preview](ui/preview.png) in the source checkout (not a tablet photo or part of the install archive). Use Go 1.22+, Make and Qt 6 with Qt Quick and the `qml` runner. From the source checkout, with port `47831` free:

```sh
make demo                # terminal 1: offline bridge, no key or live requests
qml ui/Preview.qml       # terminal 2: a simulated notebook
```

Tap **InkBot**, then **Type** or **Ink**, and **Send**. The demo reports what it received; it doesn't generate answers or read saved documents. Tap the exposed sample page to change pages. On supported desktop renderers, **Attach view** tests sending the exposed sample page with one message. Close the preview and stop the bridge with Ctrl+C when finished.

With Nix on your computer, run `nix develop` in each terminal for the locked toolchain and Qt imports. The [Nix guide](https://github.com/CarlSchader/inkbot/blob/main/nix/README.md) also covers `nix flake check`, both ARM builds and `nix build .#bundle` for the manual archive.

## Before installing on a tablet

**Back up your documents off the tablet and verify the backup.** Enabling [Developer Mode](https://remarkable.guide/tech/developer-mode.html) on Paper Pro, Paper Pro Move or Paper Pure **factory-resets the device and erases local data**. Recovery can also erase data. Third-party UI mods can crash the notebook app, interfere with writing or require recovery. If you are not comfortable with that risk, use the desktop preview only.

| Tablet | `uname -m` | Vellum package | Access |
| --- | --- | --- | --- |
| reMarkable 1, reMarkable 2 | `armv7l` | `armv7` | USB SSH |
| Paper Pro, Paper Pro Move, Paper Pure | `aarch64` | `aarch64` | Developer Mode, USB SSH |

- **Target firmware:** `IMG_VERSION` 3.24.x.x through 3.30.x.x **where XOVI and this document hook work**. This is a selector-based allowlist, not a guarantee for every model or build. Avoid betas. Other versions are refused. Check with `grep '^IMG_VERSION=' /etc/os-release` on the tablet.
- Establish [USB SSH access](https://remarkable.guide/guide/access/ssh.html) as `root`. Keep recovery access available even if the screen stops responding. Use the tablet's USB address (usually `10.11.99.1`) and verify its host key.
- InkBot uses [XOVI](https://github.com/asivery/rm-xovi-extensions#to-install-xovi) with **qt-resource-rebuilder 19.x** in `/home/root/xovi`. The standalone installer requires the exact v19-23052026 setup with no additional active mods or offers it for a new installation. Don't configure XOVI to start at boot or edit `xochitl.service`. Keep a way to return to stock.

## Install on the tablet

Already finished [quick install](#quick-install-from-macos-or-linux)? Skip these alternatives. It installs the same standalone app as the manual archive. Choose **one** installation method. Neither Vellum nor the manual archive needs Nix on the tablet. Already using reNix on a Paper Pro or Move? Follow the [Home Manager guide](https://github.com/CarlSchader/inkbot/blob/main/nix/README.md#home-manager-on-a-renix-tablet) instead of the install, start and removal commands below.

[Remove any manual or Vellum installation](#stop-roll-back-or-uninstall) before switching methods. You can keep its API key file; Home Manager uses a separate raw key file.

### Migrating from rm-agent or InkColumn

Uninstall the old app **before** installing InkBot. All three use the same port and document hook. Save and close your work, run `/home/root/xovi/stock`, then follow the row for the app you installed. Use **only one** of the last two columns, depending on how you installed it.

| Old app | Stop the bridge | Vellum removal | Manual removal |
| --- | --- | --- | --- |
| rm-agent | `/home/root/rm-agent/rm-agent.sh stop` | `vellum del rm-agent` | `/home/root/rm-agent/rm-agent.sh uninstall` |
| InkColumn | `/home/root/inkcolumn/inkcolumn.sh stop` | `vellum del inkcolumn` | `/home/root/inkcolumn/inkcolumn.sh uninstall` |

Don't rename directories or overwrite leftover links. InkBot ignores both `rm-agent.env` and `inkcolumn.env` in `/home/root/.config/`. These files alone won't block installation. Use the [live setup](#switch-to-live-claude) to enter a key separately for InkBot. Remove old key files yourself when no longer needed.

### A. Vellum or reManager (locally signed package)

**Not yet in the [Vellum catalog](https://vellum.delivery).** Until it is listed, `vellum add inkbot` and reManager's Discover search are **not** installation options. A Vellum APK here is a Linux package for the tablet, not an Android app.

1. Set up [Vellum](https://github.com/vellum-dev/vellum-cli#installation) over SSH or using [reManager](https://remanager.io). In the tablet shell or reManager Terminal, run `vellum update` and `vellum add xovi qt-resource-rebuilder`. Installing them explicitly helps keep them when removing InkBot. Don't install Vellum's XOVI over a manual XOVI setup.
2. On your computer, follow the [signed build and sideload guide](https://github.com/CarlSchader/inkbot/blob/main/packages/README.md). Use **only** the APK matching your tablet from `dist/armv7/` or `dist/aarch64/`. Transfer it and its verified **public** signing key over USB SSH or reManager's file browser. Never transfer a private key or disable signature verification.
3. Run the guide's tablet install step **once**. It uses `vellum add` on the staged APK and removes the temporary trust key. Vellum installs under `/home/root/.vellum/share/inkbot` and links `/home/root/inkbot` to it. No bridge or mod is activated on install.
4. **Save and close documents.** Run `/home/root/xovi/rebuild_hashtable` interactively if installing/updating XOVI or qt-resource-rebuilder or changing firmware. In reManager use **Rebuild hashtable**. Wait for completion, then [start the demo](#start-the-offline-demo).

reManager uses Vellum's catalog. If InkBot is listed in future, install it via Discover or `vellum add inkbot` instead of sideloading. Use **Terminal** for the explicit demo/live commands; there is no custom InkBot button in reManager.

### B. Manual archive

Install [XOVI with qt-resource-rebuilder](https://github.com/asivery/rm-xovi-extensions#to-install-xovi) first. With work saved and closed, run `/home/root/xovi/rebuild_hashtable` interactively on the tablet, including after updates. Wait for it to finish. On the **computer**, build with Go 1.22+, Zig 0.16.0, Make and `tar` (or use `nix develop`), then transfer over USB:

```sh
make package
scp dist/inkbot.tar.gz root@10.11.99.1:/home/root/
ssh root@10.11.99.1
```

The archive contains a static Go bridge and separate `inkbot-pdf` helper for each tablet architecture, the UI, QMD, service and installer. The helper uses the tablet's own PDFium library; the archive does not include that library. If `scp` reports no SFTP subsystem, use `scp -O` with the same paths. For a local dry run instead of copying anything, run `dist/inkbot-bundle/inkbot.sh stage arm64 /tmp/inkbot-stage` with a **new** destination directory (or use `armv7`).

In the **tablet's SSH shell**, with documents saved and closed:

```sh
cd /home/root
tar -xzf inkbot.tar.gz
./inkbot-bundle/inkbot.sh install
```

The manual installer creates `/home/root/inkbot/` and the firmware-pinned QMD link. It refuses to overwrite an existing installation. Remove the archive and `inkbot-bundle/` once installation succeeds.

## Start the offline demo

If the wizard already started the demo, skip to testing it. To start it manually on a manual or Vellum install, run this on the **tablet**:

```sh
/home/root/inkbot/inkbot.sh start demo
```

Check `curl -fsS http://127.0.0.1:47831/health` (or `wget -qO- http://127.0.0.1:47831/health`). Once it returns `"ok":true` and `"demo":true`, save and close documents, then run `/home/root/xovi/start` or use **Start with mods** in reManager. This restarts the tablet UI.

Starting checks the tablet, OS and XOVI hashtable. On a Vellum install, the first explicit start also pins the QMD to this exact OS build and links it into `/home/root/xovi/exthome/qt-resource-rebuilder/`. The bridge uses a **runtime-only** systemd link in `/run/systemd/system/`. InkBot doesn't enable boot services. The setup script asks before interrupting the UI.

Test on a disposable notebook first. Check the right-edge launcher, Marker and finger input, page turns, orientation, and that strokes inside the ink pad do not also mark the page. Try sending a message with both text and ink. **View unavailable** is expected without the optional setup below. A desktop preview cannot verify tablet pen routing, palm rejection or e-ink refresh.

## Choose a provider

On a standalone installation, run `bash inkbot-setup --login` on your **computer**. Pick an existing connection or explicitly replace its settings. For Vellum or a manual setup outside the installer’s checks, use the [wizard over your own SSH tunnel](https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md#use-the-wizard-without-the-installer) or the individual commands below. Changing the bridge requires a new chat. Save anything you need first.

### Use your ChatGPT plan

Choose **ChatGPT plan** in the wizard. InkBot uses OpenAI's [Sign in with ChatGPT for open-source apps](https://developers.openai.com/siwc/token-sharing-open-source/). This requires an eligible account and an explicit grant to use your plan. It does **not** give InkBot access to your ChatGPT chats or memories. Requests count against your ChatGPT plan allowance and any credits you permit in [Manage usage](https://chatgpt.com/settings/usage). InkBot never falls back to API billing or another provider.

1. The tablet needs Wi-Fi, a correct clock and trusted HTTPS certificates. If you are **not** using the wizard, you can start the dedicated ChatGPT sign-in instead. On **your computer**, run the command below in a new terminal. Use your own tablet SSH address in place of `10.11.99.1` if needed. Do not forward the chat port (47831).

   ```sh
   ssh -T -o ExitOnForwardFailure=yes -o ControlPath=none \
     -L 127.0.0.1:47832:127.0.0.1:47832 root@10.11.99.1 \
     /home/root/inkbot/inkbot.sh login
   ```

2. In the wizard or the private `http://127.0.0.1:47832/connect/...` link **on that same computer**, follow the sign-in prompts. Keep SSH open. The temporary link is single-use and expires in 10 minutes. Choose **Continue with ChatGPT** and sign in only on OpenAI's site. Allow plan usage, check the account, select a model (image input required for handwriting), and choose **Use ChatGPT plan**. Do not paste the sign-in link, browser callback, codes, tokens or passwords into chat or bug reports.
3. After the terminal confirms startup, reopen InkBot and tap **New chat → Clear?** if prompted. Look for **Using ChatGPT plan** before sending. Test with a non-sensitive question in a disposable notebook. A successful reply, not just a sign-in or health check, confirms model access. No need to restart XOVI just to switch providers.

InkBot stores its own authorization only on the tablet, in `/home/root/.config/inkbot-chatgpt/config.json` (mode `0600` in a `0700` directory). Tokens are renewed there. Anyone with root access can read them. The browser sign-in uses a temporary loopback listener, OAuth PKCE and a verified identity token. If forwarding is unavailable, use USB SSH. If plan usage was declined, retry `login`, select the saved registration and request consent again. The app can remember multiple registration labels, but only one account and model are active. Changing accounts or bridge instances requires a new chat; existing history is not automatically sent to the new account.

On the **tablet**:

```sh
/home/root/inkbot/inkbot.sh status          # local authorization status, not an API call
/home/root/inkbot/inkbot.sh start chatgpt   # reuse saved authorization after reboot
```

To disconnect, use `/home/root/inkbot/inkbot.sh logout` **before** uninstalling. This stops a ChatGPT bridge, requests revocation and clears local tokens, retaining registration IDs, profile labels and the host ID for reauthorization. If revocation is not confirmed, disconnect InkBot in ChatGPT settings. `start demo` switches back to offline mode without signing out. No API key, Codex credentials or browser cookies are needed by InkBot.

### Switch to live Claude

You need Wi-Fi, a correct tablet clock, trusted TLS certificates and a funded **Anthropic API** account with access to a vision-capable model. A Claude chat subscription is not an API key. API calls, including images and resent history, may incur charges.

Choose **Claude API** in the wizard and enter the key in the masked field. **Clear any demo conversation first** with **New chat → Clear?**. As an alternative to the wizard, in a private Bash session on the tablet, create a root-only environment file. This replaces any previous InkBot key file. Paste the key only at the hidden prompt; never put it in QML, the archive, a command argument or a shell history entry.

```bash
(
  set -e
  umask 077
  mkdir -p /home/root/.config
  cd /home/root/.config
  IFS= read -rs -p 'Anthropic API key: ' key </dev/tty
  printf '\n'
  test -n "$key"
  tmp=$(mktemp .inkbot.XXXXXX)
  printf 'ANTHROPIC_API_KEY=%s\n' "$key" > "$tmp"
  mv "$tmp" inkbot.env
)
```

Optional: add a line `ANTHROPIC_MODEL=your-model-id` to `/home/root/.config/inkbot.env` before starting live mode. The default is `claude-sonnet-4-6`. Use only these unquoted assignments, no comments, shell commands or other variables. Keep the file owned by root, mode `600`.

Run `/home/root/inkbot/inkbot.sh start live` and verify `/health` now returns `"demo":false`. Re-run `start live` after configuration changes. Switching modes restarts only the bridge; don't restart XOVI just to change modes.

### Use an API profile

Choose **OpenAI API**, **OpenRouter** or **Custom server** in the wizard. Alternatively, use **one row** below in a private, interactive tablet SSH shell on a manual or Vellum installation. The [provider guide](https://github.com/CarlSchader/inkbot/blob/main/docs/providers.md) covers model IDs, private settings, endpoint rules and offline validation. These profiles are separate from the ChatGPT sign-in and Claude key.

| Destination | Configure once | Start with saved settings |
| --- | --- | --- |
| OpenAI API | `/home/root/inkbot/inkbot.sh configure openai` | `/home/root/inkbot/inkbot.sh start openai` |
| OpenRouter | `/home/root/inkbot/inkbot.sh configure openrouter` | `/home/root/inkbot/inkbot.sh start openrouter` |
| Your server | `/home/root/inkbot/inkbot.sh configure custom` | `/home/root/inkbot/inkbot.sh start custom` |

**OpenAI API charges are separate from a ChatGPT plan.** OpenRouter may forward requests to other providers. A custom server uses Chat Completions; enter its API base URL, typically ending in `/v1`, not `/chat/completions`. Prefer HTTPS. Plain HTTP requires explicit consent and can expose messages, documents and keys. Use only a trusted server and route.

Enter secrets only at the hidden prompt. Choose a model with image input for ink and images. If your model or server lacks function calling, answer **no** to document tools. `configure` saves the profile without switching. After `start`, reopen InkBot, start a new chat if prompted and check the provider label. InkBot doesn't automatically retry with another provider or billing mode.

**After a reboot**, unlock the tablet, reconnect over USB, start your chosen mode (`demo`, `chatgpt`, `live` or a profile above), verify `/health`, then run `/home/root/xovi/start` again. The bridge and XOVI intentionally do not auto-start.

## Ask about saved documents

With a live, tool-enabled provider and a local library, tap **Document access** before sending. The settings apply to saved files, not your typed prompt, the ink pad or the separate [Attach view experiment](#optional-paper-pro-page-images).

- **Saved text** starts **on**. The initial request can include the open document's logical library path (for example, `Research/Field notes`), page and visible position. InkBot does not automatically send file contents. The model can ask to search or read bounded excerpts from **this document**, including other pages. Turn this off to block all new file reads. The choice lasts for the panel's lifetime, including new chats. Ordinary title, page and position metadata can still be sent.
- **Search library** allows the model to find other downloaded documents and request their names, logical paths and excerpts **for this question only**. For example: “Find the budget in my project notes.” Search is limited and may miss results. It doesn't perform handwriting recognition or OCR.
- **Saved images** lets the model request images of **one saved page** for scans or handwriting. This can include a PDF image and a separate annotation layer. **There is no preview.** With both permissions on, that page can come from a library match instead of the open document. Choose Search library first: changing its scope clears image permission.

Tap **Done**, then send. The two one-question grants clear on submission, including errors, and on cancellation, closing, page or document changes, a bridge change or a new chat. Recheck them before retrying. **Sources** under a reply identify saved pages or chapters shared by the tools, not a guarantee that the model's answer is correct. Source labels, raw tool results and saved images aren't attached to later questions, but the reply itself can repeat their contents.

Only locally saved material is available. Recent edits may not be saved yet; cloud-only, trashed, protected or unsupported files can be unavailable. For “What does this passage mean?”, InkBot can focus a PDF read on the exposed region when it can map the page. Without reliable geometry, or for an explicitly numbered page, the model can receive a bounded excerpt from the **whole saved page**, not just the visible area. Saved annotations and supported v6 notebook text and ink use page-level reads. EPUBs use a rendered companion PDF when available; otherwise text is organized by **chapter**, not tablet page number.

One question can involve up to **four model requests** and use more plan allowance or API credit. Follow-up requests within that question can repeat earlier inputs, including reviewed page images and excerpts. Limits include three rounds of tool use, six tool calls including at most two searches, 64 KiB of tool text, and up to two images totaling 4 MiB for a single saved page. The assistant cannot edit documents.

### Optional Paper Pro page images

InkBot 0.2.0 and later can use **separately installed** screenshot extensions. It never installs them or attempts a native Qt page grab on a tablet. For a build with no tablet capture support, use the manual archive instructions from the [0.1.1 source checkpoint](https://github.com/CarlSchader/inkbot/tree/8c24c23d568e164bd948a0f18cb680fdf09e28f9).

**Emulator-tested only:** Paper Pro (`Ferrari`), OS **3.27.1.0**, foreground portrait **1404×1872** app and screen coordinates at 1:1 scale. The emulator's framebuffer is larger than its active UI. A device reporting a **1620×2160 UI** does **not** qualify. Neither do other models, versions or rotations. If unavailable, keep using text and ink. Don't force a different crop or downgrade the OS.

Only enable this if you trust the extensions: other local software can also request screenshots through the broker. With documents closed and XOVI stopped, use the [rm-shot v1.2.0 ARM64 release](https://github.com/rmitchellscott/rm-shot/releases/tag/v1.2.0) and the two extensions in `inactive-extensions/` from [XOVI v19-23052026](https://github.com/asivery/rm-xovi-extensions/releases/tag/v19-23052026). Verify the SHA-256s before enabling them. A manual XOVI installation loads these regular files from `/home/root/xovi/extensions.d/`:

| File | SHA-256 |
| --- | --- |
| `rm-shot-aarch64.so` or `rm-shot.so` (not both) | `1526fb4a0582c26801afc2861eeafd651286ef0f23bbdb372700dd025f66f786` |
| `framebuffer-spy.so` | `0a999dffbcb4026b59d6626a15360ef9388747448fdeeb97e4dab155425e3e1e` |
| `xovi-message-broker.so` | `61c0c7b0d4e2c7623147a87c63d6a4aaec868019e67fb0e1bdb1fcb215f6e155` |

Don't overwrite managed files. Symlinks, group/world-writable files and other builds are refused. Start in demo mode, load XOVI, then reopen InkBot. The bridge checks the **loaded** extensions; `"rmShot":true` in `/health` indicates bridge support, not that the current view qualifies.

1. Type or draw a question. Tap **Attach view → Review**. Inspect the image for private information, including pop-ups or toolbars over the exposed page.
2. **Send once** submits that image with your message. **Cancel** keeps the draft without sending. Use **Remove view** to send without a picture. Moving to another page or changing the viewport invalidates the preview. **Retry** captures a fresh view if still selected.

## Using the panel and what leaves the tablet

- **Type** opens the on-screen keyboard. **Ink** opens a separate writing pad with **Undo** and **Clear**. Live pen feedback is designed to reduce redraw delays. Latency on a physical e-ink panel is unverified; don't expect the same response as the native notebook pen. Switch between them to combine a sketch and typed instructions. Ink is sent as an image for the selected model to interpret, not converted to text locally. **Read** hides the input area; scroll the conversation for longer answers.
- **Send** requires text or pen input. ChatGPT mode uses OpenAI's Responses API (`api.openai.com`, `store: false`, streaming); Claude uses `api.anthropic.com`. API profiles use Chat Completions at OpenAI, OpenRouter or the configured server. Requests include up to **five previous question/answer pairs**, including prior ink. Available **document path or title, page number/count and visible location** accompany each question, even without an image. Pages start at 1. Location is the top-left x/y and width/height of the exposed area in document scene units, not screenshot pixels. Internal document and page IDs are used only on the tablet; the provider doesn't receive storage paths or those IDs.
- **Live replies:** supported models show text as it arrives. Scroll back or draft the next question while waiting. **Stop** requests cancellation. It cannot recall data already sent or undo charges. A stopped or failed reply is not added to chat history. If you started another draft, use **Other draft** to switch back. Check permissions again before retrying. **Close** hides the panel without stopping the request. A server that returns a single JSON response shows the whole reply at the end. For a custom server that rejects streaming, select **Disable streaming** in the wizard.
- **Notebook images:** on the optional tablet setup, rm-shot captures only the exposed left rectangle (618×1872). The bridge removes the temporary PNG before showing the 507×1536 preview. The desktop preview instead uses Qt to attach the exposed sample page directly at send time. Neither path resends page images with later turns. The selection resets after success, closing, clearing or switching documents.
- **Temporary files:** the tablet crop uses a private root-only directory on RAM-backed `/run` (tmpfs). An interrupted or late capture can leave a file there until reboot. Empty private directories can also remain. The third-party plugin may report the random filename in its logs and to other broker clients.
- **Chat and drafts live in memory**, not per document. **A new document can inherit the previous chat**, including its text and ink history on the next send. Use **New chat → Clear?** before changing topics or documents. Restarting the UI can lose the conversation. The bridge doesn't save chat, images or keys to logs. Live requests are subject to the selected provider's data policies.
- The bridge listens only on `127.0.0.1:47831`. Other local processes can still submit questions, request document access or spend your plan allowance or API credit. Only install trusted extensions. A device administrator can read local credentials and the running process environment. Don't expose or forward the port. Stop the bridge when not in use.

Limits: 4,096 UTF-8 bytes of user text per turn, 1,024 strokes / 16,384 points per ink pad, a page PNG up to 1,536 pixels per side and 4 MiB, and an 8 MiB total request. One request runs at a time. Replies are plain text, up to 32 KiB. Claude also has a 1,024-token output cap. The ChatGPT plan route does not accept an output-token cap.

## Stop, roll back or uninstall

Save your work first. Run on the tablet:

```sh
/home/root/xovi/stock                     # restore the stock UI; disables all XOVI mods
/home/root/inkbot/inkbot.sh stop          # stop the bridge and remove its runtime link
```

reManager's **Start without mods** is equivalent to `xovi/stock`. Stopping the bridge alone doesn't unload the QMD. **Manual uninstall and normal Vellum removal preserve API profiles and ChatGPT authorization.** Run `/home/root/inkbot/inkbot.sh logout` first to revoke ChatGPT access. Vellum purge also deletes recognized profiles and InkBot's local ChatGPT configuration; it cannot revoke a remote session or API key. To remove InkBot or migrate to the other method:

- **Vellum / reManager:** `vellum del inkbot` removes the package and its generated links, keeping the key. To delete the key too, use `vellum purge inkbot` **instead**. Review dependent package removals first: uninstalling XOVI can affect other mods. The manual uninstaller refuses a Vellum-managed app.
- **Manual:** `/home/root/inkbot/inkbot.sh uninstall` removes app files and the QMD link. It keeps the key. If no longer needed, delete `/home/root/.config/inkbot.env` separately. Removing a local key doesn't revoke it with Anthropic.
- **Collision on install:** Vellum may have unpacked private files even if a conflicting manual install blocked activation. If `vellum info -e inkbot` reports it installed, remove the failed package with `vellum del inkbot`, then remove the manual install and retry. Don't force-overwrite files or symlinks.

For an app upgrade, keep the last working package or archive. Upgrade with a newer signed APK or reinstall a fresh manual bundle. Vellum upgrades stop the bridge and remove the old generated QMD; explicitly start the demo again. **Before firmware updates**, return to stock and remove InkBot. Recheck compatibility, follow Vellum's OS recovery prompts if applicable and rebuild the XOVI hashtable before reinstalling.

## Troubleshooting and development

- **UI won't start:** use `/home/root/xovi/stock` over USB or reboot to return to stock with a standard tethered XOVI installation. Uninstall InkBot before trying XOVI again. Don't repeatedly restart a crashing UI.
- **No InkBot tab:** open a document, not the file browser. Check the QMD link, `IMG_VERSION`, XOVI status and `journalctl -u xochitl -n 100 --no-pager` for Loader or missing-hash errors. Remove conflicting UI mods and rebuild the hashtable per upstream instructions.
- **Can't reach the bridge:** check the exact loopback `/health` URL and `journalctl -u inkbot -n 40 --no-pager`. A successful health check confirms the local mode, not API credentials. For live errors check key permissions, API credits, model access, network, clock and CA certificates. Don't disable TLS verification or publish private logs.
- **ChatGPT:** if port 47832 is busy, close the other login session. Check SSH forwarding and the tablet's internet connection. Do not bypass certificate checks. If the bridge changed, reopen InkBot and clear the old conversation. For authorization or entitlement errors, check [ChatGPT settings](https://chatgpt.com/settings/usage) and reconnect. If you reach a plan limit, wait or manage the limit there.
- **Document access missing or incomplete:** demo mode never reads files. Check `documents` in `/health`, profile tool settings, local download status and model capabilities. Save recent edits and try a precise title, page or chapter. Without compatible PDFium, PDF reads can fail while ordinary chat still works.
- **No page details or pen bleed:** firmware may expose different page properties or route stylus input directly to the notebook. Use typed text or finger input, and return to stock if normal writing is affected.

From the source checkout, `make test` runs Go tests. `make integration` uses Qt 6 `qmltestrunner` and QtTest for offscreen UI and demo bridge tests; stop any existing bridge first. `make armv7` and `make arm64` build individual binaries under `dist/inkbot-bundle/` with `CGO_ENABLED=0`.

InkBot is [MIT licensed](LICENSE). The [QMD](tablet/inkbot.qmd) inserts a single local `Loader` into `DocumentView.qml`'s top-level `FocusScope#root`. It doesn't distribute stock QML. Selector references: [3.24](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.24/createPagesRM2Size.qmd), [3.25–3.29](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.29/stylusButtonEraser.qmd), [3.29 page tracking](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/navHistory.qmd) and [coordinate conversion](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/linkFromSelection.qmd), [3.30.0.120 Paper Pro](https://github.com/itsnymmeria/rmpp-technical-board-tool). Earlier firmware used a different root ID. In addition to synthetic [QMLDiff](https://github.com/asivery/qmldiff) checks, the [optional Paper Pro emulator test](https://github.com/CarlSchader/inkbot/blob/main/tests/rmemu/README.md) exercises InkBot in the firmware’s `xochitl` app with simulated input.
