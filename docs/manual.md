# InkBot manual

For the standalone installer, see [Quick install](../README.md#quick-install-from-macos-or-linux) and the [setup guide](setup.md). The commands below cover alternatives and recovery.

- [Release notes](#release-notes) · [Compatibility and safety](#before-installing-on-a-tablet) · [Installation options](#install-on-the-tablet) · [Offline demo](#start-the-offline-demo) · [Panel layout](#open-and-position-the-panel) · [Full-screen ink](#write-a-question-in-full-screen)
- [Providers](#choose-a-provider) · [Local chat history](#local-chat-history) · [Saved documents](#ask-about-saved-documents) · [Review saved content](#review-saved-content) · [Controls and privacy](#using-the-panel-and-what-leaves-the-tablet)
- [In-app updates](setup.md#in-app-updates) · [Stop or uninstall](#stop-roll-back-or-uninstall) · [Troubleshooting and development](#troubleshooting-and-development)

This is an **experimental, unofficial** extension, not an app from reMarkable, OpenAI or Anthropic. It uses [XOVI and qt-resource-rebuilder](https://github.com/asivery/rm-xovi-extensions) to add a Qt Quick panel to the existing document view. A small Go service on the tablet sends chat requests to the selected provider. Eligible standalone installs also [check GitHub for updates](setup.md#in-app-updates). No companion computer is needed unless you run your own model there. InkBot 0.20.0 has not been verified on a physical tablet. Try the demo first.

**Since 0.9.0:** [Saved text, Search library and Saved images](#ask-about-saved-documents) default **on** in eligible live chats. For ordinary questions, the model can request excerpts from other files and images of **one saved page per question**, including scans or handwriting, without preview. Turn off **Sharing → Document access → Saved text** to block all three. **Since 0.14.0,** [Web search](#web-search) is separate and uses Exa only with your approval. Even with a local model, searches can reveal details from chat or notes to Exa. Under **Sharing → Web: Choose**, select **Use Exa** or **Keep Web off**. A previous **Off** stays off. Check both settings before your first live question, including after an upgrade.

**History is on by default** on supported tablets, even in demo. InkBot stores text, ink, replies, activity times and page references locally **without encryption**. Open [Chats](#local-chat-history) to delete a single chat. Turning off saving in **Chats → Settings** deletes **all chats for this document and provider profile**. Ordinary live questions include up to five recent exchanges from the active chat. [Review saved content](#review-saved-content) leaves those exchanges out.

## Release notes

- **[0.20.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.20.0).** Adds opt-in fail-open [in-rail native toolbar launcher placement](#open-and-position-the-panel) (**Menu → Launcher**: **Top right (always)** [default] / **Top right (hide with toolbar)** / **In toolbar rail**): places a square **InkBot** outline button directly above the bottom three native tools inside the vertical left or right toolbar rail without modifying `inkbot.qmd` or displacing native tools, hiding cleanly on collapse, Page Overview or on-screen keyboard, never closing an open chat panel, and automatically failing open to the top-right corner on horizontal/compact/ambiguous layouts. Stored in `/home/root/.config/inkbot-launcher/settings.json` with rollback-safe encoding (corner records remain byte-identical to 0.17.0–0.19.0). Sharing defaults haven’t changed.
- **[0.19.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.19.0).** Adds opt-in [local semantic library search](#local-library-search) (**Tools → Search library → Semantic**, off by default, restricted strictly to a saved Custom server’s `/embeddings` endpoint — never cloud providers — with bounded `0600` vector storage under `/home/root/.config/inkbot-semantic/`, RRF hybrid ranking and automatic offline BM25 fallback), opt-in [guarded startup after reboot](setup.md#optional-startup-after-reboot) (`inkbot.sh autostart enable|disable|status`, off by default, using a separate `inkbot-autostart.service` with a triple dead-man’s switch pinning OS/hashtable/manifest, boot-crash circuit breaker and post-boot health settle + stock rollback), and unprivileged [Paper Pure (`Tatsu`) OS 3.27.1.0 KVM emulator coverage](../tests/device-qa.md#other-firmware-targets). Sharing defaults haven’t changed.
- **[0.18.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.18.0).** Adds [Save a reply as a standalone PDF](#save-a-reply-as-a-standalone-pdf) (**Tools → Save reply as PDF**: offline in-memory preview with zero disk writes, then explicit **Save new PDF** creating a brand-new UUID `.pdf`/`.content`/`.metadata` document without touching existing notebooks) and [Local library search](#local-library-search) (**Tools → Search library**: 100% offline BM25 and quoted `"exact phrase"` search over locally saved documents with **Insert excerpt into draft** and zero AI calls; also upgrades AI `search_documents` ranking when **Sharing → Document access → Search library** is on). Sharing defaults haven’t changed.
- **[0.17.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.17.0).** Adds opt-in fail-open [toolbar-synced launcher visibility](#open-and-position-the-panel) (**Menu → Hide launcher with toolbar**, off by default): hides the top-right **InkBot** icon when the tablet’s native document toolbar collapses and brings it back when the toolbar expands, without ever closing an open chat panel. Stored separately in `/home/root/.config/inkbot-launcher/settings.json` so rollbacks leave panel layout untouched (and included in `vellum purge inkbot`). Sharing defaults haven’t changed.
- **[0.16.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.16.0).** Adds an [offline draft queue](#offline-draft-queue) (**Tools → Saved drafts** and **Save draft** after a failed send: up to 8 typed/ink drafts per document and profile, reloaded into the composer for explicit **Send** — never auto-sends), [multiple named custom server profiles](providers.md#connections-on-the-tablet) with optional timeout (`30`–`600` s), token budget (`256`–`16384`) and a non-sending `/models` **Test connection** probe, and [Study mode](#study-mode-quiz-me-and-flashcards) (**Tools → Study**: **Quiz me** and **Flashcards** over saved text with strict Document access checks). Also documents the reMarkable 1 OS 3.27.1.0 emulator root-cause fix and verification. Sharing defaults haven’t changed.
- **[0.15.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.15.0).** Tap the active **provider name → [Connections](providers.md#connections-on-the-tablet)** on a supported standalone or Vellum tablet install to review and switch between saved providers or **Offline demo**, or create a first Claude, OpenAI, OpenRouter or custom API profile using masked key input — without restarting the notebook interface. Saving a new profile doesn’t switch automatically, canceling keeps the current connection, per-profile histories stay separate, and fresh ChatGPT sign-in still uses the computer wizard. Sharing defaults haven’t changed.
- **[0.14.1](https://github.com/CarlSchader/inkbot/releases/tag/v0.14.1).** Bug-fix release addressing dock-switch and resize stalls, [OpenRouter streaming](providers.md#if-an-openrouter-reply-disappears) edge cases (trailing usage chunks, encrypted reasoning trailers, token-limit and filter notices, mid-stream errors and unexpected stream drops while still discarding unconfirmed replies), and saved notebook crops on vertically scrolled pages in **Circle** and **Review saved content**. Sharing defaults haven’t changed.
- **[0.14.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.14.0).** Use [Tools → Review saved content](#review-saved-content) to inspect text or a crop locally before sending it with one draft. For ordinary chat, [Web search](#web-search) now uses Exa instead of DuckDuckGo. An older **Web: On** doesn’t transfer to Exa. Saved-document defaults haven’t changed. Local LaTeX rendering adds aligned equations, boxed answers, indexed roots, small matrices and cases.
- **[0.13.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.13.0).** [Expand the ink pad](#write-a-question-in-full-screen) to write across the screen. The [new panel](#open-and-position-the-panel) groups permissions under **Sharing**, page actions under **Tools**, and docking, new conversations and updates under **Menu**. Tap **Chats** to browse or recover a chat. The sharing defaults haven’t changed.
  - **OpenRouter:** [An unconfirmed reply](providers.md#if-an-openrouter-reply-disappears) can disappear even if the preview looked complete. InkBot now explains more failure cases, but the cause of [#27](https://github.com/CarlSchader/inkbot/issues/27) is unconfirmed. The failed exchange isn’t saved. Check your draft or **Other draft** before retrying; a new request can cost extra.
- **[0.12.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.12.0).** [Web notices](#web-search) distinguish a skipped search from a failed one. With Web on, OpenRouter now requires tool support, which can change availability and price. When you scroll to older messages, the chat no longer snaps back to the latest reply as you lift your finger or pen. Short pen strokes and very long unbroken text need less redraw or layout work. InkBot asks for LaTeX by default for math and keeps supported formulas readable beside unsupported ones.
  - **Long chats:** This update addresses two problems reproduced on 0.11.0 in the Paper Pro 3.27.1.0 emulator: missing notebook pen strokes above the **Bottom** panel and chat text showing through gaps around the **Side** keyboard after switching from **Read** to **Type**.
- **[0.11.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.11.0).** **New chat** keeps earlier saved conversations. [Browse by document or page](#local-chat-history), continue in the original document, or confirm deletion separately. Read the [history upgrade notes](#upgrading-chat-history) before rolling back.
- **[0.10.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.10.0).** Look for the compact Ink Chat bubble higher on the right. [Move chat below the page](#open-and-position-the-panel) or keep it on the side. InkBot remembers the position and both sizes on this tablet.
- **[0.9.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.9.0).** [Circle and ask](#circle-and-ask) limits saved reads to a box. [Quick actions and sources](#quick-actions-and-sources) add editable prompts and same-document page jumps. [Pick an OpenRouter model](providers.md#choose-an-openrouter-model) by name or ID and check the running model in the panel. Check the current [saved-document settings](#ask-about-saved-documents) and [Web choice](#web-search) when upgrading. See the [roadmap](../ROADMAP.md) for version history and planned work.
- **[0.8.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.8.0).** Fixed disappearing OpenRouter replies when the final usage report repeated the finish signal. InkBot still waits for the end of the stream before committing an answer or running a tool.
- **[0.7.1](https://github.com/CarlSchader/inkbot/releases/tag/v0.7.1).** Fast streams show their first words, and long answers delivered all at once open at the beginning. Send and other controls no longer flash gray between pen strokes. Developers also have a [private emulator recording workflow](../tests/rmemu/record/README.md).

## Try it on a computer

The desktop preview uses a simulated notebook. You need Go 1.22+, Make and Qt 6 with Qt Quick and the `qml` runner. From the root of the source checkout, with port `47831` free:

```sh
make demo                # terminal 1: offline bridge, no key or live requests
qml ui/Preview.qml       # terminal 2: a simulated notebook
```

Tap the InkBot speech bubble near the upper right, then **Type** or **Ink**, and **Send**. The demo reports what it received; it doesn't generate answers or read saved documents. The desktop preview keeps chat in memory only. Tap the exposed sample page to change pages. On supported desktop renderers, **Tools → Attach view** includes the exposed sample page with one message, without a preview. Close the preview and stop the bridge with Ctrl+C when finished.

With Nix on your computer, run `nix develop` in each terminal for the locked toolchain and Qt imports. The [Nix guide](../nix/README.md) also covers `nix flake check`, both ARM builds and `nix build .#bundle` for the manual archive.

## Before installing on a tablet

**Back up your documents off the tablet and verify the backup.** Enabling [Developer Mode](https://remarkable.guide/tech/developer-mode.html) on Paper Pro, Paper Pro Move or Paper Pure **factory-resets the device and erases local data**. Recovery can also erase data. Third-party UI mods can crash the notebook app, interfere with writing or require recovery. If you are not comfortable with that risk, use the desktop preview only.

| Tablet | `uname -m` | Vellum package | Access |
| --- | --- | --- | --- |
| reMarkable 1, reMarkable 2 | `armv7l` | `armv7` | USB SSH |
| Paper Pro, Paper Pro Move, Paper Pure | `aarch64` | `aarch64` | Developer Mode, USB SSH |

- **Target firmware:** `IMG_VERSION` 3.24.x.x through 3.30.x.x **where XOVI and this document hook work**. This is a selector-based allowlist, not a guarantee for every model or build. Avoid betas. Other versions are refused. Check with `grep '^IMG_VERSION=' /etc/os-release` on the tablet.
- **reMarkable 1:** Verified in the OS 3.27.1.0 offline demo emulator (not on a physical tablet); see the [ARMv7 emulator results](../tests/device-qa.md#armv7-emulator-results).
- Establish [USB SSH access](https://remarkable.guide/guide/access/ssh.html) as `root`. Keep recovery access available even if the screen stops responding. Use the tablet's USB address (usually `10.11.99.1`) and verify its host key.
- InkBot uses [XOVI](https://github.com/asivery/rm-xovi-extensions#to-install-xovi) with **qt-resource-rebuilder 19.x** in `/home/root/xovi`. The standalone installer requires the exact v19-23052026 setup with no additional active mods or offers it for a new installation. Don't configure XOVI to start at boot or edit `xochitl.service`. Keep a way to return to stock.

## Install on the tablet

Choose **one** installation method. If you've completed [quick install](../README.md#quick-install-from-macos-or-linux), you already have the standalone app and can skip these alternatives. Neither Vellum nor the manual archive needs Nix on the tablet. Already using reNix on a Paper Pro or Move? Follow the [Home Manager guide](../nix/README.md#home-manager-on-a-renix-tablet) instead of the install, start and removal commands below.

[Remove any manual or Vellum installation](#stop-roll-back-or-uninstall) before switching methods. You can keep its API key file; Home Manager uses a separate raw key file.

### Migrating from rm-agent or InkColumn

Uninstall the old app **before** installing InkBot. All three use the same port and document hook. Save and close your work, run `/home/root/xovi/stock`, then follow the row for the app you installed. Use **only one** of the last two columns, depending on how you installed it.

| Old app | Stop the bridge | Vellum removal | Manual removal |
| --- | --- | --- | --- |
| rm-agent | `/home/root/rm-agent/rm-agent.sh stop` | `vellum del rm-agent` | `/home/root/rm-agent/rm-agent.sh uninstall` |
| InkColumn | `/home/root/inkcolumn/inkcolumn.sh stop` | `vellum del inkcolumn` | `/home/root/inkcolumn/inkcolumn.sh uninstall` |

Don't rename directories or overwrite leftover links. InkBot ignores both `rm-agent.env` and `inkcolumn.env` in `/home/root/.config/`. These files alone won't block installation. Use the [live setup](#switch-to-live-claude) to enter a key separately for InkBot. Remove old key files yourself when no longer needed.

### A. Vellum or reManager (locally signed package)

**Not yet in the [Vellum catalog](https://vellum.delivery).** Check the version pinned in the [package guide](../packages/README.md) before building; it can differ from the standalone release. Until InkBot is listed, `vellum add inkbot` and reManager's Discover search are **not** installation options. A Vellum APK here is a Linux package for the tablet, not an Android app.

1. Set up [Vellum](https://github.com/vellum-dev/vellum-cli#installation) over SSH or using [reManager](https://remanager.io). In the tablet shell or reManager Terminal, run `vellum update` and `vellum add xovi qt-resource-rebuilder`. Installing them explicitly helps keep them when removing InkBot. Don't install Vellum's XOVI over a manual XOVI setup.
2. On your computer, follow the [signed build and sideload guide](../packages/README.md). Use **only** the APK matching your tablet from `dist/armv7/` or `dist/aarch64/`. Transfer it and its verified **public** signing key over USB SSH or reManager's file browser. Never transfer a private key or disable signature verification.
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

The manual installer creates `/home/root/inkbot/` and the firmware-pinned QMD link. It refuses to overwrite an existing installation. Remove the archive and `inkbot-bundle/` once installation succeeds. Installing an archive by hand does **not** enable [in-app updates](setup.md#in-app-updates).

## Start the offline demo

If the wizard already started the demo, skip to testing it. To start it manually on a manual or Vellum install, run this on the **tablet**:

```sh
/home/root/inkbot/inkbot.sh start demo
```

Check `curl -fsS http://127.0.0.1:47831/health` (or `wget -qO- http://127.0.0.1:47831/health`). Once it returns `"ok":true` and `"demo":true`, save and close documents, then run `/home/root/xovi/start` or use **Start with mods** in reManager. This restarts the tablet UI.

Starting checks the tablet, OS and XOVI hashtable. On a Vellum install, the first explicit start also pins the QMD to this exact OS build and links it into `/home/root/xovi/exthome/qt-resource-rebuilder/`. The bridge uses a **runtime-only** systemd link in `/run/systemd/system/`. InkBot doesn't enable boot services. The setup script asks before interrupting the UI.

Test on a disposable notebook first. The tablet demo has its own [local chat history](#local-chat-history); it makes no model requests. Check the launcher, both panel positions, Marker and finger input, page turns, orientation, and that strokes inside the ink pad do not also mark the page. Try sending a message with both text and ink, including a stroke added in [full screen](#write-a-question-in-full-screen). **Tools → View unavailable** is expected without the optional setup below. A desktop preview cannot verify tablet pen routing, palm rejection or e-ink refresh.

## Open and position the panel

Open a notebook, PDF or EPUB. Tap the small black speech bubble with a white pen stroke near the upper right. This **Ink Chat** icon replaces the old text tab. Its accessible name is **InkBot**. It can shift inward to leave room for the toolbar. Three dots replace the stroke while InkBot is busy.

Tap the **provider name** at the top to see the active mode or [OpenRouter model ID](providers.md#choose-an-openrouter-model). **Chats** opens [local conversations](#local-chat-history). **Menu** holds **New chat**, the other dock and [Updates](setup.md#in-app-updates) when available. **Close** hides the panel without stopping a request.

Tap the gray **Sharing** summary to check the document and page, [saved-document permissions](#ask-about-saved-documents), [Web](#web-search) and local saving. It shows what the model *can* request, not what it has received. At the bottom, **Tools** holds **Circle**, **Attach view**, [**Review saved content**](#review-saved-content), [**Study**](#study-mode-quiz-me-and-flashcards), [**Saved drafts**](#offline-draft-queue), [**Save reply as PDF**](#save-a-reply-as-a-standalone-pdf), [**Search library**](#local-library-search) when available, and **Quick actions**. **Tools +** means there’s a selection, attachment or review to check before sending.

- **Move:** Chat starts on the right. Tap **Menu → Bottom** for a full-width panel below the page. Tap **Menu → Side** to return to the right. The button names the destination.
- **Launcher placement:** Tap **Menu → Launcher** to cycle between three modes:
  1. **Top right (always)** *(default)*: keeps the top-right **InkBot** icon always visible.
  2. **Top right (hide with toolbar)**: hides the top-right **InkBot** icon when the tablet’s native document toolbar collapses and restores it on expand.
  3. **In toolbar rail**: places a square **InkBot** outline button directly above the bottom three tools inside the tablet’s vertical toolbar rail (left or right edge), hiding cleanly when the toolbar collapses or when Page Overview or the on-screen keyboard hides the toolbar. InkBot never mutates the native toolbar layout or displaces native tools, and automatically **fails open** to the top-right icon if the toolbar is docked horizontally (top/bottom), if the vertical gap above the bottom tools is too tight (for example, compact or tight landscape layouts), or if a unique native toolbar cannot be detected.
  Collapsing or moving the toolbar never closes an already-open chat panel. Saved separately in `/home/root/.config/inkbot-launcher/settings.json` so rollbacks leave panel layout untouched (and corner modes remain byte-identical to 0.17.0–0.19.0). In-rail placement was verified in the Paper Pro OS 3.27.1.0 emulator; physical hardware verification is still pending.
- **Resize:** With a finger or pen, drag the left divider sideways in Side mode, or drag the top divider up or down in Bottom mode. Lift to apply. Double-tap the divider to reset just that size. InkBot adjusts the panel to fit smaller screens and rotations. When you switch docks or resize, InkBot avoids reformatting the same replies at each intermediate size.
- **More room in Bottom:** When the editor fits beside the conversation, the draft can use spare height above the keyboard. How much depends on the panel’s height, shape and status messages. In **Type**, tap visible draft text to place the cursor. In **Ink**, write only inside the pad. It can grow but keeps its 2:1 shape; the margins and any text preview aren’t writable.
- **Keep your draft:** Moving or resizing keeps typed text and ink in the same document but clears the current selection and **Attach view** choice. Check the new visible area, [circle](#circle-and-ask) again or reselect the attachment before sending. Moving the panel doesn’t submit a question or change permissions.

![The same field notes and draft question with the keyboard beside the page in Side and below the page in Bottom.](images/docks.png)

*Two desktop previews of the same draft. Choose the other dock under Menu. Attach view in Bottom mode is desktop-only.*

The dock, side width and bottom height are saved together on this tablet, including in demo. Saved sizes are relative to the screen and shared across documents and providers. Layout is separate from chat history. If the bridge is too old or the change can’t be saved, the new layout lasts only for this session. Unsent drafts are **not** saved across restarts.

## Write a question in full screen

1. Tap **Ink**. Write with the Marker or a finger inside the pad. **Type** and **Ink** share one draft. A **+** beside the other mode means it has content too.
2. Tap **Expand** for more space. If you see **Turn tablet left**, turn it left to read the wide pad. The same sketch and undo history are available in both sizes. The full-screen pad covers the notebook. Writing here edits your question, not the page.
3. Lift before switching controls or rotating the tablet. **Undo** removes the last stroke. In full screen, **Clear → Clear ink** erases all draft ink, including strokes made in the panel. **Cancel** keeps it. The smaller pad’s **Clear** acts immediately. Neither clears typed text.
4. Tap **Done** to return to chat **without sending**. Check your draft and **Sharing**. If the page or layout changed, check any selection or attachment again. Tap **Send** for ordinary chat or choose [Tools → Review saved content](#review-saved-content) first. A [reviewable page image](#optional-paper-pro-page-images) uses a separate **Review** screen.

Expanding doesn’t grant document access or send anything. **Ctrl+Enter** cannot send from the expanded pad. The pad uses the same [input limits](#using-the-panel-and-what-leaves-the-tablet) in either size. Use a model with image input for handwriting.

## Choose a provider

On a standalone installation, run `bash inkbot-setup --login` on your **computer** using the setup script for the installed version. Pick an existing connection or explicitly replace its settings. For Vellum or a manual setup outside the installer’s checks, use the [wizard over your own SSH tunnel](setup.md#use-the-wizard-without-the-installer) or the individual commands below. Copy any draft you need first. When the bridge changes, reopen InkBot and check the provider. If the header shows **Previous:** or InkBot says the connection changed, choose **Menu → New chat**, then tap **Clear this panel?** when prompted. This discards the stale panel contents and unsent drafts so the new connection can load its own history. It doesn't delete the previous profile's saved chat.

### Use your ChatGPT plan

Choose **ChatGPT plan** in the wizard. InkBot uses OpenAI's [Sign in with ChatGPT for open-source apps](https://developers.openai.com/siwc/token-sharing-open-source/). This requires an eligible account and an explicit grant to use your plan. It does **not** give InkBot access to your ChatGPT chats or memories. Requests count against your ChatGPT plan allowance and any credits you permit in [Manage usage](https://chatgpt.com/settings/usage). InkBot never falls back to API billing or another provider.

1. The tablet needs Wi-Fi, a correct clock and trusted HTTPS certificates. If you are **not** using the wizard, you can start the dedicated ChatGPT sign-in instead. On **your computer**, run the command below in a new terminal. Use your own tablet SSH address in place of `10.11.99.1` if needed. Do not forward the chat port (47831).

   ```sh
   ssh -T -o ExitOnForwardFailure=yes -o ControlPath=none \
     -L 127.0.0.1:47832:127.0.0.1:47832 root@10.11.99.1 \
     /home/root/inkbot/inkbot.sh login
   ```

2. In the wizard or the private `http://127.0.0.1:47832/connect/...` link **on that same computer**, follow the sign-in prompts. Keep SSH open. The temporary link is single-use and expires in 10 minutes. Choose **Continue with ChatGPT** and sign in only on OpenAI's site. Allow plan usage, check the account, select a model (image input required for handwriting), and choose **Use ChatGPT plan**. Do not paste the sign-in link, browser callback, codes, tokens or passwords into chat or bug reports.
3. After the terminal confirms startup, reopen InkBot and [clear the stale panel](#choose-a-provider) if prompted. Look for **ChatGPT plan** in the header before sending. Test with a non-sensitive question in a disposable notebook. A successful reply, not just a sign-in or health check, confirms model access. No need to restart XOVI just to switch providers.

InkBot stores its own authorization only on the tablet, in `/home/root/.config/inkbot-chatgpt/config.json` (mode `0600` in a `0700` directory). Tokens are renewed there. Anyone with root access can read them. The browser sign-in uses a temporary loopback listener, OAuth PKCE and a verified identity token. If forwarding is unavailable, use USB SSH. If plan usage was declined, retry `login`, select the saved registration and request consent again. The app can remember multiple registration labels, but only one account and model are active. Signing in again can start a separate local history, even for the same account. Choose **Use saved** to reuse a valid connection. Signing out does not erase [previous chats](#local-chat-history).

On the **tablet**:

```sh
/home/root/inkbot/inkbot.sh status          # local authorization status, not an API call
/home/root/inkbot/inkbot.sh start chatgpt   # reuse saved authorization after reboot
```

To disconnect, use `/home/root/inkbot/inkbot.sh logout` **before** uninstalling. This stops a ChatGPT bridge, requests revocation and clears local tokens, retaining registration IDs, profile labels and the host ID for reauthorization. If revocation is not confirmed, disconnect InkBot in ChatGPT settings. `start demo` switches back to offline mode without signing out. No API key, Codex credentials or browser cookies are needed by InkBot.

### Switch to live Claude

You need Wi-Fi, a correct tablet clock, trusted TLS certificates and a funded **Anthropic API** account with access to a vision-capable model. A Claude chat subscription is not an API key. API calls, including images and resent history, may incur charges.

Choose **Claude API** in the wizard and enter the key in the masked field. The tablet keeps demo and live chats separate. As an alternative to the wizard, in a private Bash session on the tablet, create a root-only environment file. This replaces any previous InkBot key file. Paste the key only at the hidden prompt; never put it in QML, the archive, a command argument or a shell history entry.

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

Choose **OpenAI API**, **OpenRouter** or **Custom server** in the wizard, or [save a profile manually](providers.md#save-settings-and-start-manually). The [provider guide](providers.md) covers model IDs, key handling, tool settings, endpoint rules and offline validation. **OpenAI API billing is separate from a ChatGPT plan.** OpenRouter may forward requests to other providers. Use only trusted servers and routes; plain HTTP can expose messages, documents and keys.

**OpenRouter:** The [browser and terminal pickers](providers.md#choose-an-openrouter-model) filter a public model list locally and allow manual ID entry. [Switch from ChatGPT over USB](providers.md#switch-from-chatgpt-to-openrouter) without reinstalling. In InkBot, tap **OpenRouter** or the abbreviated model label at the top to see the full ID or alias used by the running bridge. This is not a catalog lookup or a report of which model an alias routed to. Saving a different ID alone doesn’t change a running bridge.

**After a reboot**, unlock the tablet, reconnect over USB, start your chosen mode (`demo`, `chatgpt`, `live` or a profile above), verify `/health`, then run `/home/root/xovi/start` again. By default, the bridge and XOVI intentionally do not auto-start (for opt-in guarded boot startup with a triple dead-man’s switch, see [Optional startup after reboot](setup.md#optional-startup-after-reboot)).

## Local chat history

Choose **Menu → New chat** to start a blank conversation without deleting earlier saved chats. Versions 0.11.0 and 0.12.0 have **New chat** directly in the panel. With saving on, the new chat is stored after its first completed exchange. Before confirming **New chat** or **Continue**, copy any draft or unsaved reply you need. Changing pages keeps the same chat. Switching documents discards drafts and stops waiting for a pending reply; it can’t recall an already sent request.

Tap **Chats** to browse the current profile’s chats, newest first. To go straight to saving preferences, tap **Sharing → Chat history**. Look for the first retained question or **Ink question**, document, last known page and saved date when available. Tap a row to preview it, or use **Next** and **Previous** for more results. **Back** leaves the preview without switching chats.

**Browsing is local:** it doesn’t send a question, call a model or search the web. Even in demo or with Saved text off, History can look up local document names using library metadata, not page contents. Hidden, deleted or unavailable documents may be missing.

- **By document** starts with the open file. Use **Choose document** to look in another one.
- **By page** starts with the current page. Use **Choose page** for another page in this document. A chat appears once on each page where you asked a question, not where the answer arrived. For example, ask in chat A on pages 3 and 5 and in chat B on page 5. Page 3 shows A; page 5 shows A and B. The current page can be matched by its native ID when available. Otherwise, use the number when sent, which may differ after reordering.
- **All chats** combines documents, not profiles. Demo is separate. Changing the account, model, key, endpoint or profile options can start a different history with saving on.

| Goal | On the tablet |
| --- | --- |
| Return to a saved chat | Open its preview and tap **Continue**. A different document’s chats are **read-only**. Open the original document with the same provider profile to continue or delete them. |
| Delete one chat | In its preview, tap **Delete…**. Check the document and question, then **Delete chat** or **Cancel**. Deletion is permanent. It keeps your draft and doesn’t turn off saving. |
| Stop saving | In **Chats → Settings**, choose **Turn off & delete…**, then confirm **Turn off & delete**. This deletes **all chats for the current document and profile**, not just the active one. Other documents and profiles are unaffected. |
| Start saving again | In **Chats → Settings**, choose **Turn on**. Only future completed exchanges are saved. |

**What leaves the tablet:** An ordinary live **Send** includes up to five recent exchanges from the active chat, including earlier ink, even with saving off. [Review saved content](#review-saved-content) excludes earlier messages. Previewing a different chat doesn’t add it to that context. [Document access](#ask-about-saved-documents) and Web are separate controls.

**Storage:** InkBot saves completed questions, pen strokes, original reply text, activity times and page associations. It doesn’t save drafts, failed turns, page images, grants, selections, source labels, web queries or raw tool results. The conversation itself can quote private material. Files in `/home/root/.config/inkbot-history/` are root-only, **not encrypted** and not synced by InkBot. Removing a document, signing out or uninstalling normally does not erase them. [Erase all local history](#stop-roll-back-or-uninstall) before uninstalling if needed.

Each document and profile can keep up to 32 chats sharing 2 MiB. A chat keeps up to 20 recent exchanges; older pairs in the active chat can drop off sooner to fit the byte limit. Up to 1,024 page references per chat remain searchable even after earlier exchanges drop off. Across profiles, the limit is 512 records (including opt-outs) and 64 MiB. InkBot won’t delete a different chat to make room. If you see **Not saved** or a [save error](#troubleshooting-and-development), treat changes as temporary.

### Offline draft queue

When writing without internet access — or whenever you want to park a question for later — save your current typed or ink draft into the local **Saved drafts** queue (from **Tools → Saved drafts** or the **Save draft** option after a failed send).

- **Local and explicit-Send only:** InkBot **never auto-sends** queued drafts when Wi-Fi returns. Loading a queued draft places its text and ink back into the composer so you can check **Sharing** and explicitly tap **Send**.
- **Storage and limits:** Up to **8 queued drafts per document and provider profile** are stored locally without encryption in root-only `0600` files under `/home/root/.config/inkbot-drafts/` (max 1 MiB per document, 16 MiB total). Queued drafts survive sleep, document switches and reboots, and stay strictly isolated by document and provider profile. Page images, selections, review tickets and one-turn grants are not stored in drafts.
- **Cleanup and rollback:** Delete individual drafts from the queue, or clear all drafts for a document. `inkbot history-purge` and `vellum purge inkbot` validate and remove recognized drafts alongside local chats. Older InkBot versions ignore `/home/root/.config/inkbot-drafts/` safely on rollback.

### Upgrading chat history

Back up the private history directory securely before upgrading. Versions 0.11.0 through 0.20.0 use the same multi-chat format. A pre-0.11.0 chat opens as one conversation. Older files didn’t record pages: **Page unknown** means no page was recorded. Any date for an older file is its file date, not a verified message time. Existing opt-outs stay off.

Opening or browsing an older chat doesn’t convert it. Saving a change that retains messages, such as adding a reply or starting a separate chat, can convert that document and profile to the new format. **Rolling back the app doesn’t roll back these files.** A bridge from before 0.11.0 can’t read converted files. Leave them intact and use 0.11.0 or later to reopen, delete or purge them. If an older bridge shows a **Clear chat** prompt, cancel unless you intend to erase that chat.

## Ask about saved documents

**Release each control before changing pages, documents or permissions.** A held tap can take effect after a switch on older versions. Since 0.9.0, changing documents or permissions cancels held taps (including confirmations) and any request still being prepared. It can't recall a request that already left the tablet. Lift your pen and fingers, then check **Sharing** again before sending.

**All three switches default on** for an identified saved document in a live chat with tools and a local library. They let the model request material as needed; they don't upload your library on opening the panel. Review each switch under **Sharing → Document access**. With a [selection](#circle-and-ask), **Selection access** replaces **Document access**. Wait for each change to save, tap **Done** and check the summary. Choices persist on the tablet across chats, providers and restarts.

If a change fails, saved-document access stays off in this panel. Choose **Save all off** to confirm the opt-out before restarting, then re-enable only what you want. **No saved file** means the panel can’t identify the open document and won’t request saved content. Demo and profiles with tools disabled never have saved-document access.

- **Saved text** lets the model request excerpts from the open document, including other pages. The first request can include the logical library path (for example, `Research/Field notes`), page and position. The tools share saved contents only when the model asks. **Turn Saved text off to block all saved-document reads**, including library search and images. The other two choices are remembered and take effect again when you turn Saved text back on.
- **Search library** lets the model find other downloaded documents and request their names, paths and excerpts using ranked BM25 keyword and quoted `"exact phrase"` matching. Turn this off to limit AI model reads to the open file. Search can miss results and doesn’t perform handwriting recognition or OCR. (Turning this off does not affect offline [Local library search](#local-library-search), which stays on the tablet and sends nothing to AI.)
- **Saved images** lets the model request images of **one saved page per question**, such as a scan or handwriting, **without preview**. This can include a PDF image and a separate annotation layer. With Search library on, that page may come from a different document. Turn Saved images off for text-only saved reads.

**Upgrading from 0.8.0 or earlier?** Previously, Search library and Saved images started off and required permission for each question. Don't assume those earlier limits carry over. For text only from the open document, leave Saved text on and turn off **both Search library and Saved images**. For no saved reads, turn off **Saved text**.

Document access does not control chat history, your prompt, ink pad drawings, ordinary title/page/position metadata, [Attach view](#optional-paper-pro-page-images) or [Web search](#web-search). **Sources** identify material shared by the tools, not a guarantee that the answer is correct. Source labels, raw tool results and saved images aren't attached to later questions, but the reply itself can repeat their contents.

Only locally saved material is available. Recent edits may not be saved yet; cloud-only, trashed, protected or unsupported files can be unavailable. For “What does this passage mean?”, InkBot can focus a PDF read on the exposed region when it can map the page. For ordinary questions without **Circle**, unreliable geometry or an explicitly numbered page can allow a bounded excerpt from the **whole saved page**, not just the visible area. Ordinary reads of saved annotations and supported v6 notebook text and ink are page-level too. EPUBs use a rendered companion PDF when available; otherwise text is organized by **chapter**, not tablet page number.

An ordinary question with tools can involve up to **four model requests** and use more plan allowance or API credit. Later tool rounds can repeat inputs from that same question, including page images and excerpts. InkBot doesn’t reattach the raw text or crop from a previous saved-content review. Earlier replies can still quote it. The tools share a budget of three rounds, six calls, six source labels and 64 KiB of result text. This includes up to two saved-document searches and up to two web searches. Ordinary saved-page reads allow up to two images totaling 4 MiB for one page. The assistant cannot edit documents.

### Review saved content

To ask one question without including the rest of the chat, save the document and type or draw your question. In a live chat with document tools and **Sharing → Document access → Saved text** on, choose **Tools → Review saved content**. If a view is attached, choose **Tools + → Remove view** first. The offline demo can’t read saved content.

1. **Choose what to include.** An existing selection limits you to its box. Otherwise choose:
   - **Whole text:** Up to **16 saved pages or linear EPUB chapters** and **32 KiB of UTF-8 text**, including page or chapter labels and separators. Every page or chapter needs readable text. This sends extracted text, not the original file. No OCR, handwriting or separate annotations. If the whole text can’t be read within the limits, choose a smaller area instead.
   - **Visible area:** The exposed part of the current page. Or choose **Draw box**, draw a loop and tap **Review**. The entire rectangle, including its corners, counts. EPUB areas require a rendered PDF.
2. **Optional image:** For an area or box, turn on **Crop image** here to allow one saved crop. It starts off even if **Saved images** or an ordinary [Circle](#circle-and-ask) crop is on. Use an image-capable model. Notebook crops show supported pen strokes only, not typed text. PDF crops exclude separate annotations and can come with extracted text, including text invisible on the page.
3. **Preview** reads locally without calling the model. Check the provider and draft type, then scroll through the entire preview. The heading says **Saved text**, **Crop only** or **Crop + text below**. Saved content can differ from the screen.
4. **Send once** sends your current text and ink with the reviewed content to the selected provider. InkBot adds no earlier messages, document title, path, current page or position metadata. The content itself can still reveal those details. InkBot doesn’t offer Web or document tools for this request. Sending can use plan allowance or API credit, even if the reply fails.

**Cancel or retry:** **Cancel** keeps your draft. A prepared review expires after two minutes. A focus, page, layout or permission change can invalidate it sooner. After a canceled preview or failed request, use **Review** in the footer or **Tools + → Review saved content** to start again. If the bridge is unavailable, reconnect and reopen InkBot first. A fresh **Send once** can cost extra. To return to ordinary chat, choose **Leave review · restore normal sharing**. This sends nothing and remains available if you erase the draft or turn off Saved text. Check **Sharing** before your next send.

**History still applies.** With saving on, InkBot stores the completed question and reply locally without encryption, not the preview as a separate attachment. The reply may quote reviewed material. A later ordinary question can include that exchange, even with saving off. [Manage saved chats](#local-chat-history)

### Study mode (Quiz me and Flashcards)

In a live chat with document tools and **Sharing → Document access → Saved text** on, open **Tools → Study** to generate concise **Quiz me** Q/A items or **Flashcards** grounded in the open saved page, a circled selection or an EPUB chapter.

- **Strict permissions:** Study generation is disabled in demo mode, when profile tools are off, and whenever **Saved text** is turned off. Generation reads **text only** from the authorized page, selection or chapter (no library search, no web search, no page images and no prior chat history are sent to the model).
- **Local deck storage:** Each document and provider profile keeps one bounded deck (up to **12 cards**, front ≤ 512 bytes, back ≤ 1,024 bytes) stored locally without encryption in root-only `0600` files under `/home/root/.config/inkbot-study/`. Use **Show answer**, **Next / Prev** and explicit **Clear deck** inside the Study view. Viewing or clearing an already saved deck works locally even if **Saved text** is later turned off.
- **Cleanup and rollback:** `inkbot history-purge` and `vellum purge inkbot` validate and remove recognized study decks alongside local chats and drafts. Older InkBot versions ignore `/home/root/.config/inkbot-study/` safely on rollback.

### Save a reply as a standalone PDF

When a completed assistant reply is visible and a local document library is available, open **Tools → Save reply as PDF** to turn that reply into a brand-new standalone PDF document in your library.

- **Never edits existing notebooks:** InkBot always creates a brand-new unused document UUID (`.pdf`, `.content` and `.metadata` created exclusively with `O_CREAT|O_EXCL` and `0600` permissions) placed in the current document’s folder or **My files** root. It never writes to, appends to or overwrites an existing `.rm` notebook or document.
- **Preview before saving:** Edit the title and choose whether to **Include question**, then tap **Preview**. Preview renders the multi-page e-ink PDF (3:4 portrait proportions, up to 32 pages and 512 KiB, with safe WinAnsi/ASCII fallbacks for Unicode and math) purely in memory with **zero disk writes** and shows the page count, byte size, destination folder and text preview.
- **Explicit confirmation:** Tap **Save new PDF** to write the previewed file, or **Cancel** to discard the preview without writing anything. Editing the title or question toggle invalidates the preview until you tap **Preview** again. Each preview ticket is single-use, expires after two minutes and is discarded on bridge switch or close.
- **Viewing in My files:** Because `xochitl` caches its library index in memory at startup and does not live-scan new UUIDs written directly to disk, the newly saved PDF appears in **My files** (with a rendered thumbnail and full page view) after restarting `xochitl` (for example `/home/root/xovi/start`, `systemctl restart xochitl` or rebooting the tablet). InkBot’s **Tools → Search library** indexes newly saved PDFs immediately without restarting `xochitl`.
- **100% local:** Saving a reply as a PDF works offline (including in demo mode) and never contacts an AI provider or spends credit.

### Local library search

Open **Tools → Search library** to search your locally saved documents directly on the tablet without calling an AI model.

- **100% offline by default, zero AI calls:** Local keyword search runs strictly on the tablet against locally downloaded documents (`.pdf`, `.epub` and supported typed v6 notebook text; no OCR). It sends nothing over the network, works in offline demo mode and continues to work even if you turn off **Sharing → Document access → Search library** for the AI model.
- **Ranked BM25 and exact phrases:** Results are ranked locally with BM25 scoring (term rarity/IDF, term-frequency saturation and page-length normalization), title boosts, case and accent folding, and query-centered snippets. Wrap words in double quotes (for example, `"reversible cycles"`) to require an exact adjacent phrase. Bounded CPU, page (256 pages) and memory limits keep searches responsive; results note when a large library was only partially scanned.
- **Optional local semantic search (OFF by default):** Tap **Semantic** inside **Search library** to opt in to hybrid semantic + BM25 search using **only a saved Custom server profile** (such as a local Ollama, llama.cpp, vLLM or Tailscale/LAN server with an OpenAI-compatible `/embeddings` endpoint). InkBot **never** sends saved documents to OpenAI, Anthropic, OpenRouter or ChatGPT cloud APIs for semantic indexing, and saving settings never auto-indexes.
  - Choose a saved Custom profile, enter an embedding model ID (for example `nomic-embed-text`), tap **Save settings**, then tap **Build index**. Unchanged document chunks are skipped incrementally by SHA-256 content hash, and the private vector store (`0600` files in `0700` `/home/root/.config/inkbot-semantic/`) is strictly bounded (up to 256 docs, 1,024 chunks and 16 MiB).
  - When enabled and indexed, local **Search library** (and AI `search_documents` when **Sharing → Document access → Search library** is **On**) embeds the query against your chosen Custom server and fuses BM25 + cosine similarity via Reciprocal Rank Fusion (RRF), live-filtering deleted or trashed documents. If the local embedding server is unreachable, InkBot always falls back immediately to 100% offline BM25 keyword search with a quiet notice.
  - Tap **Clear index** at any time to delete the local vector index without altering your saved documents or settings.
- **Review before sending:** Tap any result to inspect its excerpt or **Insert excerpt into draft**. Inserting loads the quoted passage into your draft composer for explicit review — it **never** sends automatically.

### Circle and ask

To ask about a particular passage, equation or diagram, save the page first. Use a live provider with document tools and **Sharing → Document access → Saved text: On**. For ordinary questions the box limits **saved-document reads**, not the prompt, recent chat, page metadata or [Web search](#web-search). To inspect saved content before sending instead, use [Review saved content](#review-saved-content).

1. Tap **Tools → Circle**. Draw with one finger or the Marker on the exposed page, then lift. To stop before drawing, tap **Cancel** in place of **Tools**. Use the area to the left of a side panel or above a bottom panel. Check the outline: **the entire rectangle, including the corners outside your loop, is selected**. The outline is temporary. The page is live again after lift. Test on disposable notes first; stop if the gesture marks the page.
2. Every new selection starts **text only**, regardless of the ordinary Saved images setting. For a scan, diagram or handwriting, use an image-capable model. Tap **Sharing → Selection access → Crop image: Off** to turn it on, then **Done**. Check that **Sharing** says **Box only** and **Crop allowed once**. This allows one image of the box for this question, **without an image preview**. It comes from the saved page, not a screenshot. It doesn't require rm-shot.
3. Type or draw your question, or use [Quick actions](#quick-actions-and-sources). Review the draft and tap **Send**. InkBot checks the saved crop locally before making a model request. Its contents go to the model only if requested by a tool. No other saved pages, library search or attached view are available for that selection.

| Saved material | What the box can include |
| --- | --- |
| PDF or EPUB with a rendered PDF companion | Readable PDF text, or a crop with image permission. No separate annotations or inserted note-only pages. An EPUB without a rendered companion has no reliable page box. |
| Supported v6 notebook | With image permission, only visible saved pen strokes that can be located and clipped to the box. No typed notebook text. Missing paper dimensions, text-anchored strokes or mismatched layouts can prevent a crop. |

A small or off-page gesture, rotation, page turn, pan, zoom, dock change or resize can invalidate a selection. InkBot doesn't silently switch to a whole-page read. Open **Tools +** and choose **Redraw selection** or **Circle** again, including after a failed send. Recheck image permission. **Tools + → Clear selection** keeps the draft. For ordinary Circle questions it restores normal document access, which can include other pages, documents and images. For [reviewed content](#review-saved-content), clearing the box does **not** leave review mode.

![A box around the mountain sketch beside an editable Explain prompt, then a sample reply with a Go button for page 2 of Field notes.](images/circle-and-ask.png)

*Desktop previews with synthetic notes and a sample answer. “Crop allowed once” lets the model request one image of the saved box without preview. It doesn’t mean an image was sent.*

### Quick actions and sources

Tap **Tools → Quick actions** and check the **For…** line to see whether the prompt refers to your selection, draft, sketch, view or document. **Summarize**, **Explain** and **Proofread** add a prompt above your draft. **Translate…** lets you type a language and tap **Add to draft**, or choose **Use English**. Your text and ink stay in place. Edit the prompt before **Send**. Choosing an action never submits a question, grants access or edits the notebook.

Under a fresh reply, tap **Go →** beside a source to request that page in the **open document**. This requires a compatible notebook interface and a verifiable page target. A changed or reordered page may no longer open. Sources from other documents, unpaginated EPUB chapters, web results and page numbers in the model's prose aren't navigation controls. Restored chats have no saved page targets.

### Web search

**Web: Choose** means Web is off until you decide. InkBot 0.14.0 and later use [Exa](https://exa.ai/docs/get-started/exa-mcp) instead of DuckDuckGo. A new install, a missing setting or an older **Web: On** requires a choice. A saved **Off** stays off without a prompt.

- Open **Sharing → Web: Choose** and tap **Use Exa** or **Keep Web off**. The first ordinary **Send** or **Ctrl+Enter** can also open this choice. Choosing doesn’t send the draft. Review it, then tap **Send** again. **Back** leaves the choice unresolved.
- To change your mind, choose **Sharing → Web: On → Turn off** or **Sharing → Web: Off → Use Exa**. A saved choice applies across eligible chats, providers and restarts. If saving fails or another panel changed Web, search stays off in that panel. Use **Save Off instead** (or **Retry saving Off**) to confirm **Off** before restarting, then enable Exa again if wanted.
- The offline demo and profiles without tools don’t use Web. [Review saved content](#review-saved-content) skips Web and the choice prompt for that question, without changing your preference. **Circle** and **Attach view** do not turn Web off.

**What Exa receives:** When the model requests a search, InkBot sends its terms (up to 256 UTF-8 bytes) and any publication date cutoff. Exa sees your network address. InkBot doesn’t attach your provider key, images or chat transcript to the lookup. The terms themselves can reveal private details from chat or notes, even with a local model. InkBot returns short excerpts, titles, URLs and available publication dates to the model. It doesn’t open result links.

**Limits:** No search key is needed. Exa’s keyless service requires direct IPv4 and can limit or deny access. Availability, rate limits and current results aren’t guaranteed; automated tests use synthetic responses, not live news. InkBot allows up to two searches per ordinary question, six seconds per lookup and four results per search. A failed lookup stops further searches for that question. InkBot doesn’t switch search services. Model requests can still use plan allowance or API credit, including after a failed lookup.

**For current information**, check the tablet clock and ask for a web search over a specific period. The model can request a publication cutoff for the past day, week or month (1, 7 or 30 calendar days including the tablet’s current day). It can also skip the filter or skip the search entirely. A publication date can be missing or wrong. Check time-sensitive facts independently.

Check the latest reply and its **Sources**, not just the model’s wording. Scroll up if a long answer hides the notice:

- **Model didn’t use Web:** no InkBot search was requested. **Web query not sent:** a local check or limit stopped the query.
- **Exa rate limit reached** or **Exa access denied:** the search service limited or refused access. **Web search unavailable:** a connection problem, timeout or unusable response prevented a result. These aren’t evidence that nothing matched.
- **No web results:** the search returned no matches. A **Web** source shows `Web · YYYY-MM-DD · title · domain` when a publication date is provided, or `Web · title · domain` if undated. It means the model received a result, not that it read or verified the article. An earlier result can remain listed even if a later lookup failed.

**OpenRouter:** For ordinary questions with Web on, InkBot 0.12.0 and later require an endpoint that supports all requested parameters, including tools. That can mean a different route, a different price or no matching endpoint. InkBot keeps your model ID or alias, doesn’t force a search and won’t retry without tools. If OpenRouter is unavailable for the request, [check the running model and tool support](providers.md#choose-an-openrouter-model) or turn off **Web** and **Saved text** for plain chat. A provider denial is separate from a search failure: check account access, credits and usage limits.

### Optional Paper Pro page images

InkBot 0.2.0 and later can use **separately installed** screenshot extensions. It never installs them or attempts a native Qt page grab on a tablet. For a build with no tablet capture support, use the manual archive instructions from the [0.1.1 source checkpoint](https://github.com/CarlSchader/inkbot/tree/8c24c23d568e164bd948a0f18cb680fdf09e28f9).

**Emulator-tested only:** Paper Pro (`Ferrari`), OS **3.27.1.0**, foreground portrait **1404×1872** app and screen coordinates at 1:1 scale. The emulator's framebuffer is larger than its active UI. A device reporting a **1620×2160 UI** does **not** qualify. Other models, versions, rotations and nonstandard sidebar widths do not qualify. **Attach view is unavailable on the tablet in Bottom mode.** Tap **Menu → Side** to return to the right, then double-tap the left divider to restore the default width. [Circle](#circle-and-ask) works with saved content in either position and doesn’t use rm-shot. If unavailable, keep using text and ink. Don't force a different crop or downgrade the OS.

Only enable this if you trust the extensions: other local software can also request screenshots through the broker. With documents closed and XOVI stopped, use the [rm-shot v1.2.0 ARM64 release](https://github.com/rmitchellscott/rm-shot/releases/tag/v1.2.0) and the two extensions in `inactive-extensions/` from [XOVI v19-23052026](https://github.com/asivery/rm-xovi-extensions/releases/tag/v19-23052026). Verify the SHA-256s before enabling them. A manual XOVI installation loads these regular files from `/home/root/xovi/extensions.d/`:

| File | SHA-256 |
| --- | --- |
| `rm-shot-aarch64.so` or `rm-shot.so` (not both) | `1526fb4a0582c26801afc2861eeafd651286ef0f23bbdb372700dd025f66f786` |
| `framebuffer-spy.so` | `0a999dffbcb4026b59d6626a15360ef9388747448fdeeb97e4dab155425e3e1e` |
| `xovi-message-broker.so` | `61c0c7b0d4e2c7623147a87c63d6a4aaec868019e67fb0e1bdb1fcb215f6e155` |

Don't overwrite managed files. Symlinks, group/world-writable files and other builds are refused. Start in demo mode, load XOVI, then reopen InkBot. The bridge checks the **loaded** extensions; `"rmShot":true` in `/health` indicates bridge support, not that the current view qualifies.

1. Type or draw a question. Choose **Tools → Attach view**, then tap **Review** in place of **Send**. Inspect the image for private information, including pop-ups or toolbars over the exposed page.
2. **Send once** submits that image with your message. Unlike [Review saved content](#review-saved-content), **Attach view** still uses ordinary chat context, location and allowed tools. **Cancel** keeps the draft without sending. Use **Tools + → Remove view** to send without that attachment. Moving to another page or changing the viewport invalidates the preview. **Retry** captures a fresh view if still selected.

## Using the panel and what leaves the tablet

- **[Panel layout](#open-and-position-the-panel):** The dock and two sizes stay on the tablet. They are not sent to the model. Moving or resizing the panel changes the visible page area used for the next question.
- **Type** opens the on-screen keyboard. **Ink** opens a separate writing pad with [**Expand**](#write-a-question-in-full-screen), **Undo** and **Clear**. Live pen feedback is designed to reduce redraw delays. Latency on a physical e-ink panel is unverified; don't expect the same response as the native notebook pen. Switch between them to combine a sketch and typed instructions. Ink is sent as an image for the selected model to interpret, not converted to text locally. **Read** hides the input area but keeps your draft. You can still send it from **Read**. Scroll the conversation for longer answers.
- **Send** requires text or pen input. ChatGPT mode uses OpenAI's Responses API (`api.openai.com`, `store: false`, streaming); Claude uses `api.anthropic.com`. API profiles use Chat Completions at OpenAI, OpenRouter or the configured server. Ordinary requests include up to **five previous question/answer pairs**, including prior ink. Available **document path or title, page number/count and visible location** accompany ordinary questions, even without an image. Pages start at 1. Location is the top-left x/y and width/height of the exposed area (the selected box for Circle) in document scene units, not screenshot pixels. Internal document and page IDs are used only on the tablet; the provider doesn't receive storage paths or those IDs.
- **[Review saved content](#review-saved-content):** **Preview** reads locally. **Send once** includes the draft and reviewed text or crop, not earlier exchanges, automatic location details or tools. This doesn’t change your ordinary settings or stop local history.
- **Live replies:** InkBot shows the first words as they arrive. Some models send many text fragments together near the end. InkBot displays a burst over up to eight screen updates, without delaying the next question or saving partial text. Scrolling away or closing the panel skips any remaining display batches. Scroll up to read earlier text while the reply finishes or the save notice clears. Scroll back to the bottom to follow the reply again. You can also draft the next question while waiting. **Stop** requests cancellation. It cannot recall data already sent or undo charges. A stopped or failed reply is not added to chat history. If you started another draft, use **Other draft** to switch back. Check permissions again before retrying. **Close** hides the panel without stopping the request. A server that returns a single JSON response shows the whole reply at the end. For a custom server that rejects streaming, select **Disable streaming** in the wizard.
- **Formatted replies:** Streaming text stays plain. InkBot formats completed replies locally, including common Markdown headings, emphasis, lists, quotes and code. Links are inactive and embedded images aren’t loaded. History and follow-ups use the original text.
  - **Math:** InkBot asks live models for LaTeX. Use `\(...\)` inline or `\[...\]` for display. Short formulas can sit beside prose or punctuation. A fenced block labeled `math`, `latex` or `tex` can hold one formula. Ordinary code stays literal.
  - InkBot can display fractions, indexed roots, subscripts, superscripts, sums, integrals, boxed answers, aligned equations, small matrices and cases. Unsupported formulas or those too wide for the panel can appear as written. Complex layouts and replies over 8,192 characters can display entirely as plain text.
  <p align="center">
    <img src="images/math.png" width="380" alt="InkBot solves 2x² + x − 6 = 0 with inline coefficients, aligned steps and a box around the solutions 3/2 and −2.">
    <br><em>Cropped desktop preview with a sample question and reply.</em>
  </p>
- **Notebook images:** on the optional tablet setup, rm-shot captures only the exposed left rectangle (618×1872) in Side mode. The bridge removes the temporary PNG before showing the 507×1536 preview. On supported desktop renderers, Qt attaches only the exposed sample page area, left of the panel or above it, directly at send time. Neither path resends page images with later turns. The Attach view choice resets after success, closing, clearing or switching documents.
- **Temporary files:** the tablet crop uses a private root-only directory on RAM-backed `/run` (tmpfs). An interrupted or late capture can leave a file there until reboot. Empty private directories can also remain. The third-party plugin may report the random filename in its logs and to other broker clients.
- **[Saved documents](#ask-about-saved-documents):** In eligible live chats the model can request text, search the saved library and get images of one saved page per question by default. Turn off **Saved text** to block all three. [Circle](#circle-and-ask) limits reads to the selected box and has a separate one-question image switch.
- **[Web search](#web-search)** requires an explicit choice to use Exa. Turning off Saved text doesn’t turn off Web. Turning off Web doesn’t prevent ordinary requests to your selected provider or disable its own features.
- **[Local chat history](#local-chat-history)** is on by default where supported. Drafts live only in memory. Deleting a local conversation can't recall requests or remove a provider's copies. The bridge doesn't log chat, images or keys. Live requests are subject to the selected provider's data policies.
- **[Local semantic search](#local-library-search)** is **off by default**. When opted in, document text and search queries are sent only to the saved Custom server you selected (`/embeddings`), never to cloud providers, and the resulting vectors stay in private `0600` storage under `/home/root/.config/inkbot-semantic/`. If that custom server is offline, searches fall back to 100% local keyword ranking.
- **Release checks** are separate from chat. On eligible standalone installs, opening the panel in a live mode can contact GitHub once per 24 hours. Turn off **Daily checks** under [Menu → Updates](setup.md#in-app-updates) to check only on request. The offline demo never checks automatically.
- The bridge listens only on `127.0.0.1:47831`. Other local processes can still access chat history, submit questions, request document access or spend your plan allowance or API credit. Only install trusted extensions. A device administrator can read local credentials and the running process environment. Don't expose or forward the port. Stop the bridge when not in use.

Limits: 4,096 UTF-8 bytes of user text per turn, 1,024 strokes / 16,384 points per ink pad, a page PNG up to 1,536 pixels per side and 4 MiB, and an 8 MiB total request. One request runs at a time. Reply text is limited to 32 KiB. Claude also has a 1,024-token output cap. The ChatGPT plan route does not accept an output-token cap.

## Stop, roll back or uninstall

Save your work first. Run on the tablet:

```sh
/home/root/xovi/stock                     # restore the stock UI; disables all XOVI mods
/home/root/inkbot/inkbot.sh stop          # stop the bridge and remove its runtime link
```

reManager's **Start without mods** is equivalent to `xovi/stock`. Stopping the bridge alone doesn't unload the QMD. **Manual uninstall and normal Vellum removal preserve chat history, API profiles and ChatGPT authorization.** Run `/home/root/inkbot/inkbot.sh logout` before uninstalling to revoke ChatGPT access.

**Optional: erase all local chats, queued drafts, study decks and local semantic search data.** On a standalone, manual or Vellum tablet installation, after stopping InkBot and **before uninstalling**, run this in the tablet SSH shell only if you intend to erase **chat history, queued drafts, study decks and local semantic search settings/index for all documents and profiles**, including old accounts and demo:

```sh
HOME=/home/root /home/root/inkbot/inkbot history-purge
```

This also removes History opt-outs, so saving defaults to on next time. It doesn't revoke credentials or delete notebooks. If the command fails, don't assume everything was erased. Check `/home/root/.config/inkbot-{history,drafts,study,semantic}` for [interrupted saves](#troubleshooting-and-development) before retrying.

To remove InkBot or migrate to the other method:

- **Vellum / reManager:** `vellum del inkbot` removes the package, its generated links and any opt-in autostart unit, keeping the key and local data. Use `vellum purge inkbot` **instead** to also remove recognized local chats, queued drafts, study decks, local semantic search data, autostart state, saved profiles, custom presets, the key and ChatGPT settings. Purge also removes recognized layout, launcher, Web and Document access preferences. After reinstalling, missing document permissions default on. A missing Web preference requires a new choice. Check any warning about files left behind. Purge cannot revoke remote access. Review dependent package removals first: uninstalling XOVI can affect other mods. The manual uninstaller refuses a Vellum-managed app.
- **Manual:** `/home/root/inkbot/inkbot.sh uninstall` removes app files, the QMD link and any opt-in autostart unit/state. It keeps the key and local semantic search data. If no longer needed, delete `/home/root/.config/inkbot.env` separately. Removing a local key doesn't revoke it with Anthropic.
- **Collision on install:** Vellum may have unpacked private files even if a conflicting manual install blocked activation. If `vellum info -e inkbot` reports it installed, remove the failed package with `vellum del inkbot`, then remove the manual install and retry. Don't force-overwrite files or symlinks.

Before [rolling back to 0.13.0](setup.md#upgrades-cancellation-and-recovery), save **Web: Off** in 0.20.0. The older version can use DuckDuckGo if no preference is saved, and can’t edit or purge a saved Exa preference.

For app upgrades, keep the last working package or archive. Use [Updates](setup.md#in-app-updates) on an eligible standalone install, a newer signed APK for Vellum, or reinstall a fresh manual bundle for a custom build. Vellum upgrades stop the bridge and remove the old generated QMD; explicitly start the demo again. **Before firmware updates**, return to stock and remove InkBot. Recheck compatibility, follow Vellum's OS recovery prompts if applicable and rebuild the XOVI hashtable before reinstalling.

## Troubleshooting and development

- **Optional startup after reboot (guarded autostart):** InkBot stays **off at boot by default** so a tablet reboot normally restores stock `xochitl`. If you explicitly want InkBot to resume after reboot, see [Optional startup after reboot](setup.md#optional-startup-after-reboot). If autostart ever auto-disarms after an OS update, app upgrade, crash or failed health check, run `/home/root/inkbot/inkbot.sh autostart status` over SSH to see the `disarmed_reason`.
- **UI won't start:** use `/home/root/xovi/stock` over USB or reboot to return to stock with a standard tethered XOVI installation. Uninstall InkBot before trying XOVI again. Don't repeatedly restart a crashing UI.
- **No InkBot bubble:** open a document, not the file browser. Look near the upper right, just inside any right-hand toolbar — or directly above the bottom three tools in the vertical toolbar rail if **Menu → Launcher** is set to **In toolbar rail**. If **Menu → Launcher** is set to **Top right (hide with toolbar)** or **In toolbar rail**, expand the tablet’s native toolbar to reveal the icon. Check the QMD link, `IMG_VERSION`, XOVI status and `journalctl -u xochitl -n 100 --no-pager` for Loader or missing-hash errors. Remove conflicting UI mods and rebuild the hashtable per upstream instructions.
- **Can't reach the bridge:** check the exact loopback `/health` URL and `journalctl -u inkbot -n 40 --no-pager`. A successful health check confirms the local mode, not API credentials. For live errors check key permissions, API credits, model access, network, clock and CA certificates. Don't disable TLS verification or publish private logs.
- **ChatGPT:** if port 47832 is busy, close the other login session. Check SSH forwarding and the tablet's internet connection. Do not bypass certificate checks. If the bridge changed, reopen InkBot and [check the new connection](#choose-a-provider). For authorization or entitlement errors, check [ChatGPT settings](https://chatgpt.com/settings/usage) and reconnect. If you reach a plan limit, wait or manage the limit there. **Menu → Manage usage** shows the address; open it in your browser.
- **Chats !** or **History ! · in memory**: Copy unsaved replies and drafts first. Tap **Chats !** for recovery options, even if Web and document tools are unavailable. Check free space, the bridge and permissions. **Retry save** retries the local save, not the model request. If you’re unsure what was saved, choose **Reload saved chat → Reload chat** when offered. This replaces unsaved replies. **Clear panel only** discards on-screen messages and drafts; it doesn’t delete saved chats or start a new saved one.
- **History limit reached:** The change wasn’t saved. After copying anything unsaved, tap **Back**, then **Menu → New chat** and confirm to start separately. **Cancel** keeps the pending retry. If a new chat won’t fit, **Saved chats** lets you delete an unneeded conversation from this document and profile. That can free storage, but it won’t reset another chat’s page limit. Check the result before leaving the panel.
- **Interrupted saves or a refused purge:** If the warning persists, stop InkBot and inspect `/home/root/.config/inkbot-history/` privately, including hidden files. An interrupted write can leave a `.pending-…` file containing chat data. InkBot doesn't replay it as a conversation. Remove only leftovers you can positively identify; don't follow links, delete unfamiliar files or wipe the directory. Retry the purge only if you still want to erase all chats.
- **Layout not restored:** Check free space and permissions on `/home/root/.config/inkbot-layout/settings.json`. The file holds only dock and size preferences. A missing or invalid layout falls back to the right side. Ordinary upgrades and removal keep the layout; `history-purge` doesn’t reset it.
- **Document access and Web:** Saved preferences live in `/home/root/.config/inkbot-access/settings.json` and `/home/root/.config/inkbot-web/settings.json`. Ordinary upgrades, removal and `history-purge` retain them. Missing document permissions default on. A missing Web setting means **Web: Choose**, not consent. If a change fails, check free space and permissions. Don’t delete files to reset them. See [Web search](#web-search) for recovery. If InkBot can’t verify the current document, save and reopen it or turn off Saved text.
- **Document access missing or incomplete:** demo mode never reads saved page contents. History can still look up document names locally. Check `documents` in `/health`, profile tool settings, local download status and model capabilities. Save recent edits and try a precise title, page or chapter. Without compatible PDFium, PDF reads can fail while ordinary chat still works.
- **No page details or pen bleed:** firmware may expose different page properties or route stylus input directly to the notebook. Use typed text or finger input, and return to stock if normal writing is affected.

From the source checkout, `make test` runs Go tests. `make integration` uses Qt 6 `qmltestrunner` and QtTest for offscreen UI and demo bridge tests; stop any existing bridge first. `make armv7` and `make arm64` build individual binaries under `dist/inkbot-bundle/` with `CGO_ENABLED=0`.

InkBot is [MIT licensed](../LICENSE). The [QMD](../tablet/inkbot.qmd) inserts a single local `Loader` into `DocumentView.qml`'s top-level `FocusScope#root`. It doesn't distribute stock QML. Selector references: [3.24](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.24/createPagesRM2Size.qmd), [3.25–3.29](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.29/stylusButtonEraser.qmd), [3.29 page tracking](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/navHistory.qmd) and [coordinate conversion](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/linkFromSelection.qmd), [3.30.0.120 Paper Pro](https://github.com/itsnymmeria/rmpp-technical-board-tool). Earlier firmware used a different root ID. Desktop tests use the offline demo and synthetic responses for Claude API, ChatGPT plan, OpenAI API, OpenRouter and custom servers. In addition to synthetic [QMLDiff](https://github.com/asivery/qmldiff) checks, the [release emulator test](../tests/rmemu/README.md#release-gate) exercises the offline demo in Paper Pro 3.27.1.0’s `xochitl` app with simulated input. Every release must show that the text and scrollbar stay away from the end after a drag toward older messages settles, not just while touching the screen. These checks don’t establish physical pen latency, e-ink refresh, compatibility on other tablets or live provider behavior.
