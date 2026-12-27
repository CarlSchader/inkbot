# InkBot for reMarkable

Type or handwrite a question about a notebook, PDF or EPUB. Read the AI’s reply, including Markdown and math, beside the page.

<p align="center">
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/chat.png"><img src="docs/images/chat.png" width="380" alt="InkBot answers a question about a seedling experiment and cites the open garden journal."></a>
  <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/images/ink.png"><img src="docs/images/ink.png" width="380" alt="A hand-drawn growth chart in the Ink pad, ready to send as a follow-up."></a>
</p>
<p align="center"><em>Desktop previews with sample notes and replies. <a href="https://github.com/CarlSchader/inkbot/blob/main/docs/manual.md#optional-paper-pro-page-images">Attach view</a> requires separate setup on supported tablets.</em></p>

**Chat history is on by default** on supported tablets, including demo. InkBot saves recent text, pen prompts and replies locally per document and profile, without encryption. Choose **History → Turn off & delete** to opt out for that chat. Live questions include up to five recent exchanges, even with saving off. [How history works][history]

## Quick install from macOS or Linux

Already signed in with ChatGPT? [Switch to OpenRouter](#switch-from-chatgpt-to-openrouter) without reinstalling.
Eligible standalone 0.6.0 or 0.7.0 installs can [update from the panel][updates].

For a new install, an upgrade from 0.4.0 or 0.5.0, or an unregistered official build, use the steps below. No Vellum or build tools needed. Setup offers XOVI if missing.

1. **Back up first.** Enabling Developer Mode on a Paper Pro, Move or Pure **factory-resets it and erases local data**.
   You need [root SSH](https://remarkable.guide/guide/access/ssh.html) and [stock firmware 3.24–3.30][compatibility].
   If Vellum or Home Manager manages InkBot or XOVI, or you use other mods, [use these instructions instead][alternatives].

2. Connect with a USB data cable and unlock the tablet. In an empty folder on your **computer**, run this command
   or [verify the download first][verify]. For the terminal wizard, append `--cli`.

   ```sh
   curl -qfsSL --proto '=https' --proto-redir '=https' \
     https://github.com/CarlSchader/inkbot/releases/download/v0.7.1/inkbot-setup \
     -o inkbot-setup && bash inkbot-setup
   ```

3. Verify the SSH host key. If asked, enter the [tablet’s SSH password](#find-the-ssh-password) only at the password prompt.
   Save and close documents before approving the plan and UI restarts.
   In your browser, choose **Use offline demo** or [connect][provider] your ChatGPT plan, Claude API, OpenAI API, OpenRouter or a compatible server.
   Approve activation in the terminal, open a document and tap **InkBot**.

## Ask about a page

With a live provider, try “How can I make this a fair test?” Tap **Type** or **Ink**, then **Send**.
Keep writing on the page while the reply streams, or tap **Stop**. Drag the sidebar’s left edge to resize it; double-tap the divider to reset.

**Document access → Saved text** defaults on when available. The model can request excerpts from
the open document. **Search library** and **Saved images** need separate permission for each question.
Switching documents switches chats and discards unsent drafts. [What gets shared?][privacy]

After a reboot, resume your last choice with `bash inkbot-setup --resume` on your **computer** using the matching standalone installer.

## Switch from ChatGPT to OpenRouter

You don’t need to reinstall InkBot or sign out of ChatGPT. Each profile keeps its own [chat history][history].
OpenRouter bills separately from your ChatGPT plan and may route requests to other providers.

Copy any draft, close the InkBot panel and connect the unlocked tablet to your computer with a USB data cable.

**Standalone shortcut:** On your **computer**, run `bash inkbot-setup --login` from the folder with the installer matching your InkBot version.
Choose **OpenRouter** in the browser, finish in the terminal and [check the switch](#check-the-switch). Or use the terminal wizard below.

### Find the SSH password

On the tablet, open **Menu → Settings → Help → Copyright and licenses → GPLv3 Compliance**.
If **Help** isn’t in the sidebar, try **Settings → General → Help → About → Copyrights and licenses → GPLv3 Compliance** ([reMarkable Support](https://support.remarkable.com/articles/Knowledge/Developer-mode)).
Use the unique SSH password shown there, not your reMarkable account password or lock PIN.

### Use SSH over USB

1. On your **computer**, open a terminal and run (no Wi-Fi SSH needed):

   ```sh
   ssh root@10.11.99.1
   ```

2. If asked to connect, verify the tablet’s host key fingerprint before typing `yes`. Stop if the key changed unexpectedly.
   Type the SSH password **only at the password prompt** and press Enter. Nothing appears as you type.

3. The same terminal now runs commands **on the tablet**. Start the wizard:

   ```sh
   /home/root/inkbot/inkbot.sh setup --cli
   ```

4. Enter `4` for **OpenRouter**. If offered, choose `1` to use saved settings (skip to step 6) or `2` to replace them.

5. For new or replacement settings, wait for each prompt:
   - Enter the [OpenRouter model ID](https://openrouter.ai/models) (`vendor/model`). Choose a model with image input for **Ink**.
   - Enable document tools only if the model supports tool calling. Otherwise enter `n`.
   - Paste your [OpenRouter API key](https://openrouter.ai/settings/keys) only at `Provider API key (hidden):`, never in a command.
   - Enter `y` to save the profile on the tablet and use it now.

6. When the wizard prints `openrouter`, type `exit` and press Enter to return to your computer.

### Check the switch

Reopen InkBot and look for **Using OpenRouter**. Try a non-sensitive question in a test notebook to confirm model access.

**To switch back**, [connect over USB](#use-ssh-over-usb) and run `/home/root/inkbot/inkbot.sh start chatgpt` in the **tablet shell** instead of the wizard.
Type `exit` and reopen InkBot. This reuses your saved ChatGPT sign-in; a new sign-in requires a browser.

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
