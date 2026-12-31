# <img src="docs/images/ink-chat.svg" width="32" alt=""> InkBot for reMarkable

Ask about a notebook, PDF or EPUB. Type a question or use the whole screen to sketch it. Read the AI’s reply, including Markdown and math, beside or below the page.

<p align="center">
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/chat.png"><img src="docs/images/chat.png" width="380" alt="InkBot explains how to spot a mountain saddle and cites page 2 of the field notes beside the sketch."></a>
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/ink.png"><img src="docs/images/ink.png" width="380" alt="A full-screen ink draft with an arrow, then a typed follow-up with Ink + showing the sketch is still included."></a>
</p>
<p align="center"><em>Desktop previews with sample notes and replies. The second image combines the expanded pad and a cropped view of the draft. Done returns your sketch to chat without sending it.</em></p>

**History is on by default** on supported tablets, even in demo. InkBot stores chat text, ink, activity times and page references locally, **without encryption**. Turning off saving in **Chats → Settings** deletes **all chats for this document and profile**. Ordinary live questions include available document details (title or path, page and position) and up to five recent exchanges, even with saving off. [How history works][history]

**Before sending in [0.20.0](docs/manual.md#release-notes), tap Sharing.** In eligible live chats, **Saved text, Search library and Saved images default on**. For ordinary questions, the model can request excerpts from other files and images of one saved page, including scans or handwriting, without preview. Turn off **Sharing → Document access → Saved text** to block all three.

**[Web search](docs/manual.md#web-search) is a separate choice.** Under **Sharing → Web: Choose**, tap **Use Exa** or **Keep Web off**. A previous **Off** stays off. Even with a local model, searches can reveal details from chat or notes to Exa. With Web on, OpenRouter requires tool support, which can change routes, prices and availability. Check reply notices before relying on current information. To opt out later, choose **Sharing → Web: On → Turn off**.

## Quick install from macOS or Linux

Already using a standalone release from 0.6.0 through 0.19.0? [Update from the panel][updates] if eligible.
For a new install, an upgrade from 0.4.0 or 0.5.0, or an unregistered official build, use the steps below. No Vellum or build tools needed. Setup offers XOVI if missing.

1. **Back up first.** Enabling Developer Mode on a Paper Pro, Move or Pure **factory-resets it and erases local data**.
   You need [root SSH](https://remarkable.guide/guide/access/ssh.html) and [stock firmware 3.24–3.30][compatibility].
   If Vellum or Home Manager manages InkBot or XOVI, or you use other mods, [use these instructions instead][alternatives].

2. Plug your unlocked reMarkable into your Mac or Linux computer over USB. Choose one option:

   **Install with a coding agent.** Give a local coding agent this prompt:

   ```text
   Help me install InkBot on my reMarkable. Follow the instructions at
   https://github.com/CarlSchader/inkbot, download the official release
   inkbot-setup and SHA256SUMS into an empty folder, and verify its SHA-256.
   Ask me before making changes or restarting the tablet UI, and let me run
   bash inkbot-setup myself for SSH authentication, confirmations and sign-in.
   ```

   Run `bash inkbot-setup` yourself in a private interactive terminal (SSH prompts, `yes` confirmations and provider sign-in require a private TTY and browser).
   Never put passwords, API keys or sign-in links in agent chat.

   **Or install it yourself.** In an empty folder on your **computer**, run this command
   or [verify the download first][verify]. For the terminal wizard, append `--cli`.

   ```sh
   curl -qfsSL --proto '=https' --proto-redir '=https' \
     https://github.com/CarlSchader/inkbot/releases/download/v0.20.0/inkbot-setup \
     -o inkbot-setup && bash inkbot-setup
   ```

3. Verify the SSH host key. If asked, enter the [tablet’s SSH password](docs/providers.md#find-the-ssh-password) only at the SSH password prompt.
   Save and close documents before approving the plan and UI restarts.
   In your browser, choose **Use offline demo** or [connect][provider] your ChatGPT plan, Claude API, OpenAI API, OpenRouter or a compatible server.
   Approve activation in the terminal. Open a document and tap the **InkBot** speech bubble near the upper right.

## Ask about a page

Tap the provider name to check which mode is active, or choose **Connections** on a supported tablet to [switch saved providers or save a new API profile](docs/providers.md#connections-on-the-tablet) without restarting the UI. With a live model, try “How can I spot a saddle?” Use **Type**, **Ink** or both. For more room, tap **Ink → Expand** and turn the tablet left if prompted. **Done** returns to the draft without sending or adding ink to the notebook.

For ordinary chat, tap **Send**. If asked about Web, choose first, then tap **Send** again. Keep drafting while the reply streams, tap **Read** for more space or **Stop** to cancel. Tap **Go →** beside a supported source to jump to its page.

- **Tools → [Save reply as PDF](docs/manual.md#save-a-reply-as-a-standalone-pdf)** previews a completed reply purely in memory and saves it as a brand-new standalone PDF document in your library after explicit **Save new PDF** confirmation, never modifying existing notebooks.
- **Tools → [Search library](docs/manual.md#local-library-search)** runs 100% offline BM25 and quoted `"exact phrase"` search over locally saved documents (zero AI calls) and lets you review excerpts or **Insert excerpt into draft** without auto-sending. Optional **Semantic** search (off by default) uses only a saved Custom server’s `/embeddings` endpoint with automatic offline BM25 fallback.
- **Tools → [Saved drafts](docs/manual.md#offline-draft-queue)** saves typed or ink drafts locally (up to 8 per document and profile) when offline or writing ahead, and loads them back into the composer for explicit **Send** (never auto-sends).
- **Tools → [Study](docs/manual.md#study-mode-quiz-me-and-flashcards)** generates local **Quiz me** Q/A items or **Flashcards** over saved text from the open page, selection or chapter when document tools and **Saved text** are on.
- **Tools → [Review saved content](docs/manual.md#review-saved-content)** (when available): **Preview** reads locally. **Send once** sends your draft with the reviewed text or crop, without earlier messages, automatic location details, Web or document tools. History settings still apply. Sending can cost extra.
- **Tools → [Circle](docs/manual.md#circle-and-ask)** limits ordinary saved reads to a box. To allow one crop without preview, choose **Sharing → Selection access → Crop image**. Use **Tools → Quick actions** for editable prompts. [Attach view](docs/manual.md#optional-paper-pro-page-images) needs separate setup on supported tablets.
- **Menu → Bottom** moves chat below the page. **Menu → Side** puts it back on the right. Drag the divider to resize or double-tap to reset. InkBot remembers each size. **Menu → Launcher** cycles between **Top right (always)** (default), **Top right (hide with toolbar)**, and **In toolbar rail** (square button directly above the bottom three native tools; fails open on horizontal or tight bars).
- **Menu → New chat** starts a separate conversation. Tap **Chats** to browse this profile’s chats by document or page. Other documents’ chats are read-only until you reopen the original. Switching documents discards drafts. [What gets shared?][privacy]

With the installer matching your InkBot version:

- `bash inkbot-setup --login` — change provider or account. New ChatGPT sign-ins require a browser.
- `bash inkbot-setup --resume` — after reboot, restart with your previous choice (or opt in to [guarded startup after reboot](docs/setup.md#optional-startup-after-reboot) on the tablet).

[Switch from ChatGPT to OpenRouter](docs/providers.md#switch-from-chatgpt-to-openrouter) without reinstalling, or [pick and check the running model](docs/providers.md#choose-an-openrouter-model).

[Setup and upgrades][setup] · [Troubleshooting][help] · [Uninstall][remove] · [Desktop preview][preview] · [Roadmap](ROADMAP.md)

[compatibility]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#before-installing-on-a-tablet
[alternatives]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#install-on-the-tablet
[verify]: https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md#verify-the-download
[provider]: https://github.com/CarlSchader/inkbot/blob/main/docs/providers.md
[history]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#local-chat-history
[privacy]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#using-the-panel-and-what-leaves-the-tablet
[updates]: https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md#in-app-updates
[setup]: https://github.com/CarlSchader/inkbot/blob/main/docs/setup.md
[help]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#troubleshooting-and-development
[remove]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#stop-roll-back-or-uninstall
[preview]: https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#try-it-on-a-computer
