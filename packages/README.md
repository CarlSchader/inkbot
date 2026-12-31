# Packaging InkBot for Vellum

`inkbot/VELBUILD` is a standalone recipe for **0.20.0-r0**. It is not a catalog listing. See the [tablet guide](../docs/manual.md#before-installing-on-a-tablet) for precautions, supported firmware, migration, activation and removal. The APK is for Vellum on reMarkable, **not Android**.

**reMarkable 1 & 2 emulator coverage:** Both ARMv7 boards passed unmodified 0.20.0 offline demo, full-screen ink and long-chat checks on emulated OS 3.27.1.0 (zero watchdog events once rM1 used writeback eMMC I/O on idle host cores; RM2 also verified live **Menu → Launcher: In toolbar rail** expanded/collapsed/reopened checks). Paper Pro OS 3.27.1.0 also passed the unmodified 0.20.0 release gate, `--rm-shot`, and live **In toolbar rail** checks (including native Tags non-interception, collapse/expand, Left → Top horizontal fail-open and Top → Right vertical reactive recovery), and Paper Pure (`Tatsu`) OS 3.27.1.0 passed unmodified 0.20.0 offline demo and live **In toolbar rail** checks in unprivileged KVM. These remain emulator results, not physical tablet tests. See [ARMv7 emulator results](../tests/device-qa.md#armv7-emulator-results).

**Upgrade a Vellum installation through Vellum**, using a newer signed APK. **Menu → Updates** shows the installed version and explains why [in-app updates](../docs/setup.md#in-app-updates) are unavailable on managed installs. InkBot does not check GitHub for updates or replace package-managed files. Don't run the standalone installer over a Vellum installation.

**Before your first live question**, review the [tool settings](../docs/providers.md#web-search-and-document-access). Since 0.9.0, Saved text, Search library and Saved images default **on** when supported. Ordinary chat can include the document title or path, page and position. The model can request excerpts from other documents and images of one saved page per question without preview. Turning off **Sharing → Document access → Saved text** blocks all three document tools and saved-content review, not ordinary location details.

**Web search in 0.14.0:** Exa replaces DuckDuckGo with no automatic fallback. A saved **Web: Off** stays off. On a fresh install, or after upgrading from an earlier **Web: On**, open **Sharing → Web: Choose** (or respond when prompted on your first ordinary **Send**) and tap **Use Exa** or **Keep Web off**, then tap **Send** again. With Web on, even local models can send Exa search terms from your chat or notes, plus your IP address and any date cutoff. Keyless access requires direct IPv4 and can be rate-limited or denied. Choose **Sharing → Web: On → Turn off** to opt out later.

**OpenRouter since 0.12.0:** For ordinary chat with Web on, InkBot requires an endpoint that supports all requested parameters, including tools. This can change the route and price or leave no matching endpoint. InkBot keeps your selected model ID or alias. For plain chat, turn off Web and Saved text. Existing opt-outs stay off.

**New in 0.20.0:** Adds opt-in, strict fail-open **Menu → Launcher: In toolbar rail** (off by default — corner icon stays top-right unless enabled): when enabled on a verified vertical document toolbar (Left or Right edge), InkBot docks a native-weight square button directly above the bottom three native tools without duplicating the corner icon, hides cleanly when the toolbar collapses, leaves native tools uninterrupted, and automatically fails open to the top-right corner icon if the toolbar moves to a horizontal edge or has insufficient space (recovering reactively when returned to a vertical edge). The preference is stored in root-only `/home/root/.config/inkbot-launcher/settings.json` (v2 `"placement":"rail"` record; corner encodings remain byte-identical to 0.17.0–0.19.0, and older bridges fail open safely to corner-always on rollback without overwriting the file).

**New in 0.19.0:** Adds opt-in custom-server-only [local semantic search](../docs/manual.md#local-library-search) (**Tools → Search library → Semantic**, off by default: sends document chunks and queries only to a saved Custom server's `/embeddings` endpoint — never cloud providers — requires explicit **Build index** and supports **Clear index**, stores bounded vectors in root-only `0600` files under `/home/root/.config/inkbot-semantic/`, fuses cosine + BM25 via Reciprocal Rank Fusion, and automatically falls back to 100% offline BM25 keyword search if the embedding server is unreachable) and opt-in guarded [startup after reboot](../docs/setup.md#optional-startup-after-reboot) (off at boot by default; opted in over SSH with `/home/root/inkbot/inkbot.sh autostart enable|disable|status` using a separate `/etc/systemd/system/inkbot-autostart.service` unit ordered after `home.mount` with a triple dead-man's switch pinned in `/home/root/.config/inkbot-autostart/state` so firmware/hashtable/manifest mismatches, boot crashes or failed health settling auto-disarm and restore stock `xochitl`).

**New in 0.18.0:** Adds [Save reply as PDF](../docs/manual.md#save-a-reply-as-a-standalone-pdf) (**Tools → Save reply as PDF**: previews page count, size, destination folder and text in memory with zero disk writes, then atomically writes a brand-new standalone PDF/metadata/content UUID without modifying existing notebooks; newly exported PDFs appear in `xochitl`'s **My files** after restarting `xochitl` or the tablet, while **Search library** indexes them immediately) and [local BM25 / phrase library search](../docs/manual.md#local-library-search) (**Tools → Search library**: 100% offline ranked BM25 and `"exact phrase"` search across saved documents with zero network or LLM calls, plus explicit **Insert excerpt into draft** for review before **Send** — never auto-sends — alongside upgraded BM25 ranking for the model's `search_documents` tool, which still obeys **Sharing → Document access → Search library**).

**New in 0.17.0:** Adds opt-in **Menu → Hide launcher with toolbar** (off by default, strict fail-open): when enabled and the native document toolbar is uniquely detected, collapsing the native toolbar hides the top-right **InkBot** icon until you expand the toolbar again without closing an already-open panel. The preference is saved separately in root-only `/home/root/.config/inkbot-launcher/settings.json` so rollbacks leave panel layout untouched.

**New in 0.16.0:** Adds an [offline draft queue](../docs/manual.md#offline-draft-queue) (**Tools → Saved drafts** and **Save draft** after a failed send: up to 8 typed/ink drafts per document and profile in root-only unencrypted `/home/root/.config/inkbot-drafts/`, reloaded into the composer for explicit **Send** — never auto-sends), [multiple named custom server profiles](../docs/providers.md#connections-on-the-tablet) (up to 8 named presets in `/home/root/.config/inkbot-custom/` with optional timeout `30`–`600` s, token budget `256`–`16384` and a non-sending `/models` **Test connection** probe), and [Study mode](../docs/manual.md#study-mode-quiz-me-and-flashcards) (**Tools → Study**: **Quiz me** and **Flashcards** over saved document text with no Web or document tools and no images, stored per document and profile in root-only unencrypted `/home/root/.config/inkbot-study/`).

**New in 0.15.0:** Tap the active provider name in the panel header and choose **Connections** to switch between **Offline demo** and saved provider profiles without restarting the notebook interface, or create a missing OpenAI API, Claude API, OpenRouter or Custom server profile on the tablet with masked key input and explicit confirmation. Switching works on Vellum-managed installs without granting self-update privileges; **ChatGPT plan** sign-in and replacing an existing profile remain desktop steps.

**New in 0.14.0:** In a live chat with document tools and Saved text on, write a question and choose [Tools → Review saved content](../docs/manual.md#review-saved-content). **Whole text** allows up to 16 pages or linear EPUB chapters and 32 KiB of UTF-8 text including labels. Each page or chapter needs readable text. For one area, **Crop image** starts off and needs separate approval. **Preview** reads locally. **Send once** sends your draft and the reviewed content without earlier messages, automatic location details, Web or document tools. It can cost extra. **Cancel** keeps your draft. Reviews expire after two minutes and don't change ordinary sharing settings. Finished replies also render more local LaTeX (boxed answers, aligned derivations, small matrices/cases, indexed roots and explicit math fences) while keeping streaming plain, history raw and unsupported markup, code, prices and paths literal.

**Chat history is on by default**, including in demo, for supported tablet documents. InkBot saves text, ink, replies, activity times and page references per document and provider profile in `/home/root/.config/inkbot-history/`. Storage is root-only, **not encrypted**. **Menu → New chat** keeps earlier saved chats. To delete one chat, open [Chats](../docs/manual.md#local-chat-history) in its original document, select the conversation, tap **Delete…** and confirm. **Chats → Settings → Turn off & delete…** deletes **all chats for this document and profile** after confirmation.

History also applies to reviewed questions and replies. A reply can quote the material even though the preview isn't saved separately. Ordinary chat can include up to five recent exchanges, even with saving off.

**Back up history securely before upgrading.** Browsing an older chat doesn't convert it, but saving changes can. Rolling back the APK doesn't roll back chat files. Keep them intact and use 0.11.0 or later to read or purge the [new history format](../docs/manual.md#upgrading-chat-history). Before rolling back to **0.13.0**, save **Web: Off** in 0.20.0 first: 0.13.0 treats a saved Exa preference as unrecognized/Off and cannot edit or purge it, while a missing file defaults to DuckDuckGo on 0.13.0. Don't delete the preference file to reset it. Similarly, if rolling back to **0.17.0–0.19.0** from **Launcher: In toolbar rail**, those builds safely fail open to top-right corner-always without overwriting `/home/root/.config/inkbot-launcher/settings.json`; switch back to a corner mode in 0.20.0 first if you want older builds to edit or purge that file.

Both APKs include `DocumentAccess.qml` and the `inkbot-pdf` helper. The helper uses the tablet's existing `/usr/lib/libpdfium.so` at runtime. No PDFium library, model, document or account settings are bundled. A missing or incompatible library makes PDF extraction unavailable; it does not trigger an upload of the file.

Both APKs also include the `RmShot.qml` client, **not** the screenshot plugins. Text and ink work without them. **Tools → View unavailable** is expected by default. The [optional image review](../docs/manual.md#optional-paper-pro-page-images) requires separately installed, verified extensions and a specific Paper Pro 3.27.1.0 portrait layout. Don't overwrite package-managed XOVI files to enable it.

## Build locally

Use a trusted Linux build environment with Git, Make, Bash, OpenSSL and a working Docker or Podman API. Prefer a dedicated account and rootless container engine: vbuild mounts the container socket and its signing configuration into the builder. Do not run unreviewed recipes. Use [Eeems/vbuild 0.0.39](https://github.com/Eeems/vbuild/releases/tag/0.0.39), matching [Vellum's CI](https://github.com/vellum-dev/vellum/blob/e84555b26a4721d2e3b3d9e3ffc44c31cdbc463a/.github/actions/install-vbuild/action.yaml). The x86-64 glibc binary has SHA-256 `9ae1879d2d3f7aeaa315e7cc068445faeacbc881be847d99ae3e43458b16093f`.

For Podman, expose its **local user socket only**, then set `VBUILD_DRIVER=podman` and `CONTAINER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock` in the build environment. On NixOS, vbuild may need `SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt`. Check that `vbuild`, `openssl` and your container client are on `PATH`.

From this repository's root:

```sh
make test                    # local source; needs Go 1.22+
make vellum                  # both targets, serially
# Or: make vellum-aarch64    # Paper Pro / Move / Pure
# Or: make vellum-armv7      # reMarkable 1 / 2
```

The recipe fetches the **pinned public commit**, not your working tree, and both official Zig 0.16.0 Linux tool archives (x86-64 and ARM64). It checks all three SHA-512 digests and builds in a pinned official Go image. The static Go bridge is built with module downloads and cgo disabled. The builder selects the Zig compiler for its host architecture to cross-compile the separate PDF helper for the tablet's glibc loader. No host Zig installation is needed for `make vellum`. vbuild still needs network access for sources, metadata and builder images. The outer builder is selected by vbuild; do not assume independently signed APKs are byte-for-byte identical.

Outputs:

- `dist/aarch64/inkbot-0.20.0-r0.apk` and `dist/armv7/inkbot-0.20.0-r0.apk`
- `dist/inkbot-dev.rsa.pub` — **public** signing key. Override the basename at build time, e.g. `make vellum VBUILD_KEY_NAME=inkbot-lab`. An isolated test build may use a name such as `inkbot-local-<12 hex digits>.rsa.pub`. The filename must match the APK signature: **do not rename it**.

vbuild creates or reuses the corresponding private key under `~/.config/vbuild/` and updates `abuild.conf`. Keep the private key there; never transfer, publish or commit it. Don't start another vbuild job using the same configuration during a build.

## Sideload a signed test build

Only trust a key from your own build or a signer you verified independently. A trusted key can authorize **any** package, including root scripts. Use the tablet guide to back up first, return to stock, remove any manual InkBot install, and prepare Vellum, XOVI and qt-resource-rebuilder v19. If Home Manager owns InkBot, [disable it first](../nix/README.md#update-or-remove). **Migrating from `rm-agent` or `inkcolumn`?** Remove it first; the package declares conflicts, not replacements. InkBot will not import or remove either old key. Keep SSH recovery access. These steps do not contact any model provider, start XOVI or activate the bridge.

On your computer, pick the tablet architecture and the **matching public key**. Check the SSH host key. Stop on any error, including a pre-existing staging directory:

```sh
arch=aarch64                # or armv7
apk=inkbot-0.20.0-r0.apk
pub=inkbot-dev.rsa.pub      # use your actual signer filename here and below
sha256sum "dist/$arch/$apk" "dist/$pub"
ssh root@10.11.99.1 'umask 077; mkdir /home/root/inkbot-stage' &&
  scp "dist/$arch/$apk" "dist/$pub" root@10.11.99.1:/home/root/inkbot-stage/
```

In a tablet SSH shell:

```sh
cd /home/root/inkbot-stage
apk=inkbot-0.20.0-r0.apk
pub=inkbot-dev.rsa.pub
sha256sum "$apk" "$pub"
```

**Compare both complete digests with the trusted computer's output before continuing.** Then run this block in the same shell. It refuses to replace an existing key, hard-links the verified public key for this install only, and removes only that same link on exit. Do not bypass signature verification.

```sh
(
  set -eu
  test -f "$pub" && test ! -L "$pub" || exit 1
  trusted=/home/root/.vellum/etc/apk/keys/$pub
  if [ -e "$trusted" ] || [ -L "$trusted" ]; then
    echo 'Key name already exists; stop and check ownership.' >&2
    exit 1
  fi
  ln "$pub" "$trusted"
  trap 'if [ ! -L "$trusted" ] && [ "$pub" -ef "$trusted" ]; then rm "$trusted"; fi' EXIT
  trap 'exit 1' HUP INT TERM
  vellum add "./$apk"
)
```

If interrupted, check the trust directory before removing the staging files. Never delete a pre-existing or different key. After a successful install, confirm the temporary key is gone and remove the staging directory in the same shell:

```sh
(
  set -eu
  cd /home/root/inkbot-stage
  trusted=/home/root/.vellum/etc/apk/keys/$pub
  test ! -e "$trusted" && test ! -L "$trusted" || exit 1
  rm "$apk" "$pub"
)
cd /home/root && rmdir inkbot-stage
```

Follow the [tablet guide](../docs/manual.md#a-vellum-or-remanager-locally-signed-package) to check the hashtable and explicitly select `start demo`. To connect an eligible ChatGPT plan, follow the [browser sign-in steps](../docs/manual.md#use-your-chatgpt-plan). For OpenAI API billing, OpenRouter or your own server, use [provider profiles](../docs/providers.md). Before uninstalling, run `/home/root/inkbot/inkbot.sh logout` to revoke the ChatGPT grant and revoke any unused API keys with their issuers.

Upgrades and `vellum del inkbot` remove any opt-in `inkbot-autostart.service` unit while **keeping** local chats, queued drafts, study decks, local semantic search settings and index (`/home/root/.config/inkbot-semantic/`), autostart state (`/home/root/.config/inkbot-autostart/`), authorization, the Claude key, saved provider profiles and named custom presets, Document access and Web choices, the [panel position and sizes](../docs/manual.md#open-and-position-the-panel), and the launcher visibility preference (`/home/root/.config/inkbot-launcher/settings.json`). Use `vellum purge inkbot` **instead** to also remove recognized settings, including named custom presets, autostart state and the private layout and launcher (`inkbot-launcher/settings.json`) files, plus chat history, queued drafts, study decks and local semantic search data (`inkbot-semantic/`) for **all** profiles. After reinstalling 0.20.0, missing document permissions default **on**; a missing Web preference stays off until you choose under **Sharing → Web: Choose**; and **Launcher: Top right (always)** (no toolbar hide or rail docking), local semantic search and guarded `autostart` default **off**. Purge cannot revoke remote access. Check for warnings: InkBot leaves an unsafe or unfamiliar history, draft, study or semantic store alone. To erase all chats, queued drafts, study decks and local semantic search data without removing the app, [stop the bridge and run `history-purge`](../docs/manual.md#stop-roll-back-or-uninstall).

## Verify or update the recipe

After building **both** targets, optionally run `./tests/check-vellum.sh dist/inkbot-dev.rsa.pub` with your actual signing **public** key. The check verifies signatures, the exact payload, both ELF architectures and loaders, and lifecycle hooks in fresh offline builder containers, not a connected tablet. `make clean` removes the manual outputs and InkBot APKs, not public keys or vbuild’s signing configuration.

The APK owns real files in `/home/root/.vellum/share/inkbot` and vbuild's license metadata. The helper links `/home/root/inkbot` only if safe: a failing pre-install script alone cannot reliably prevent unpacking. No packaged key, standalone `.inkbot-install` marker, generated QMD, active mode or boot unit is allowed. Check both architectures, a manual-install collision, offline activation, upgrade, deletion and purge before release.

For an upstream-style lint and build, use a **disposable** [Vellum checkout](https://github.com/vellum-dev/vellum) with no existing `packages/inkbot/` and a clean build account. These commands use the registry's own scripts, which generate a separate development signing key in that checkout and copy it to vbuild's configuration:

```sh
registry=$(mktemp -d)
git clone https://github.com/vellum-dev/vellum.git "$registry"
git -C "$registry" checkout --detach e84555b26a4721d2e3b3d9e3ffc44c31cdbc463a
cp -R packages/inkbot "$registry/packages/"
cd "$registry"
./scripts/lint-packages.sh inkbot --apkbuild-lint
./scripts/build-package.sh inkbot aarch64
./scripts/build-package.sh inkbot armv7
```

For a new app version, publish the reviewed app source first. Pin its full commit in `_commit`, update the archive checksum and filename using `./scripts/update-checksums.sh inkbot`, verify the fetched archive matches the reviewed source, then repeat lint and both builds. If changing Zig, verify both official compiler downloads against the upstream release and update the version and checksums together. Bump `pkgver` and reset `pkgrel` for app changes; bump only `pkgrel` for recipe-only changes.

For catalog consideration, a human maintainer must review the recipe and the [current contribution rules](https://github.com/vellum-dev/vellum#contributing). Only `packages/inkbot/` belongs in the registry contribution, not binaries, keys or this guide. A person must author the commits and open and write any PR, issue, description and follow-up themselves. Do not use agent submissions or bot co-authorship. reManager reads Vellum's published metadata; the recipe cannot register custom maintenance commands.
