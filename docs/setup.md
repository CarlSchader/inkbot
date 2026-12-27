# Standalone InkBot setup

[Quick install](../README.md#quick-install-from-macos-or-linux) runs on your **Mac or Linux computer**, not the tablet. It installs a standalone copy of InkBot or reuses a matching one. Nothing starts automatically at boot.

## Before you begin

- [Back up your tablet and check compatibility](manual.md#before-installing-on-a-tablet). Developer Mode on Paper Pro, Move and Pure **factory-resets the tablet**. The installer doesn't enable it. Use firmware 3.24–3.30 only where the document hook works. Keep USB SSH recovery access.
- Use a private interactive terminal with Bash 3.2+, OpenSSH, `curl`, and `sha256sum` or `shasum`. Connect by USB and unlock the tablet. The default destination is `root@10.11.99.1`. For a different address, add `--host root@tablet.example` to **each** invocation. Use a real DNS name or IPv4 address, not an SSH alias.
- The script uses OpenSSH's normal host-key checks, default keys, local agent or password prompt, but ignores SSH config files and doesn't forward the agent. Verify the tablet's fingerprint before accepting a new host key. Stop on an unexplained change. Don't put passwords or keys in a command.
- Use a fresh setup or an **unmodified standalone** installation. The installer can offer the official [XOVI v19-23052026](https://github.com/asivery/rm-xovi-extensions/releases/tag/v19-23052026) when absent. An existing installation needs that exact layout, a current hashtable, and **only qt-resource-rebuilder** enabled. For extra mods (including rm-shot), custom builds, Vellum or Home Manager, use your [original installation method](manual.md#install-on-the-tablet). Don't remove someone else's files to bypass a check.

## Verify the download

To check the script **before** running it, use a new empty directory instead of the quick-install command:

```sh
base=https://github.com/CarlSchader/inkbot/releases/download/v0.5.0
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
5. **Finish in the terminal.** The script checks the selected bridge. A successful health check does not validate live account access. If the UI is stock, save and close documents and approve starting XOVI when ready. Open a notebook, tap **InkBot**, check the provider label and start a new chat if prompted. Test on a non-sensitive page; [saved text access](manual.md#ask-about-saved-documents) defaults on when available.

## Return later

Run these separately in the directory containing the downloaded script:

| Goal | Command |
| --- | --- |
| Choose a different provider or account | `bash inkbot-setup --login` |
| Resume the last mode after reboot | `bash inkbot-setup --resume` |
| Choose a provider in the terminal | `bash inkbot-setup --login --cli` |
| Print the private browser link instead of opening it | `bash inkbot-setup --login --no-open` |

`--login` starts the selected bridge without updating the app or restarting the notebook UI. `--resume` asks before restarting the previous mode; it doesn't download, sign in, or choose another provider. It can finish a pending UI activation. Both require a matching installation. An explicit `inkbot.sh stop` clears the mode selection; use `--login` to choose again.

Use `--cli` without `--login` for terminal setup on a first install. Wait for each prompt, enter keys only with echo disabled, and use `q` at the picker to quit. A **new** ChatGPT authorization still requires the browser on this computer. Don't pipe answers or run a session recorder.

## Upgrades, cancellation and recovery

- **Upgrade:** run the new installer without `--login` or `--resume`. It recognizes the pinned standalone 0.4.0 build, stops its bridge if running and keeps the old app in `/home/root/.inkbot-previous-0.4.0`. It won't overwrite an existing backup or upgrade an unknown build. Keep the backup until you have verified the new version. For other versions or modified files, follow the [manual migration and removal instructions](manual.md#stop-roll-back-or-uninstall).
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

To reproduce the **published v0.5.0 installer**, run the following in a clean checkout of the [v0.5.0 tag](https://github.com/CarlSchader/inkbot/tree/v0.5.0) (`c49ff3d61972a1408df86944ac1b31b53b5a94c3`), not the latest `main`. The archive includes `README.md`, so even a documentation change alters its checksum and the script that pins it.

```sh
out=$(mktemp -d) &&
bundle=$(nix build --no-link --print-out-paths .#bundle) &&
cp "$bundle/inkbot.tar.gz" "$out/inkbot-0.5.0.tar.gz" &&
make setup SETUP_BUNDLE="$out/inkbot-0.5.0.tar.gz" SETUP_OUTPUT="$out/inkbot-setup"
make test-setup
```

The generated script still fetches the **published v0.5.0 archive**; it does not upload an arbitrary local build. A different digest or missing release stops setup. The installer tests run on Linux with Bash, Python 3, common GNU utilities and synthetic SSH and service fixtures; no tablet or live account is needed.
