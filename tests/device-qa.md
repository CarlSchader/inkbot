# What the device tests cover

`make integration` runs the [desktop Qt layout matrix](tst_Chat.qml) without tablet firmware. Each distinct [display size](https://remarkable.com/shop/compare) is tested in portrait and landscape, with both Side and Bottom docks. That gives 12 layout cases, plus four compact stress cases. Tests check control bounds, typed and handwritten drafts, scrolling and whether gestures reach the exposed page.

| Model | Desktop portrait size | InkBot firmware coverage |
| --- | --- | --- |
| reMarkable 1 | 1404×1872 | Experimental upstream target; not yet verified |
| reMarkable 2 | 1404×1872 | Experimental upstream target; not yet verified |
| Paper Pro | 1620×2160 | Verified in the 3.27.1.0 portrait emulator |
| Paper Pro Move | 954×1696 | Desktop only; no verified stock UI emulator |
| Paper Pure | 1404×1872 | Desktop only; proposed isolated emulator |

A **desktop** test sizes a Qt window. The [installer tests](check-standalone.sh) use synthetic model names. Neither measures the actual app viewport. A **firmware** test runs the model’s `xochitl` with simulated display and input. For example, the [Paper Pro smoke test](rmemu/README.md) observed a 1404×1872 UI within the larger framebuffer. It exercises the offline demo, not physical hardware. Judge Marker feel, palm rejection, e-ink refresh and ghosting on a **physical tablet**.

## Desktop visual review

Run the [visual check](visual/run.sh) as a non-root Linux user with `unshare -Urn`, `ip`, Bash, GNU coreutils, Node 22+, Qt 6 `qmltestrunner` with Quick and Test, `fc-match`, DejaVu Sans and ImageMagick 7 (`magick`). It uses synthetic replies over private loopback.

Set `src` to a reviewed source root, `ui_sha256` to its recorded nine-file manifest digest (first field below), and `out` to a new absolute directory outside both trees. From the runner checkout:

```bash
(cd "$src" && sha256sum ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml | sha256sum)
tests/visual/run.sh "$src" "$ui_sha256" "$out"
```

Inspect the 12 detail sheets and six overviews in `review/` alongside `review/measurements.json`. Check all 36 Read, Type and Ink frames in `frames/` for clipped labels, overlapping controls, chat text between keys and obscured page areas. Keep the output private and out of Git.

## Other firmware targets

- **reMarkable 1 and 2:** The experimental [rM1](https://github.com/katadelos/eink-emulator/blob/a991abe4/docs/remarkable-1.md) and [rM2](https://github.com/katadelos/eink-emulator/blob/a991abe4/docs/remarkable-2.md) QEMU boards have different display controllers. An ARMv7 cross-build or a pass on one board does not verify the other. Each needs its own notebook, overlay, typing and pen checks.
- **Paper Pure:** [ppemu](https://github.com/renxida/paper-pure/blob/d650c714/emu/README.md) reports stock Tatsu notebooks and simulated pen input. Do not run its launcher on the host: it requests extra privileges, unconfined security profiles, writable host cgroups and a network bridge. A proposed test would put the tablet userspace, simulated display and input relay inside a disposable, [hardware-virtualized guest](https://www.qemu.org/docs/master/system/security.html). Limit resources, expose no network, host mounts or ports, and exchange only bounded gestures and frames over a private serial channel. The shim’s pen ranges are synthetic.
- **Paper Pro Move:** [rMlib](https://github.com/cyprienruffino/rMlib-Paper-Pro/blob/caa23638/README.md) and [AppLoad](https://github.com/asivery/rm-appload/blob/df974a6d/README.MD) simulate apps, not the stock notebook UI. A Chiappa target needs its own [display transport](https://github.com/gitman-101111/chiappa/blob/521df046/docs/eink.md) and [touch and pen model](https://github.com/gitman-101111/chiappa/blob/521df046/kernel/README.md). These community hardware notes are starting points, not an emulator result. Verify the active viewport and pen and finger coordinates against stock UI landmarks before testing InkBot. Resizing a Paper Pro session is not sufficient.

Use only firmware you are entitled to run, synthetic notebooks and offline demo mode. Keep firmware, extracted files, logs and screenshots private. Remove the disposable workspace after each run, including failures.
