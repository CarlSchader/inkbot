# Paper Pro emulator smoke test

This firmware-level check is optional for everyday development and [required before release](#release-gate). For a quick check without firmware, use the [desktop preview](../../docs/manual.md#try-it-on-a-computer) or `make integration` instead. This workflow is separate from installation on a tablet. To record a private, repeatable PDF demonstration instead of running these tests, see [Recording a take](record/README.md).

## Scope and inputs

The target is a fresh **Paper Pro** (`ferrari`) running reMarkable OS **3.27.1.0** in portrait. Its input coordinates and framebuffer span 1620×2160. On the reference setup, `xochitl` drew a 1404×1872 UI in the upper left. The driver accounts for that when measuring pixels. It is not a general test for other models or layouts.

This runner boots the stock Paper Pro UI with simulated display and input. The separate [standalone installer checks](../check-standalone.sh) use synthetic model and CPU identifiers for reMarkable 1, reMarkable 2, Paper Pro, Paper Pro Move and Paper Pure. The [desktop Qt tests](../tst_Chat.qml) exercise representative screen sizes in both orientations and docks. Neither synthetic test boots those devices’ firmware or establishes their actual UI viewport or hardware compatibility.

The [runner](run.sh) verifies downloads by SHA-256. Its inputs include:

- [rmemu at `bdab981`](https://github.com/aetherino/rmemu/tree/bdab98106472e1aceab31d633b2dbc18607dd586) for the display and input shim and the Node device interface.
- The public Paper Pro update from rmemu's [pinned firmware index](https://github.com/Jayy001/codexctl/blob/590b11077887b3da11253d3bf8fb85aa42d35281/data/version-ids.json). A mirror may return 404; the runner tries another. A checksum mismatch is fatal.
- [XOVI extensions `v19-23052026`](https://github.com/asivery/rm-xovi-extensions/releases/tag/v19-23052026), including qt-resource-rebuilder, and this checkout's InkBot QMD and Qt Quick files.

Only use firmware you are entitled to run. InkBot does not ship reMarkable software or grant rights to it. Do not redistribute firmware, extracted filesystems, container images, logs or screenshots.

## Host and isolation

Use a **disposable ARM64 Linux host**, not a tablet. The reference host is NixOS on AArch64 with 4 KiB pages and rootless Podman 6.2.1. Allow 8 GiB free on the workspace filesystem. Podman needs `pasta` for the build and support for container resource limits. Install Go 1.22+, Zig 0.16.0 (for `make package`), Make, Bash, `curl`, `jq`, GNU `cpio`, `gzip`, GNU tar and coreutils (including `sha256sum`), `awk` and `ps`. Node 24, `debugfs` and the shim compiler run in containers.

Setup downloads pinned sources, firmware, container images and compiler dependencies. The runner uses separate Podman storage under the workspace and disposable `/home` and `/data` volumes. The emulator runs without an external network. The Node driver shares its network namespace; no host ports or SSH login are needed. Never supply a key, account, personal notebook or real device to the emulator. The optional recording workflow keeps its own InkBot profile on a trusted workstation outside these containers. Don't run with `sudo`, publish ports or enable privileged mode.

### Rootless resource limits

Use cgroup v2 with CPU, memory and PID controllers delegated to your user. A non-interactive SSH session may not have permission to create cgroups even when the systemd user manager does. When `start` finds your local user bus at `/run/user/$UID/bus`, it selects Podman’s `systemd` cgroup manager. Only host-side Podman gets that validated address. The bus is not mounted in the containers, and Podman’s runtime directory and VFS store stay private to the workspace.

Without a user bus, `start` uses `cgroupfs`, which requires direct delegation. Later commands, including `stop`, reuse the recorded manager; older workspaces use `cgroupfs`. If the bus is missing on a later invocation or Podman falls back to another manager, restore access to the same user session and retry. For `cannot set limits without cgroups`, check delegation before starting a new workspace. Before extracting the firmware, the Ubuntu container checks its private cgroup (3 CPUs, 3 GiB, 384 PIDs), `NoNewPrivs` and absence of host bus addresses. Do not remove the limits or run as root.

To check the runner without Podman, downloads or firmware, run the mocks as a non-root Linux user with Node 24, Bash, coreutils and `flock`:

```sh
node --test --test-name-pattern='^runner:' tests/rmemu/record/record.test.mjs
```

### Reusing a verified firmware download

By default `start` allows up to 20 minutes per firmware mirror. If you already have the Paper Pro 3.27.1.0 update, prefix either `start` command below with `RMEMU_SWU=/absolute/path/to/remarkable-production-image-3.27.1.0-ferrari-public.swu`. Use a regular file, not a symlink. The runner copies it into the workspace and verifies the same pinned SHA-256. Invalid local input stops the run without trying a mirror. The original is untouched. Other setup downloads still need internet access.

## Release gate

**Hold the release if any required smoke test fails or cannot run.** First verify the exact candidate archive’s SHA-256 against the approved digest. In the [base run](#run), skip `make package` and pass that archive to `start` instead of `dist/inkbot.tar.gz`. Use rootless Podman with the pinned Paper Pro 3.27.1.0 firmware, the offline demo and synthetic data only. No accounts, paid requests or personal notebooks.

Build the test-only observer from the exact candidate source. Require its full gesture check, including **Expand → Done** without submitting and **Undo** of just the extra stroke. Then run `stock` and both stock checks below against the unmodified bundled binary. Always [tear down](#evidence-and-cleanup), even on failure. Remove the private test copies of firmware, logs, screenshots, observer and other evidence. A pass does not establish compatibility with other models or measure physical tablet performance.

## Run

From the InkBot checkout root, run the following in one shell. Use a fresh private directory for each run. Stop at the first error and keep `$work` for cleanup. Allow time for the downloads and XOVI's hashtable pass. Don't interact with the simulated screen during the test.

```sh
make package
work=$(mktemp -d)
tests/rmemu/run.sh start "$work" dist/inkbot.tar.gz
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go test -tags=rmemu -c -trimpath -buildvcs=false \
  -o "$work/inkbot-observer" ./cmd/inkbot
tests/rmemu/run.sh observer "$work" "$work/inkbot-observer"
tests/rmemu/run.sh smoke "$work"
```

After the full scenario, leave the synthetic notebook open and run the shorter check against the **unmodified bundled binary**. Here `stock` switches only the bridge back to `-demo`; it does not disable XOVI.

```sh
tests/rmemu/run.sh stock "$work"
tests/rmemu/run.sh smoke "$work" --stock
```

Immediately after the normal stock smoke, leave the same notebook open and the panel closed. Run the long-chat check **once**, without restarting either bridge or changing the dock yourself:

```sh
tests/rmemu/run.sh smoke "$work" --stock --long-chat
```

This adds eight distinct questions using the on-screen keys. It checks that pen strokes remain visible above a long Bottom chat. In both Bottom and Side Read, it checks the scrollbar and reply pixels **while the finger is held and after release and settling**, then scrolls back to the latest reply. While reading older replies in Side, it also opens Type, checks the keyboard and button gaps against the short conversation, types and erases a draft, and returns to Read.

Inspect the private latest, held, older and returned frames in each dock. Follow the distinct one-letter questions as well as the scrollbar: the demo answers repeat. A jump back on lift, missing content, obscured controls or inconclusive movement holds the release even if the command exits successfully. This check requires the default sizes and the standard run, not `--rm-shot`, recording or a live provider. It does not measure physical touch response.

## Optional image review scenario

Finish the base run and [stop it](#evidence-and-cleanup) first. In a **new** workspace, with the same archive, request the [separate rm-shot v1.2.0 and XOVI v19 builds](../../docs/manual.md#optional-paper-pro-page-images) inside the emulator. Only this mode adds those extensions, a private `/run` tmpfs and a read-only synthetic model fixture, not host devices. It requires the verified 1404×1872 portrait UI, not a full 1620×2160 layout.

```sh
work=$(mktemp -d)
tests/rmemu/run.sh start "$work" dist/inkbot.tar.gz --rm-shot
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go test -tags=rmemu -c -trimpath -buildvcs=false \
  -o "$work/inkbot-observer" ./cmd/inkbot
tests/rmemu/run.sh observer "$work" "$work/inkbot-observer"
tests/rmemu/run.sh smoke "$work" --rm-shot
tests/rmemu/run.sh stock "$work"
tests/rmemu/run.sh smoke "$work" --stock --rm-shot
```

The driver checks that a preview or **Cancel** makes no chat request, that new pen marks appear in the review, and that only **Send once** attaches a 507×1536 image. It also changes zoom to invalidate a preview and checks that a retry uses a fresh view. The stock check repeats a reviewed send without the test observer. These are still offline demo requests, not live API calls.

## What the test observes

[The boot script](boot.sh) skips onboarding on a fresh filesystem, builds a hashtable with the firmware's `xochitl`, runs the bundle's manual `install` step and launches `xochitl` with XOVI. The runner starts the bridge directly, not via systemd. The [screen driver](smoke.mjs) sends simulated finger and pen gestures and checks the framebuffer rather than invoking QML methods.

The base smoke test expects an empty **My files** screen. It creates a notebook, types a prompt and draws a dot and a stroke in **Ink**. It taps **Expand**, draws a third mark on the turned pad and taps **Done**. The third mark must appear in the inline draft. **Undo** must remove only that mark. None of these actions may submit a question. The test then taps **Send** and checks the original two strokes and the visible handwriting preview.

It checks for ink bleeding onto the page behind both pad sizes, checks page and viewport metadata after turning a page and zooming, and tests writing with the panel open and closed. **View unavailable** is expected: the tablet loader must not attempt a native Qt page grab. The stock check sends another prompt through the bundled `-demo` and requires the test endpoint to return 404. For a repeat from **My files**, use a new workspace.

The full scenario uses a [test-only bridge](../../cmd/inkbot/rmemu_test.go) around InkBot's normal offline demo handler. Its loopback-only `GET /test/observations` endpoint keeps the last eight attempts in memory. Successful records include synthetic message text, reply, stroke and point counts, document title, page, viewport and attached-image statistics. They do not retain the strokes or PNG. Failed attempts record only the HTTP status. The endpoint is absent from the shipped executable. **Never run this test bridge on a real tablet.**

## Evidence and cleanup

Inspect the numbered PNGs under `$work/evidence/` privately. A failed gesture check writes `failure.png` if a frame was available. For a diagnostic frame without gestures, run `tests/rmemu/run.sh smoke "$work" --capture-only` before teardown. Do not proceed through a repair prompt or use an existing tablet filesystem. Do not commit the workspace or attach screenshots to a public report.

Use the same workspace to stop this run, including after a failed smoke test:

```sh
tests/rmemu/run.sh stop "$work"
```

`stop` removes the disposable container, volumes and private Podman state, including the firmware and setup logs. It leaves `$work/evidence/` and the observer executable for you to remove with the rest of your private workspace when finished. Do not prune your normal Podman store.

This check does **not** verify service or package management on a tablet, a real Marker, palm rejection, physical e-ink refresh, other models or firmware builds, cloud sync or live Claude requests.
