# <img src="docs/images/ink-chat.svg" width="32" alt=""> InkBot for reMarkable

Type or handwrite a question about a notebook, PDF or EPUB. Read the AI’s reply, including Markdown and math, beside or below the page.

<p align="center">
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/chat.png"><img src="docs/images/chat.png" width="380" alt="InkBot answers a question about a seedling experiment and cites the open garden journal."></a>
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/ink.png"><img src="docs/images/ink.png" width="380" alt="A hand-drawn growth chart in the Ink pad, ready to send as a follow-up."></a>
</p>
<p align="center"><em>Earlier desktop previews with sample notes and replies. <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#optional-paper-pro-page-images">Attach view</a> requires separate setup on supported tablets.</em></p>

**History is on by default** on supported tablets, even in demo. InkBot stores chat text, ink, activity times and page references locally, **without encryption**. Turning off saving in **History → Settings** deletes **all chats for this document and profile**. Live questions include up to five recent exchanges from the active chat, even with saving off. [How history works][history]

**Before sending in [0.12.0](docs/manual.md#release-notes):** In live chats with tools, **Saved text, Search library, Saved images and Web default on** when available. The model can request excerpts from other files and images of one saved page per question, including scans or handwriting, without preview. Turn off **Document access → Saved text** to block all three saved-document options. Even local models can send DuckDuckGo queries based on chat or notes. Choose **Web: On → Turn off** separately. Both choices persist.

With **Web on**, OpenRouter now requires an endpoint that supports tools. That can change availability and price. [Check whether a search actually ran](docs/manual.md#web-search) before relying on current information.

## Quick install from macOS or Linux

Already using a standalone release from 0.6.0 through 0.11.0? [Update from the panel][updates] if eligible.
For a new install, an upgrade from 0.4.0 or 0.5.0, or an unregistered official build, use the steps below. No Vellum or build tools needed. Setup offers XOVI if missing.

1. **Back up first.** Enabling Developer Mode on a Paper Pro, Move or Pure **factory-resets it and erases local data**.
   You need [root SSH](https://remarkable.guide/guide/access/ssh.html) and [stock firmware 3.24–3.30][compatibility].
   If Vellum or Home Manager manages InkBot or XOVI, or you use other mods, [use these instructions instead][alternatives].

2. Connect by USB and unlock the tablet. In an empty folder on your **computer**, run this command
   or [verify the download first][verify]. For the terminal wizard, append `--cli`.

   ```sh
   curl -qfsSL --proto '=https' --proto-redir '=https' \
     https://github.com/CarlSchader/inkbot/releases/download/v0.12.0/inkbot-setup \
     -o inkbot-setup && bash inkbot-setup
   ```

3. Verify the SSH host key. If asked, enter the [tablet’s SSH password](docs/providers.md#find-the-ssh-password) only at the SSH password prompt.
   Save and close documents before approving the plan and UI restarts.
   In your browser, choose **Use offline demo** or [connect][provider] your ChatGPT plan, Claude API, OpenAI API, OpenRouter or a compatible server.
   Approve activation in the terminal. Open a document and tap the **InkBot** speech bubble near the upper right.

## Ask about a page

With a live provider, try “How can I make this a fair test?” Tap **Type** or **Ink**, then **Send**.
Keep writing while the reply streams, or tap **Stop**.

Tap **Bottom** to put chat below the page, or **Side** to put it back on the right. Drag the divider to resize; double-tap it to reset. InkBot remembers both sizes and your choice of dock.

[Circle a passage](docs/manual.md#circle-and-ask) to limit saved reads to the outlined box. **Crop image** needs separate permission each time. **Quick actions** add editable prompts. Tap **Go →** beside a supported source to jump to its page.

**New chat** starts a separate conversation. Tap **History** to browse this profile’s chats by document or page. Other documents’ chats are read-only until you reopen the original. Switching documents discards drafts. [What gets shared?][privacy]

With the installer matching your InkBot version:

- `bash inkbot-setup --login` — change provider or account. New ChatGPT sign-ins require a browser.
- `bash inkbot-setup --resume` — after reboot, restart with your previous choice.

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
