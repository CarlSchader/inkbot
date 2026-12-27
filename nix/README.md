# InkBot with Nix

Use the flake on a **computer** to develop InkBot or build the normal tablet archive. You do **not** need Nix on the tablet for a manual or Vellum install. The separate [Home Manager route](#home-manager-on-a-renix-tablet) is for tablets already using reNix.

## Develop and test on a computer

Use the InkBot checkout on a computer with Nix's `nix-command` and `flakes` features enabled. The flake defines outputs for x86-64 and ARM64 Linux and macOS; `flake.lock` pins the tools. In the checkout root, with port `47831` free, start the offline demo:

```sh
nix run . -- -demo                      # terminal 1: local bridge, no key
nix develop -c qml ui/Preview.qml       # terminal 2: simulated notebook
```

Tap **InkBot** and send a message. Close the preview and stop the bridge with Ctrl+C before testing. `nix develop` opens an interactive shell with Go, Zig 0.16, Make, Qt 6 and the QML import paths set. `make test`, `make integration` and `make package` all work there.

```sh
nix build .                             # native bridge: result/bin/inkbot
nix flake check -L                      # build and test, no tablet or API key
```

The native package is also `.#inkbot`. Checks exercise Go, the offscreen Qt UI with the demo bridge, and the tablet bundle. On Linux they also build Home Manager fixtures, run a synthetic document conversation through a local mock provider, and test PDF text and cropped rendering against the locked nixpkgs PDFium build. That test library is not shipped. No check uses personal notes, a real Marker or live provider requests.

## Build for the tablet

```sh
nix build .#armv7   -o result-armv7     # reMarkable 1 and 2
nix build .#aarch64 -o result-aarch64   # Paper Pro, Paper Pro Move and Paper Pure
nix build .#bundle  -o result-bundle    # both architectures in one archive
tar -tzf result-bundle/inkbot.tar.gz
```

Both ARM outputs contain the static Linux bridge `bin/inkbot`, a small `bin/inkbot-pdf` helper built with Zig for the tablet's glibc, and the tablet files under `share/inkbot/`. Keep the executables together. The helper opens the stock `/usr/lib/libpdfium.so` at runtime for requested PDF reads. A missing or incompatible library disables PDF reads, not chat. InkBot does not bundle the firmware library.

These are build outputs, not installers. For manual installation, only `.#bundle` is needed. It produces a reproducible `inkbot.tar.gz` with the same file layout as `make package` and no Nix runtime dependency. It is not a Vellum APK.

Read the [backup, Developer Mode and firmware prerequisites](../docs/manual.md#before-installing-on-a-tablet) first. Follow the [manual archive instructions](../docs/manual.md#b-manual-archive), substituting `result-bundle/inkbot.tar.gz` for `dist/inkbot.tar.gz` in the `scp` command. No `make package` step is needed.

## Home Manager on a reNix tablet

This example is for **Paper Pro and Paper Pro Move** running stock reMarkable OS with [reNix](https://github.com/cyprienruffino/reNix) already set up for `root` in `/home/root`. It does not cover full NixOS or other tablet models. Follow the [tablet precautions](../docs/manual.md#before-installing-on-a-tablet): back up first, keep USB SSH recovery access, and check `IMG_VERSION` (3.24–3.30) and XOVI compatibility. This setup has not been tested on hardware.

Use **one owner** for the app and for XOVI. Stop and [uninstall manual or Vellum copies](../docs/manual.md#stop-roll-back-or-uninstall) and [earlier app names](../docs/manual.md#migrating-from-rm-agent-or-inkcolumn) first. Don't add InkBot via `remarkable.vellum.packages` as well. Resolve conflicting files or links through their original installer, not by forcing a Home Manager switch.

### Configure the offline demo

In your **tablet configuration**, not the InkBot checkout, keep the [reNix tablet template](https://github.com/cyprienruffino/reNix/tree/ee43da95ec7ab13a609941d4e8efe10f8de90dd5/templates/tablet)'s `nixpkgs` and `home-manager` inputs. Add this inside the existing `inputs = { ... };` in `flake.nix`:

```nix
inkbot = {
  url = "github:CarlSchader/inkbot";
  inputs.nixpkgs.follows = "nixpkgs";
  inputs.home-manager.follows = "home-manager";
};
```

The template passes `inputs` to Home Manager and automatically imports `home/*.nix`. Create `home/inkbot.nix` as follows. Merge the XOVI settings with existing ones rather than installing another copy.

```nix
{ inputs, ... }:
{
  imports = [ inputs.inkbot.homeModules.default ];
  remarkable.xovi = {
    enable = true;
    extensions.qt-resource-rebuilder = { };
  };
  programs.inkbot = {
    enable = true;
    provider = "anthropic";
    model = "claude-sonnet-4-6";
    apiKeyFile = null;  # offline demo
  };
}
```

The template uses `aarch64-linux`. Leave `programs.inkbot.package` unset to build with its `pkgs`. The first switch may download dependencies and build InkBot on the tablet. The flake also exports the alias `homeManagerModules.default`; some Nix versions warn about this custom flake output.

In a tablet SSH shell, use the template's default location and `root` configuration below. If the configuration is tracked by Git, include the new module in the index so Nix sees it. Review and keep your updated lock file.

```sh
cd /home/root/.config/home-manager
nix flake lock
home-manager switch --flake .#root
```

The switch manages `/home/root/inkbot` but **does not start the bridge or restart the UI**. Save and close your documents. On first XOVI setup or after XOVI or OS changes, run `~/xovi/rebuild_hashtable` interactively and wait for it to finish. It restarts the notebook app.

```sh
~/inkbot/inkbotctl start
curl -fsS http://127.0.0.1:47831/health
```

Check for `"ok":true` and `"demo":true` **before** running `~/xovi/start` to load the mod. Try a disposable notebook. Repeat these manual steps after each reboot.

`inkbotctl start` checks the tablet, firmware and hashtable, pins the QMD to the exact build and starts a runtime-only system unit, not a user or boot service. For startup errors check `journalctl -u inkbot-hm.service -n 40 --no-pager`.

### Live Claude and runtime keys

Read [what is sent](../docs/manual.md#using-the-panel-and-what-leaves-the-tablet) and check [Anthropic billing and network requirements](../docs/manual.md#switch-to-live-claude). **Do not use the manual install's `.env` file or `inkbot.sh` commands.** Clear the demo chat, save documents, then run `~/xovi/stock` and `~/inkbot/inkbotctl stop`.

Provision **only the raw API key** on one line, without a variable name, quotes or spaces. `apiKeyFile` must name a regular file on the tablet owned by root, mode `0400` or `0600`. The launcher rejects a symlink, even if its target has the right permissions. If your secret manager normally creates symlinks, configure it to write a private file directly instead. For example, for a regular file at `/run/secrets/anthropic`, replace the `apiKeyFile` line above with:

```nix
apiKeyFile = "/run/secrets/anthropic";
```

Only the **quoted absolute filename** goes into Nix. Keep the key outside the flake and Nix store. Never use a Nix path literal, interpolation, `builtins.readFile`, `home.file` or a command-line key. A file under `/run` must be provisioned again after reboot. The launcher reads it at runtime, not during evaluation, build or activation. Root can inspect the running process environment.

`anthropic` is the only provider in the **Home Manager module**. The browser-based [ChatGPT plan setup](../docs/manual.md#use-your-chatgpt-plan) and saved [provider profiles](../docs/providers.md) are for manual or Vellum installations, not this module. `claude-sonnet-4-6` is the default; use an accessible vision-capable Claude model. Switch again, start the bridge, verify `"demo":false` and then start XOVI as above. An invalid key file blocks startup rather than selecting demo mode. Health reports the mode, not whether Anthropic accepts the key. To return to demo, set `apiKeyFile = null;` and repeat the switch and start sequence.

### Update or remove

- **Before changing or removing InkBot:** save documents, run `~/xovi/stock` to unload all XOVI mods, then `~/inkbot/inkbotctl stop` to stop the bridge and remove its runtime unit and generated QMD. Stopping the bridge alone doesn't unload the UI.
- **Update:** Home Manager installations do not use InkBot's in-app updater. From the tablet configuration, run `nix flake update inkbot`, review `flake.lock`, then switch and start again. Keep the last working configuration and lock file for rollback.
- **Remove or change installation method:** keep the module imported, set `programs.inkbot.enable = false;` and switch once so its cleanup runs. Only then remove the InkBot settings, import and flake input. Keep any XOVI settings needed by other mods. The key file is not removed or revoked.
- **Before an OS update:** disable InkBot first. Afterwards [restore reNix](https://github.com/cyprienruffino/reNix#installing), recheck InkBot firmware compatibility and rebuild the XOVI hashtable before re-enabling. Never reuse a stale firmware pin.
