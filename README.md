# rm-agent

Open **Claude** on the right side of a reMarkable notebook, PDF or EPUB. The page on the left stays live: write, pan, zoom or turn the page without closing the chat. Type a question, write in the ink pad, or combine both. **Attach view** adds the exposed part of the current page to one question.

This is an **experimental, unofficial** extension, not an app from reMarkable or Anthropic. It uses [XOVI and qt-resource-rebuilder](https://github.com/asivery/rm-xovi-extensions) to add a Qt Quick panel to the existing document view. A small Go service on the tablet talks to the Claude Messages API. No companion computer is needed while chatting. **Not tested on physical tablets.** Try the offline demo first.

## Try it on a computer

See the [simulated desktop preview](ui/preview.png) in the source checkout (not a tablet photo or part of the install archive). Use Go 1.22+, Make and Qt 6 with Qt Quick and the `qml` runner. From the source checkout, with port `47831` free:

```sh
make demo                # terminal 1: offline bridge, no key or Claude requests
qml ui/Preview.qml       # terminal 2: a simulated notebook
```

Tap **Claude**, then **Type** or **Ink**, and **Send**. The demo reports what it received; it doesn't generate answers. Tap the exposed sample page to change pages. Close the preview and stop the bridge with Ctrl+C when finished.

On Nix, open a shell with `nix shell nixpkgs#go nixpkgs#gnumake nixpkgs#qt6.qtdeclarative`. If Qt cannot find its QML imports, set `export QML_IMPORT_PATH="$(dirname "$(dirname "$(command -v qml)")")/lib/qt-6/qml"` in that shell.

## Before installing on a tablet

**Back up your documents off the tablet and verify the backup.** Enabling [Developer Mode](https://remarkable.guide/tech/developer-mode.html) on Paper Pro, Paper Pro Move or Paper Pure **factory-resets the device and erases local data**. Recovery can also erase data. Third-party UI mods can crash the notebook app, interfere with writing or require recovery. If you are not comfortable with that risk, use the desktop preview only.

| Tablet | Binary selected by `uname -m` | Access |
| --- | --- | --- |
| reMarkable 1, reMarkable 2 | `armv7l` → ARMv7 | USB SSH |
| Paper Pro, Paper Pro Move, Paper Pure | `aarch64` → ARM64 | Developer Mode, USB SSH |

- **Target firmware:** `IMG_VERSION` 3.24.x.x through 3.30.x.x **where XOVI and this document hook work**. This is a selector-based allowlist, not a guarantee for every model or build. Avoid betas. Other versions are refused. Check with `grep '^IMG_VERSION=' /etc/os-release` on the tablet.
- Establish [USB SSH access](https://remarkable.guide/guide/access/ssh.html) as `root`. Keep recovery access available even if the screen stops responding. Use the tablet's USB address (usually `10.11.99.1`) and verify its host key.
- Install a compatible [XOVI release](https://github.com/asivery/rm-xovi-extensions#to-install-xovi) with **qt-resource-rebuilder** in `/home/root/xovi`. XOVI itself isn't bundled. Save and close documents, run `/home/root/xovi/rebuild_hashtable` interactively after installing/updating XOVI or changing firmware, and wait for it to finish. Confirm XOVI works without rm-agent first. Do **not** configure XOVI to start at boot or edit `xochitl.service`.

## Build and install

On the **computer**, build with Go, Make and `tar`, then transfer over USB:

```sh
make package
scp dist/rm-agent.tar.gz root@10.11.99.1:/home/root/
ssh root@10.11.99.1
```

The archive contains both static Linux binaries, tablet UI, QMD, service and installer. If `scp` reports no SFTP subsystem, use `scp -O` with the same paths. For a local dry run instead of copying anything, run `dist/rm-agent-bundle/rm-agent.sh stage arm64 /tmp/rm-agent-stage` with a **new** destination directory (or use `armv7`).

In the **tablet's SSH shell**, with documents saved and closed:

```sh
cd /home/root
tar -xzf rm-agent.tar.gz
./rm-agent-bundle/rm-agent.sh install
./rm-agent/rm-agent.sh start demo
```

Check `curl -fsS http://127.0.0.1:47831/health` (or `wget -qO- http://127.0.0.1:47831/health`). Once it returns `"ok":true` and `"demo":true`, run `/home/root/xovi/start` to restart the tablet UI.

The installer refuses to overwrite an existing installation. It creates `/home/root/rm-agent/` and a single `rm-agent.qmd` link in `/home/root/xovi/exthome/qt-resource-rebuilder/`. Starting the bridge adds a **runtime-only** systemd link in `/run/systemd/system/`. No remount, boot enablement or change to the stock UI files is required by rm-agent.

Test on a disposable notebook first. Check the right-edge launcher, Marker and finger input, page turns, orientation, and that strokes inside the ink pad do not also mark the page. Try one message with and one without **Attach view**. Tablet-specific pen routing, palm rejection, e-ink refresh and page capture cannot be verified in a desktop preview.

### Switch to live Claude

You need Wi-Fi, a correct tablet clock, trusted TLS certificates and a funded **Anthropic API** account with access to a vision-capable model. A Claude chat subscription is not an API key. API calls, including images and resent history, may incur charges.

**Clear any demo conversation first** with **New chat → Clear?**. In a private Bash session on the tablet, create a root-only environment file. This replaces any previous rm-agent key file. Paste the key only at the hidden prompt; never put it in QML, the archive, a command argument or a shell history entry.

```bash
(
  set -e
  umask 077
  mkdir -p /home/root/.config
  cd /home/root/.config
  IFS= read -rs -p 'Anthropic API key: ' key </dev/tty
  printf '\n'
  test -n "$key"
  tmp=$(mktemp .rm-agent.XXXXXX)
  printf 'ANTHROPIC_API_KEY=%s\n' "$key" > "$tmp"
  mv "$tmp" rm-agent.env
)
```

Optional: add a line `ANTHROPIC_MODEL=your-model-id` to `/home/root/.config/rm-agent.env` before starting live mode. The default is `claude-sonnet-4-6`. Keep the file owned by root, mode `600`.

Run `/home/root/rm-agent/rm-agent.sh start live` and verify `/health` now returns `"demo":false`. Re-run `start live` after configuration changes. Switching modes restarts only the bridge; don't restart XOVI just to change modes.

**After a reboot**, unlock the tablet, reconnect over USB, run `/home/root/rm-agent/rm-agent.sh start demo` or `start live`, verify `/health`, then run `/home/root/xovi/start` again. The bridge and XOVI intentionally do not auto-start.

## Using the panel and what leaves the tablet

- **Type** opens the on-screen keyboard. **Ink** opens a separate writing pad with **Undo** and **Clear**. Switch between them to combine a sketch and typed instructions. Ink is sent as an image for Claude to interpret, not converted to text locally. **Read** hides the input area; scroll the conversation for longer answers.
- **Send** requires text or pen input. In live mode, the bridge sends it over HTTPS to `api.anthropic.com` along with up to **five previous question/answer pairs**, including prior ink. Available **document title, page number/count and visible location** accompany each new request, even with **Attach view** off. Pages start at 1. The location is the top-left x/y and width/height of the exposed page area in document scene units, not screenshot pixels. The internal document ID is not sent.
- **Attach view** is off by default. Select it to include a PNG of the exposed left-hand page region at send time, not the full notebook or the chat. Keep the page still until capture finishes. The option resets after success, closing, clearing or switching documents. If capture fails, retry or deselect it. Check the selection before retrying: a retry takes a fresh view and may incur another charge. The page image is not resent with later turns, though answers can repeat its contents.
- **Close** hides the panel; it does not clear the chat or recall a request already sent. Chat and drafts live in memory, not per document. **A new document can inherit the previous chat**, including its text and ink history on the next send. Use **New chat → Clear?** before changing topics or documents. Restarting the UI can lose the conversation. The bridge doesn't save chat, images or keys to logs. Live requests are subject to Anthropic's data policies.
- The bridge listens only on `127.0.0.1:47831`. Other local processes can still submit requests and spend API credit; only install trusted extensions. A device administrator can read the key file and the running process environment. Don't expose or forward the port. Stop the bridge when not in use.

Limits: 4,096 UTF-8 bytes of user text per turn, 1,024 strokes / 16,384 points per ink pad, a page PNG up to 1,536 pixels per side and 4 MiB, and an 8 MiB total request. One request runs at a time. Replies are plain text, limited to 1,024 output tokens. The assistant cannot edit the notebook or read hidden pages.

## Stop, roll back or uninstall

Save your work first. Run on the tablet:

```sh
/home/root/xovi/stock                     # restore the stock UI; disables all XOVI mods
/home/root/rm-agent/rm-agent.sh stop      # stop the bridge and remove its runtime link
```

To remove the installed files and QMD, run `/home/root/rm-agent/rm-agent.sh uninstall`. It leaves XOVI, other extensions and **the key file** alone. To remove the key, run `rm -f /home/root/.config/rm-agent.env` and revoke it with Anthropic.

You can remove the downloaded archive and extracted `rm-agent-bundle/` once installation succeeds. To upgrade, keep a known-working archive, uninstall the old version, then extract a fresh bundle and reinstall. **Before firmware updates**, return to stock and uninstall. Recheck compatibility and rebuild the XOVI hashtable before reinstalling; the QMD is pinned to the exact OS build detected at install.

## Troubleshooting and development

- **UI won't start:** use `/home/root/xovi/stock` over USB or reboot to return to stock with a standard tethered XOVI installation. Uninstall rm-agent before trying XOVI again. Don't repeatedly restart a crashing UI.
- **No Claude tab:** open a document, not the file browser. Check the QMD link, `IMG_VERSION`, XOVI status and `journalctl -u xochitl -n 100 --no-pager` for Loader or missing-hash errors. Remove conflicting UI mods and rebuild the hashtable per upstream instructions.
- **Can't reach the bridge:** check the exact loopback `/health` URL and `journalctl -u rm-agent -n 40 --no-pager`. A successful health check confirms the local mode, not API credentials. For live errors check key permissions, API credits, model access, network, clock and CA certificates. Don't disable TLS verification or publish private logs.
- **No page details, blank capture or pen bleed:** firmware may expose different page properties, draw outside the Qt scene graph, or route stylus input directly to the notebook. Disable **Attach view**, use typed text or finger input, and return to stock if normal writing is affected.

From the source checkout, `make test` runs Go tests. `make integration` uses Qt 6 `qmltestrunner` and QtTest for offscreen UI and demo bridge tests; stop any existing bridge first. `make armv7` and `make arm64` build individual binaries under `dist/rm-agent-bundle/` with `CGO_ENABLED=0`.

The [QMD](tablet/rm-agent.qmd) inserts a single local `Loader` into `DocumentView.qml`'s top-level `FocusScope#root`. It doesn't distribute stock QML. Selector references: [3.24](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.24/createPagesRM2Size.qmd), [3.25–3.29](https://github.com/rmitchellscott/xovi-qmd-extensions/blob/main/3.29/stylusButtonEraser.qmd), [3.29 page tracking](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/navHistory.qmd) and [coordinate conversion](https://github.com/alefaraci/xovi-qmd-extensions/blob/main/3.29/linkFromSelection.qmd), [3.30.0.120 Paper Pro](https://github.com/itsnymmeria/rmpp-technical-board-tool). Earlier firmware used a different root ID. The patch has been applied with [QMLDiff](https://github.com/asivery/qmldiff) to a synthetic document view, not to a device image.
