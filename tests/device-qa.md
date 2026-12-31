# What the device tests cover

`make integration` runs the [desktop Qt layout matrix](tst_Chat.qml) without tablet firmware. Each distinct [display size](https://remarkable.com/shop/compare) is tested in portrait and landscape, with both Side and Bottom docks. That gives 12 layout cases, plus four compact stress cases. Tests check control bounds, typed and handwritten drafts, scrolling and whether gestures reach the exposed page.

| Model | Desktop portrait size | InkBot firmware coverage |
| --- | --- | --- |
| reMarkable 1 | 1404×1872 | InkBot 0.15.0–0.20.0 offline demo, full-screen ink and long-chat checks passed on emulated OS 3.27.1.0 |
| reMarkable 2 | 1404×1872 | InkBot 0.12.0–0.20.0 offline demo, full-screen ink, long-chat, guarded autostart reboot and in-rail launcher checks passed on emulated OS 3.27.1.0 |
| Paper Pro | 1620×2160 | Verified in the 3.27.1.0 portrait emulator |
| Paper Pro Move | 954×1696 | Desktop only; no verified stock UI emulator |
| Paper Pure | 1404×1872 | InkBot 0.18.0–0.20.0 offline demo verified on emulated Paper Pure (`Tatsu`) OS 3.27.1.0 in unprivileged KVM ([pure-kvm](pure-kvm/README.md)); synthetic `ppemu` pen/touch input |

A **desktop** test sizes a Qt window. The [installer tests](check-standalone.sh) use synthetic model names. Neither measures the actual app viewport. A **firmware** test runs the model’s `xochitl` with simulated display and input. For example, the [Paper Pro smoke test](rmemu/README.md) observed a 1404×1872 UI within the larger framebuffer. It exercises the offline demo, not physical hardware. Judge Marker feel, palm rejection, e-ink refresh and ghosting on a **physical tablet**.

## Desktop visual review

Run the [visual check](visual/run.sh) as a non-root Linux user with `unshare -Urn`, `ip`, Bash, GNU coreutils, Node 22+, Qt 6 `qmltestrunner` with Quick and Test, `fc-match`, DejaVu Sans and ImageMagick 7 (`magick`). It uses synthetic replies over private loopback.

Set `src` to a reviewed source root, `ui_sha256` to its recorded nine-file manifest digest (first field below), and `out` to a new absolute directory outside both trees. From the runner checkout:

```bash
(cd "$src" && sha256sum ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml | sha256sum)
tests/visual/run.sh "$src" "$ui_sha256" "$out"
```

Inspect the 12 detail sheets and six overviews in `review/` alongside `review/measurements.json`. Check all 36 Read, Type and Ink frames in `frames/` for clipped labels, overlapping controls, chat text between keys and obscured page areas. Keep the output private and out of Git.

## ARMv7 emulator results

The experimental [rM1](https://github.com/katadelos/eink-emulator/blob/a991abe4/docs/remarkable-1.md) and [rM2](https://github.com/katadelos/eink-emulator/blob/a991abe4/docs/remarkable-2.md) boards have different display controllers. An ARMv7 build or a pass on one board does not verify the other. These were separate full-system QEMU runs on OS 3.27.1.0 with synthetic notebooks, not physical tablet tests.

- **reMarkable 2:** With InkBot 0.11.0, long chats jumped to the end after a drag, replies showed through Side keyboard gaps and notebook strokes went missing above Bottom. From 0.12.0 through 0.20.0, older replies stayed in view after release in both docks and a reverse swipe returned to the latest reply; the keyboard gaps stayed clear and the pen strokes persisted after closing the panel. The 0.14.0 through 0.20.0 runs also passed full-screen ink (**Expand → Done → Undo** with zero pad bleed), dock switches and panel resizes in offline demo mode (0.15.0–0.20.0 exercised real `systemd` bridge health and on-tablet Connections, 0.17.0 exercised live opt-in toolbar-synced launcher hiding, 0.18.0 exercised live standalone PDF export and offline library search endpoints, 0.19.0 verified live QEMU reboot and triple dead-man’s-switch guarded autostart via `inkbot.sh autostart`, and 0.20.0 verified live opt-in **In toolbar rail** launcher placement directly above the bottom three native tools). A first-sample offset occurred with the panel both open and closed; this is not a pen calibration test.
- **reMarkable 1:** An earlier OS 3.27.1.0 run using synchronous `cache=writethrough` eMMC I/O on contended host cores hit a 60-second `imx2-wdt` hardware watchdog reset during XOVI’s `rebuild_hashtable` before InkBot could run, so [0.12.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.12.0) through [0.15.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.15.0) flagged rM1 as unverified. Controlled A/B testing proved that reset was host I/O starvation preventing `systemd` from petting `/dev/watchdog0`, not a XOVI or rM1 defect: with `cache=writeback` on idle host cores, `rebuild_hashtable` completed with zero watchdog events, and unmodified InkBot 0.15.0 through 0.20.0 offline demo runs passed full-screen ink (**Expand → Done → Undo → Send** with zero pad bleed), nine paired turns, held/settled/after-Type/reverse scrolling in both docks, clear Side keyboard gaps and four persistent exposed pen marks above **Bottom**. This remains an emulator result, not a physical tablet test.

## Other firmware targets

- **Paper Pure:** [ppemu](https://github.com/renxida/paper-pure/blob/d650c714/emu/README.md) reports stock Tatsu notebooks and simulated pen input. Do not run its launcher on the host: it requests extra privileges, unconfined security profiles, writable host cgroups and a network bridge. InkBot includes a verified unprivileged [KVM/QEMU isolation harness](pure-kvm/README.md) ([architecture and plug-in design](pure-kvm/DESIGN.md)) inside a disposable [hardware-virtualized guest](https://www.qemu.org/docs/master/system/security.html) (`-nic none`, `-nodefaults`, seccomp `-sandbox`, `<=2 GiB` RAM, `<=4` vCPUs, zero host mounts or TCP/UDP ports, bounded `PUREKVM1` frame/gesture exchange over private `AF_UNIX`/`virtio-serial`, and clean QMP ACPI teardown). With an entitled local Paper Pure (`Tatsu`) OS 3.27.1.0 rootfs attached strictly read-only over `virtio-blk`, guest-private `qemu-aarch64` `binfmt_misc`, cross-compiled open-source `ppemu` shims (`rmemu-shim.so` and `rmemu-pkcs11.so`), and the zero-TCP `pure-rmemud-bridge`, unmodified InkBot 0.18.0 through 0.20.0 offline demo sessions booted XOVI v19 + `xochitl --system` (`1404×1872`), drew notebook and Ink-pad strokes with zero bleed, and received offline demo replies cleanly. This remains an emulator result with synthetic `ppemu` pen and touch ranges; judge Marker feel, palm rejection, e-ink refresh and real digitizer calibration on physical Paper Pure hardware.
- **Paper Pro Move:** [rMlib](https://github.com/cyprienruffino/rMlib-Paper-Pro/blob/caa23638/README.md) and [AppLoad](https://github.com/asivery/rm-appload/blob/df974a6d/README.MD) simulate apps, not the stock notebook UI. A Chiappa target needs its own [display transport](https://github.com/gitman-101111/chiappa/blob/521df046/docs/eink.md) and [touch and pen model](https://github.com/gitman-101111/chiappa/blob/521df046/kernel/README.md). These community hardware notes are starting points, not an emulator result. Verify the active viewport and pen and finger coordinates against stock UI landmarks before testing InkBot. Resizing a Paper Pro session is not sufficient.

Use only firmware you are entitled to run, synthetic notebooks and offline demo mode. Keep firmware, extracted files, logs and screenshots private. Remove the disposable workspace after each run, including failures.
