# Standalone InkBot setup

[Quick install](../README.md#quick-install-from-macos-or-linux) runs on your **Mac or Linux computer**, not the tablet. It installs a standalone copy of InkBot or reuses a matching one. Nothing starts automatically at boot.

**Upgrading from 0.6.0 through 0.19.0?** Eligible standalone installs can [update from the InkBot panel](#in-app-updates). Saved chats and opt-outs stay on the tablet, but in-memory chats and drafts won't transfer. [Back up before upgrading](manual.md#upgrading-chat-history): versions before 0.11.0 can’t read multi-chat files.

**Before an ordinary live question in 0.20.0, tap Sharing to check these settings, even with a saved provider:**

- [Document access](manual.md#ask-about-saved-documents): **Saved text, Search library and Saved images** start on when supported. The model can request excerpts from other files and images of **one saved page per question**, including scans or handwriting, without preview. Turn off **Sharing → Document access → Saved text** to block all three. Since 0.9.0, Search library and Saved images do not require approval on each question.
- [Web search](manual.md#web-search) uses Exa instead of DuckDuckGo. A saved **Off** stays off. On a new install or after upgrading with Web on, choose **Sharing → Web: Choose → Use Exa** or **Keep Web off**. If asked on **Send**, choose, then tap **Send** again. Even with a local model, Exa can receive search terms based on chat or notes, any date filter and your IP address. Keyless access requires direct IPv4 and can be limited or denied. Web and Document access choices persist across chats, providers and restarts. With Web on, [OpenRouter requires tool support](providers.md#web-search-and-document-access), which can change the route and price or leave no compatible endpoint.
- [Chat history](manual.md#local-chat-history): Supported tablets save recent text, pen prompts, replies, activity times and page references locally by default, even in demo. InkBot does not encrypt these files. **Menu → New chat** starts a separate conversation. Turning off saving in **Chats → Settings** or **Sharing → Chat history** deletes **all chats for this document and profile**. Ordinary live questions include up to five recent exchanges from the active chat, even with saving off.

When document tools are available, [Tools → Review saved content](manual.md#review-saved-content) offers a local **Preview**. **Send once** omits earlier exchanges, automatic location details, Web and document tools. Sending can cost extra, and your history setting still applies.

## Before you begin

- [Back up your tablet and check compatibility](manual.md#before-installing-on-a-tablet). Developer Mode on Paper Pro, Move and Pure **factory-resets the tablet**. The installer doesn't enable it. Use firmware 3.24–3.30 only where the document hook works. Keep USB SSH recovery access.
- Use a private interactive terminal with Bash 3.2+, OpenSSH, `curl`, and `sha256sum` or `shasum`. Connect by USB and unlock the tablet. The default destination is `root@10.11.99.1`. For a different address, add `--host root@tablet.example` to **each** invocation. Use a real DNS name or IPv4 address, not an SSH alias.
- The script uses OpenSSH's normal host-key checks, default keys, local agent or password prompt, but ignores SSH config files and doesn't forward the agent. Verify the tablet's fingerprint before accepting a new host key. Stop on an unexplained change. Don't put passwords or keys in a command.
- Use a fresh setup or an **unmodified standalone** installation. The installer can offer the official [XOVI v19-23052026](https://github.com/asivery/rm-xovi-extensions/releases/tag/v19-23052026) when absent. An existing installation needs that exact layout, a current hashtable, and **only qt-resource-rebuilder** enabled. For extra mods (including rm-shot), custom builds, Vellum or Home Manager, use your [original installation method](manual.md#install-on-the-tablet). Don't remove someone else's files to bypass a check.

## Verify the download

These instructions target **v0.20.0**. For an older download, use its matching checksums and guide, for example [v0.19.0](https://github.com/CarlSchader/inkbot/blob/v0.19.0/docs/setup.md#verify-the-download). To check the script **before** running it, use a new empty directory instead of the quick-install command:

```sh
base=https://github.com/CarlSchader/inkbot/releases/download/v0.20.0
curl -qfsSL --proto '=https' --proto-redir '=https' "$base/inkbot-setup" -o inkbot-setup &&
curl -qfsSL --proto '=https' --proto-redir '=https' "$base/SHA256SUMS" -o SHA256SUMS &&
grep -E '^[0-9a-f]{64}  inkbot-setup$' SHA256SUMS |
  (if command -v sha256sum >/dev/null; then sha256sum -c -; else shasum -a 256 -c -; fi)
```

Expect `inkbot-setup: OK`. Stop on any error. A checksum from the same release checks integrity, not authorship; compare with an independently trusted digest if available. Inspect the script before trusting it with root SSH access. It embeds the expected SHA-256 of the **versioned** app archive and the official XOVI downloads. It checks downloads and transferred files before use. Don't pipe a download into Bash.

```sh
bash inkbot-setup
```

## What happens

A first install asks for `yes` twice: once for the full installation plan, once to activate the panel. Read both prompts. An already active, matching install goes straight to the provider picker.

1. **Check and approve.** The script verifies tablet, OS, app, XOVI and UI state. It shows the proposed changes before installation. If installation or upgrade is required, review the plan, save and close all documents, then type `yes` only if ready. A current install skips the app download.
2. **Allow time for restarts.** With missing XOVI, the hashtable rebuild temporarily stops the notebook UI, then returns it to stock. An app change with XOVI already active also returns the UI to stock. Keep the cable and terminal connected for several minutes and unlock the tablet if prompted. A later, separately approved activation can cause a **second** interruption.
3. **Choose a provider.** The temporary setup page opens on the same computer through an SSH tunnel bound to `127.0.0.1:47832`. The private invitation is single-use; finish within ten minutes. Keep it, browser callbacks and terminal output private. Never forward chat port `47831`. If the browser doesn't open, cancel the wizard and rerun with `--no-open` to open the link yourself.
4. **Try offline demo first.** Or select a [provider](providers.md), then explicitly reuse its saved settings or supply new ones. ChatGPT sign-in takes place on OpenAI's site, not in a local password field. OpenAI API usage is separate from a ChatGPT plan. Check for unwanted browser autofill and decline to save keys in the browser. The browser confirms your **selection**, not that the bridge is running.
5. **Finish in the terminal.** The script checks the selected bridge. A successful health check does not validate live account access. If the UI is stock, save and close documents and approve starting XOVI when ready. Open a notebook, tap the [InkBot speech bubble](manual.md#open-and-position-the-panel) near the upper right, and check the provider name. If a previous bridge is still shown, [reconnect the panel](manual.md#choose-a-provider). For OpenRouter, tap the provider name to [verify the running ID](providers.md#choose-an-openrouter-model). Check the **Sharing** summary and test on a non-sensitive page.

## Return later

Use the setup script **matching the installed app version**. After an in-app upgrade, download `inkbot-setup` from the [corresponding release](https://github.com/CarlSchader/inkbot/releases) before using it again. Run only the command you need:

| Goal | Command |
| --- | --- |
| Choose a different provider or account | `bash inkbot-setup --login` |
| Resume the last mode after reboot | `bash inkbot-setup --resume` |
| Choose a provider in the terminal | `bash inkbot-setup --login --cli` |
| Print the private browser link instead of opening it | `bash inkbot-setup --login --no-open` |

`--login` starts the selected bridge without updating the app or restarting the notebook UI. `--resume` asks before restarting the previous mode; it doesn't download, sign in, or choose another provider. It can finish a pending UI activation. Both require a matching installation. An explicit `inkbot.sh stop` clears the mode selection; use `--login` to choose again.

### Optional startup after reboot

By default, InkBot is **tethered and off at boot**: restarting the tablet returns you to stock `xochitl` until you explicitly run `--resume` or `inkbot.sh start`. If you want InkBot to resume automatically after a reboot, you can opt in on the tablet over SSH **after** starting and verifying your chosen mode:

```sh
/home/root/inkbot/inkbot.sh autostart enable   # opt in (creates /etc/systemd/system/inkbot-autostart.service)
/home/root/inkbot/inkbot.sh autostart status   # inspect enabled/disabled/disarmed state and reason
/home/root/inkbot/inkbot.sh autostart disable  # disable and remove the opt-in autostart unit
```

Autostart uses a separate guarded `Type=simple` unit (`/etc/systemd/system/inkbot-autostart.service`, capped at `RuntimeMaxSec=90` so it never blocks `multi-user.target`) without modifying `inkbot.service` or `inkbot.qmd`, and protects every boot with a **triple dead-man's switch**:

1. **Firmware, hashtable and manifest integrity pin:** `autostart enable` pins the exact reMarkable OS version (`IMG_VERSION` and `/etc/version`), XOVI `hashtab` SHA-256 and installed InkBot binary/QMD/QML manifest SHA-256 in private `0600` state (`/home/root/.config/inkbot-autostart/state`). On boot, **any** mismatch (an OS update, a rebuilt/missing XOVI hashtable, or an InkBot upgrade or file change) immediately disables and removes `inkbot-autostart.service`, records `disarmed_reason` and leaves stock `xochitl` running untouched.
2. **Boot-crash circuit breaker:** Before touching `xochitl`, `autostart run` atomically increments and syncs `pending_boot` on disk. If a previous autostart boot hung, panicked or lost power before settling, the very next reboot sees `pending_boot >= 2` and immediately auto-disarms so **one hard reboot always restores stock `xochitl`**.
3. **Health settle and auto-rollback:** After starting `inkbot.service` and `/home/root/xovi/start`, `autostart run` verifies that `xochitl` stays active with the same PID and that `127.0.0.1:47831/health` returns `200` across a 20-second settle window (`INKBOT_AUTOSTART_SETTLE_SEC`, default `20`), and resets `pending_boot=0` only after settling. On **any** failure, it stops the bridge, runs `/home/root/xovi/stock`, restores stock `xochitl` and auto-disarms `inkbot-autostart.service`.

Both `/home/root/inkbot/inkbot.sh uninstall` and `vellum del inkbot` / `vellum purge inkbot` cleanly disable and remove the autostart unit. After an InkBot or OS update, verify InkBot manually first, then run `autostart enable` again if you still want boot-time startup.

Use `--cli` without `--login` for terminal setup on a first install. Wait for each prompt, enter keys only with echo disabled, and use `q` at the provider menu to quit. A **new** ChatGPT authorization still requires the browser on this computer. Don't pipe answers or run a session recorder.

## In-app updates

**Standalone 0.6.0 through 0.19.0:** A registered install with the expected XOVI setup can upgrade directly to 0.20.0 without a computer. In InkBot, choose **Menu → Updates → Check for updates** on 0.13.0 through 0.19.0, or **Updates → Check for updates** on 0.6.0 through 0.12.0. This updates **InkBot only**. It doesn't update the tablet OS or XOVI, install extensions or change what starts at boot.

**Desktop alternative:** Use [quick install](../README.md#quick-install-from-macos-or-linux) for exact standalone 0.4.0 or 0.5.0 builds (no updater), or for an official 0.6.0 through 0.19.0 installation, including an unregistered one. Run the **0.20.0** script **without** `--login` or `--resume`, review the upgrade plan and select your saved provider if you want to keep using it. The installer retains the previous app, for example `/home/root/.inkbot-previous-0.19.0`.

1. **Check.** Opening InkBot in live mode can check GitHub for the latest stable release. **Daily checks** are on by default; turn them off in **Updates** to check only on request. There is no background schedule. Each check, even a failed or manual one, postpones the next automatic check for 24 hours. The preference and timer survive restarts. **Check for updates** also works in demo mode, which never checks automatically.
2. **Decide.** After any reply finishes, open **Updates** or the highlighted version to see the installed version and read a summary of what's new. On 0.13.0 and later, if **Menu** shows an **Update** notice, choose **Menu → Update to v…**. **Later** hides the reminder for that version; a manual check can still find it. **Update now** downloads and verifies the app but does **not** install it. **Cancel** discards the download. A verified download expires after ten minutes if you don't confirm.
3. **Save and install.** Finish writing, save your notebook and copy out any chat or drafts you need. **The notebook UI will restart. Drafts and unsaved chats will be lost.** Saved histories are outside the app and survive normal upgrades. Tap **I’ve saved my work**, then **Install & restart**. Leave the tablet powered on. When the UI returns, tap the new speech bubble near the upper right of a document. Check the installed version, provider and [Sharing settings](manual.md#ask-about-saved-documents) before sending.

**Privacy and trust:** Checks fetch [release information](https://github.com/CarlSchader/inkbot/releases) from GitHub, not your AI provider. GitHub sees your IP address and an InkBot user agent, not your keys, device ID, chats or notes. Only **Update now** requests an app archive. InkBot verifies the official release, filename, size and GitHub-reported SHA-256 over HTTPS. This detects mismatches; it is **not** an independent publisher signature. If verification fails, stop rather than bypassing it.

**If updates are unavailable:** Check Wi-Fi, clock and free space. InkBot needs a registered standalone installation, [supported firmware and the expected XOVI setup](#before-you-begin). If you installed the official 0.20.0 archive by hand, run the matching `bash inkbot-setup` without flags. It offers registration without replacing the app only if the installed files match exactly. Never edit installer markers to bypass checks. A release changing the app layout or service may require a new desktop installer. Use the [original installation method](manual.md#install-on-the-tablet) for custom builds, extra mods, Vellum or Home Manager.

## Upgrades, cancellation and recovery

- **Web and rollback to 0.13.0:** Before rolling back, save **Web: Off** in 0.20.0 under **Sharing**. In 0.13.0, a missing preference or an older **On** can enable DuckDuckGo. That version treats a saved **Exa On** as off but cannot change or purge it. Returning to 0.14.0 or later can therefore restore Exa. Use 0.20.0 to save a new choice; don’t delete the preference file to reset it.
- **Chat history:** App rollback does not roll back your saved chats. Versions through 0.10.0 cannot read the multi-chat format introduced in 0.11.0. Keep the files intact and use 0.11.0 or later to reopen them. [Migration and recovery](manual.md#upgrading-chat-history)
- **In-app update:** the updater keeps the previous app in `/home/root/.inkbot-previous-<version>` and preserves your selected provider and settings. It refuses to overwrite a backup. If the replacement fails, it attempts to restore the old app and bridge. A failed UI restart may require [manual stock recovery](manual.md#troubleshooting-and-development); the updater won't restart the UI a second time.
- **Unsure whether installation finished?** A disconnected bridge during restart is not proof of success. Wait for the notebook UI. If the waiting screen persists, tap **Check status** when available. Check **Updates** for the last result and running version. If needed, check `systemctl is-active inkbot-update.service` over USB SSH. Don't start another install or change providers while the job is active. Keep the backup until you've verified the result.
- **Other versions or modified files:** follow the [manual migration and removal instructions](manual.md#stop-roll-back-or-uninstall).
- **Canceled:** declining the initial install plan makes no installation. Canceling the provider wizard does not undo an installation already completed. Re-run setup to continue. Declining activation can leave the bridge running with a stock UI; use `--resume` later or stop the bridge from the tablet. Don't assume an earlier provider has stopped after an error.
- **Interrupted:** a bounded installation job can outlive a dropped SSH connection. Reconnect, check `systemctl is-active inkbot-setup.service` on the tablet, and wait for any active job to finish. Don't remove staging files in use, force a second run or repeatedly restart a failing UI. A failed activation after loading XOVI can trigger one attempt to restore stock. If the UI is unavailable, follow [stock recovery](manual.md#troubleshooting-and-development).
- **Busy port or stale link:** close the earlier sign-in session, wait for expiry if necessary and get a new invitation. Do not bypass SSH verification or use another computer's link.

## Use the wizard without the installer

On a matching manual or Vellum installation with working XOVI, you can run the tablet helper through your own tunnel. On your **computer**:

```sh
ssh -t -o ExitOnForwardFailure=yes -o ControlPath=none -o ForwardAgent=no \
  -L 127.0.0.1:47832:127.0.0.1:47832 root@10.11.99.1 \
  /home/root/inkbot/inkbot.sh setup
```

Open the printed link on that computer. Append `--cli` to the remote command to use the terminal picker. In a tablet shell, `/home/root/inkbot/inkbot.sh resume` restarts the last mode without a wizard. These helper commands only start the bridge; follow the [manual health and UI activation steps](manual.md#start-the-offline-demo) separately. Home Manager instead uses [its own controller](../nix/README.md#home-manager-on-a-renix-tablet).

## Build from source

For development, [try the desktop preview](manual.md#try-it-on-a-computer) or [build and install your own manual archive](manual.md#b-manual-archive). Do not run `installer/setup.sh` directly: it is a template.

To reproduce the **v0.20.0** installer, run the following in a clean checkout of the [exact v0.20.0 release tag](https://github.com/CarlSchader/inkbot/tree/v0.20.0), not the latest `main`. For earlier versions, use the matching build steps for [v0.19.0](https://github.com/CarlSchader/inkbot/blob/v0.19.0/docs/setup.md#build-from-source), [v0.18.0](https://github.com/CarlSchader/inkbot/blob/v0.18.0/docs/setup.md#build-from-source), [v0.17.0](https://github.com/CarlSchader/inkbot/blob/v0.17.0/docs/setup.md#build-from-source), [v0.16.0](https://github.com/CarlSchader/inkbot/blob/v0.16.0/docs/setup.md#build-from-source), [v0.15.0](https://github.com/CarlSchader/inkbot/blob/v0.15.0/docs/setup.md#build-from-source), [v0.14.1](https://github.com/CarlSchader/inkbot/blob/v0.14.1/docs/setup.md#build-from-source), [v0.14.0](https://github.com/CarlSchader/inkbot/blob/v0.14.0/docs/setup.md#build-from-source), [v0.13.0](https://github.com/CarlSchader/inkbot/blob/v0.13.0/docs/setup.md#build-from-source), [v0.12.0](https://github.com/CarlSchader/inkbot/blob/v0.12.0/docs/setup.md#build-from-source), [v0.11.0](https://github.com/CarlSchader/inkbot/blob/v0.11.0/docs/setup.md#build-from-source), [v0.10.0](https://github.com/CarlSchader/inkbot/blob/v0.10.0/docs/setup.md#build-from-source), [v0.9.0](https://github.com/CarlSchader/inkbot/blob/v0.9.0/docs/setup.md#build-from-source), [v0.8.0](https://github.com/CarlSchader/inkbot/blob/v0.8.0/docs/setup.md#build-from-source), [v0.7.1](https://github.com/CarlSchader/inkbot/blob/v0.7.1/docs/setup.md#build-from-source), [v0.7.0](https://github.com/CarlSchader/inkbot/blob/v0.7.0/docs/setup.md#build-from-source) or [v0.6.0](https://github.com/CarlSchader/inkbot/blob/v0.6.0/docs/setup.md#build-from-source). The archive includes `README.md`, so even a documentation change alters its checksum and the script that pins it.

```sh
out=$(mktemp -d) &&
bundle=$(nix build --no-link --print-out-paths .#bundle) &&
cp "$bundle/inkbot.tar.gz" "$out/inkbot-0.20.0.tar.gz" &&
make setup SETUP_BUNDLE="$out/inkbot-0.20.0.tar.gz" SETUP_OUTPUT="$out/inkbot-setup"
make test-setup
```

The generated script still fetches the **published v0.20.0 archive**; it does not upload an arbitrary local build. A different digest or missing release stops setup. The installer tests run on Linux with Bash, Python 3, common GNU utilities and synthetic SSH and service fixtures; no tablet or live account is needed.

**Release maintainers:**

- [Version policy](../ROADMAP.md): use `MAJOR.MINOR.PATCH`. For bug fixes only, increment PATCH (0.9.0 → 0.9.1). For any backward-compatible feature, increment MINOR and reset PATCH (0.9.1 → 0.10.0). For a backward-incompatible public API change, increment MAJOR and reset MINOR and PATCH (0.10.0 → 1.0.0). Apply only the highest applicable increase once per release. Leave historical tags unchanged.
- To support upgrades from 0.6.0, 0.7.0, 0.7.1, 0.8.0, 0.9.0, 0.10.0, 0.11.0, 0.12.0, 0.13.0, 0.14.0, 0.14.1, 0.15.0, 0.16.0, 0.17.0, 0.18.0 and 0.19.0, retain the exact 18-file USTAR layout, unchanged service and QMD template. Run each prior release's `TestUpdateBundle` on Linux with `INKBOT_TEST_UPDATE_BUNDLE` set to the absolute path of the new archive.
- Run the [required Paper Pro emulator checks](../tests/rmemu/README.md#release-gate) on the exact candidate archive. Hold the release if the offline checks fail or cannot run.
- Use a stable `vX.Y.Z` tag in `CarlSchader/inkbot`, not a draft or prerelease. Alongside `inkbot-setup` and `SHA256SUMS`, upload exactly one `inkbot-X.Y.Z.tar.gz` (the same bundle pinned by the installer, at most 32 MiB). Verify that GitHub reports its size and SHA-256.
- Open the release notes with a short plain-text paragraph describing what changed. The tablet shows at most six lines and 600 characters from that introduction. Put headings, links, commands and installation instructions after a blank line.
