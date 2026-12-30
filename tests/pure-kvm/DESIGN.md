# Paper Pure (`ppemu`) Isolated KVM/QEMU Harness — Architecture & Plug-in Design Note

Architecture and plug-in design note for `tests/pure-kvm/`. See [README.md](README.md) for usage and [tests/device-qa.md](../device-qa.md#other-firmware-targets) for current InkBot device coverage.

---

## 1. Read-Only Audit of Upstream `renxida/paper-pure` (`ppemu` @ `d650c714`)

We inspected `renxida/paper-pure` commit `d650c714` read-only via the public GitHub API (`emu/README.md`, `emu/bin/ppemu`, `emu/docker/Dockerfile`, `emu/docker/boot.sh`, `emu/docker/units/*`, `emu/daemon/rmemud.c`, `emu/shim/{common.h,devices.h,fb.c,input.c,hooks.c}`, `emu/host/{device.mjs,gestures.mjs,png.mjs}`, `emu/tools/import-rootfs.sh`). None of `ppemu`'s scripts or containers were executed, and no proprietary Paper Pure firmware was downloaded.

### 1.1 Why `ppemu`'s host launcher must NOT be run on a shared host

`emu/bin/ppemu` (`runContainer`, lines 226–232) launches Docker with:

| Upstream `ppemu` flag / requirement | Host risk | Why upstream requested it |
| --- | --- | --- |
| `--cap-add SYS_ADMIN` | Broad kernel mount/namespace/BPF/cgroup authority on the host kernel | `boot.sh` mounts `/run`, `/sys/*` bind-mounts, `/etc` overlay, and remounts `/` |
| `--security-opt seccomp=unconfined --security-opt apparmor=unconfined` | Disables container syscall & MAC containment on host kernel | Unmodified tablet `systemd` PID 1 + mount syscalls |
| `--cgroupns host -v /sys/fs/cgroup:/sys/fs/cgroup:rw` | Exposes **writable host cgroup hierarchy** to container root | `systemd` 255 inside container wants cgroup write access |
| `--network name=bridge,driver-opt=...=wlan0` | Attaches guest to Docker bridge reaching host gateway (`172.17.0.1`) and outbound network | `pp-agent` Wi-Fi gate + `rmemu-wifi` + cloud/sync test |
| `-p 127.0.0.1:8888:8888 -p 127.0.0.1:2222:22` + `127.0.0.1:7777` | Exposes TCP sockets on host loopback; `Dockerfile` sets blank root password for `dropbear` SSH | `rmemud` display/input hub (`:8888`), SSH (`:2222`), simulator HTTP/WS UI (`:7777`) |
| `docker run --privileged --rm tonistiigi/binfmt --install arm64` | Privileged container mutating **host-wide** `/proc/sys/fs/binfmt_misc` | Running ARM64 Tatsu userspace on `x86_64` hosts |
| Unbounded host parser (`emu/host/device.mjs` L295, L314) | `zlen` (u32) is uncapped, `zlib.inflateSync` has no output limit (zip-bomb OOM), rect `x+w`/`y+h` unchecked | Trusted local Docker assumption |

### 1.2 Exact Paper Pure (`Tatsu`) hardware & userspace requirements mapped from `ppemu`

- **Architecture & OS**: `linux/arm64` stock Paper Pure (`imx93-tatsu`, OS `3.27.1.0` / `3.27.2.2`, glibc 2.39, systemd 255).
- **Display**:
  - `xochitl` renders into a `1404x1872` RGB32 `QImage` (`EPFramebufferCarta1300`, `QImage::Format_RGB32 = 4`; a second `Grayscale8` buffer exists and stays empty).
  - Fake DRM (`imx-drm`, not Paper Pro's `mxsfb-drm`) SWTCON scanout mode: `260x1408`, `htotal=263`, `vtotal=1557`, `34.8 MHz = 85 Hz`, connector `158x210 mm`.
  - Device tree `/sys/firmware/devicetree/base/display-info/*` (big-endian u32): `display-width=1404`, `display-height=1872`, `display-dpi=226`, `display-bpp=24`.
  - `fb.c` scans `52x52` dirty tiles (`27 x 36`), hooks `free()` on the SWTCON buffer to avoid shutdown SIGSEGV, ignores PDFium `QImage` wrappers with cleanup functions, and streams `'F'` zlib-compressed RGBA rects + `'A'` activity ticks over `/run/rmemu/display.sock`.
- **Identity & Fake Sysfs**:
  - `/proc/device-tree/model` and `/sys/devices/soc0/machine` = `reMarkable Tatsu`; `/sys/devices/soc0/serial_number` = ephemeral 32-hex machine-id.
  - Power supplies: `max77818_battery`, `max77818-charger`, mirrored `max77963-charger/online` (read by `marker-manager`), `nfc-marker-battery`, `elants-marker-battery`.
  - Thermal hwmon: `hwmon0/name = ertj0eg103fa`.
  - Boot slot metadata: `/sys/devices/platform/lpgpr/*` (`root_part=a`, `roota_errcnt=1`).
  - NFC: `/sys/nfc/status/device_state` (`DEVICE_UNDOCKED` / `DEVICE_DOCKED`), `/sys/nfc/info/marker_uid`.
- **Input (`rmemud.c` + `shim/input.c`)**:
  - 4 fake input devices (`/dev/input/event0..3`, also exposed as FIFOs for static Go binaries):
    - `event0`: `44440000.bbnsm:pwrkey` (`KEY_POWER = 116`)
    - `event1`: `Elan marker input` (synthetic pen range `0..14040 x 0..18720` = 1/10 px; note blind spot below)
    - `event2`: `Elan touchscreen` (synthetic touch range `0..1404 x 0..1872` px)
    - `event3`: `gpio-hall-sensors` (`SW_LID = 0`, `SW_PEN_INSERTED`)
  - 16-byte little-endian input records: `u8 type, u8 flags, u16 pressure, i32 x (1/8 units), i32 y (1/8 units), i16 tilt_x, i16 tilt_y` for `'P'`, `'T'`, `'K'`, `'S'`, `'M'`, `'C'`, `'B'`.
- **Userspace shims & masks**:
  - `rmemu-shim.so` (`/etc/ld.so.preload`, skipping PID 1, `systemd-*`, `rmemud`, `rmemu-wifi`): fake DRM/evdev/udev/`sd_device`/`libiio`/sysfs, `freopen` hook, `CLOCK_BOOTTIME_ALARM` fallback, `sd_event_add_signal` remap for RT signals 62–64 under `qemu-user`.
  - `rmemu-pkcs11.so`: software PKCS#11 token standing in for OP-TEE (`tee-supplicant` masked).
  - Masked stock units: `systemd-udevd*`, crypto/zram/Bluetooth/chronyd/getty/USB-gadget, phone-home daemons (`memfaultd`, `memfault-attributes`, `crashuploader`, `mdm-agent`).
  - Under `qemu-user`: `xochitl.service` requires `WatchdogSec=10min` drop-in.

---

## 2. Isolated KVM/QEMU Guest-vs-Host Architecture

Moving the entire tablet runtime inside a **disposable, hardware-virtualized KVM guest** eliminates every single unsafe host privilege:

```
HOST (x86_64 Linux KVM, unprivileged non-root user, zero sudo, zero containers, zero bridges)
┌───────────────────────────────────────────────────────────────────────────────────┐
│ host/pure_kvm.py + host/protocol.py                                               │
│  · Launches qemu-system-x86_64 (-accel kvm, -nic none, -nodefaults,               │
│    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny│
│    -m <=2048M [default 512M], -smp <=4 [default 2], zero host mounts/ports)       │
│  · Ephemeral 0700 $TMPDIR/inkbot-pure-kvm-run.XXXXXX (cleaned unconditionally)    │
│  · qmp.sock  (AF_UNIX 0600) ──► QMP query-kvm, query-status, system_powerdown     │
│  · pure.sock (AF_UNIX 0600) ──► STRICT PUREKVM1 codec (caps, zip-bomb defense)    │
│  · console.log (write-only serial capture, zero interactive host tty)             │
└─────────────────────────┬──────────────────────────────┬──────────────────────────┘
                          │ QMP (lifecycle only)         │ virtio-serial-pci
                          │                              │ org.inkbot.pure.v1
══════════════════════════╪══════════════════════════════╪═══════════════════════════
                          │  Hardware Virtualization     │  (KVM boundary)
══════════════════════════▼══════════════════════════════▼═══════════════════════════
DISPOSABLE KVM GUEST (own Linux kernel, net_ifaces=["lo"], isolated cgroup2)
┌───────────────────────────────────────────────────────────────────────────────────┐
│ PID 1 (/init):                                                                    │
│  · Own /sys/fs/cgroup (cgroup2), own /proc/sys/fs/binfmt_misc, own overlayfs      │
│  · Loads virtio_console + tiny-power-button (power_signal=12 -> SIGUSR2 to PID 1) │
│  · Populates Tatsu fake hardware tree (/run/rmemu/hw/sys)                         │
│                                                                                   │
│  [Proven Today: Mock Mode]             [Future Plug-In: Real Tatsu Mode]          │
│  · pure-mock-guest (1404x1872 RGBA)    · Read-only virtio-blk Tatsu rootfs +      │
│  · 52x52 dirty tile encoder + zlib       tmpfs /etc overlay + ephemeral /home     │
│  · Exact 16B ppemu gesture handler     · In-guest qemu-aarch64 binfmt_misc (x86)  │
│  · Live fake sysfs updates               or native KVM (arm64 host)               │
│                                        · Stock systemd + xochitl + rmemu-shim.so  │
│                                        · pure-rmemud-bridge <-> virtio-serial     │
│                                        · InkBot -demo bridge on guest 127.0.0.1   │
└───────────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. What Is Proven Today (Verified Live on Unprivileged `x86_64` KVM)

Executed via:
```bash
harness=$(nix-build --no-out-link tests/pure-kvm/default.nix)
python3 tests/pure-kvm/tests/selftest.py "$harness/share/pure-kvm/manifest.json"
```

All checks passed cleanly on an unprivileged `x86_64-linux` KVM host (`kvm-amd`, Linux `6.18.66`, QEMU `11.1.2`):

1. **Reproducible Nix build**: built `pure-mock-guest` (`31 KiB`, `-Wall -Wextra -Werror`) and `pure-kvm-initrd.cpio.gz` (`2.8 MiB`) purely from Nix store inputs (`qemu_test`, `linux`, `busybox`, `zlib`, `xz`, `cpio`, `patchelf`, `gzip`).
2. **14/14 protocol & resource security unit tests**: rejected bad magic, disallowed `msg_type` (`0x99`), oversized `MSG_HELLO` (`8192 B > 4096 B`), oversized `FRAME_RECT` (`> 4 MiB`), out-of-bounds rect (`x+w > 1404`), **2 MiB zlib zip bomb targeting a 400 B rect**, trailing zlib bytes, disallowed gesture op (`'X'`), out-of-bounds pen/touch/battery/pressure, `ram_mb > 2048`, and `vcpus > 4`.
3. **Live unprivileged KVM boot & `/proc/<pid>` host audit**:
   - `kvm_enabled: true`, `vm_running: true`, `kvm_fd_open: true`
   - Non-root `Uid` (unprivileged user, zero `sudo`)
   - `Seccomp: 2`, `Seccomp_filters: 1` (`-sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny`)
   - `has_nic_none: true`, `has_nodefaults: true`, `has_host_mounts: false`, `inet_sockets_owned: 0`
   - `ram_arg: "512M"`, `smp_arg: "2"`, private `0700` rundir & `0600` sockets, empty `qemu_stderr: ""`
4. **Guest kernel isolation attestation (`0.52s–0.78s` boot-to-first-frame)**:
   - `model: "reMarkable Tatsu"`, `1404x1872`, `226 dpi`, `24 bpp`
   - `net_ifaces: ["lo"]` (zero external interfaces)
   - `mem_total_kib: 467224` (~456 MiB inside 512 MiB VM), `vcpus: 2`
   - `cgroup_isolated: true`, `binfmt_misc_ready: true`, `fake_sysfs_ok: true`
5. **Bounded frame & gesture exchange over private `AF_UNIX` virtio-serial**:
   - Initial full `1404x1872` RGBA frame (`zlen=53,492 B`) + `PING`/`PONG` nonce echo
   - Diagonal pen stroke (`'P'` hover -> 9 touch steps -> lift) -> 9 dirty rects, 2,829 black ink pixels landed at exact stroke coordinates (midpoint `(700, 600) == (0, 0, 0)`), `0` bleed in unrelated canvas region
   - Eraser stroke (`'P' | PEN_ERASER`) restored midpoint `(700, 600)` to paper white `(250, 250, 248)`
   - Finger tap (`'T'`) toggled synthetic button `(236, 236, 232) -> (32, 32, 32)`
   - Hardware events (`'B'` 42%, `'C'` USB connect, `'M'` marker dock, `'S'` folio close, `'K'` power key 116) updated both guest fake sysfs (`max77818_battery/capacity = "42"`) and rendered status widgets
   - `REQ_FULL_FRAME` resync matched incremental dirty-rect framebuffer SHA-256 byte-for-byte (`977786ba74dc806c...`) and encoded a valid 1/2x PNG (`4,720 B`)
6. **Clean QMP ACPI shutdown & verified teardown**:
   - `QMP system_powerdown` -> guest `tiny-power-button` (`SIGUSR2`) -> PID 1 stopped `pure-mock-guest` and ran `poweroff -f` -> QMP observed `["POWERDOWN", "SHUTDOWN"]` -> QEMU exited `rc=0` (`acpi_clean: true`, `fallback: null`)
   - Post-exit audit confirmed QEMU PID gone, the ephemeral `inkbot-pure-kvm-run.*` runtime directory completely removed, and zero leftover `qemu-system` processes.

---

## 4. What Remains Needed to Plug In Real Paper Pure (`Tatsu`) Firmware & InkBot QA

This harness proves the **isolated KVM transport, lifecycle, resource caps, and frame/gesture boundary** using a synthetic mock guest. Plugging in real Paper Pure (`Tatsu`) userspace + InkBot offline demo testing requires five well-scoped follow-up pieces:

1. **Entitled, private firmware staging (never committed or redistributed)**:
   - User supplies an authorized `remarkable-production-image-<ver>-tatsu-public.swu` locally.
   - Offline unprivileged verifier extracts `sw-description` + `.sig`, checks pinned `swupdate-payload-key-pub.pem` SHA-256 (`7f77934c86f157a887e942ee64b1916ea957dba2bc970fb1696501d3bdc2ce78`), verifies `sw-description.sig` + rootfs `.ext4.verity.gz` SHA-256, and writes a **read-only disposable disk image** (`-drive file=...,if=virtio,format=raw,readonly=on`) inside the private `0700` run directory (deleted on teardown).
2. **In-guest ARM64 execution**:
   - **On `x86_64` KVM**: embed a static `qemu-aarch64` binary inside the guest initrd and register it ONLY inside the guest's already-proven `/proc/sys/fs/binfmt_misc` (flags `OCFP`), zero host `binfmt_misc` changes. Increase guest RAM to `2048 MiB` (`-m 2048M`, `-smp 4` — still within `MAX_RAM_MB=2048` / `MAX_VCPUS=4`) and keep `xochitl`'s `WatchdogSec=10min` drop-in (expect ~1–2 min boot & 4–6 s/tap under `qemu-user` per upstream `ppemu` timings).
   - **On a future native `aarch64` KVM host**: reuse the exact same `PUREKVM1` protocol, host driver, and initrd layout with `qemu-system-aarch64 -machine virt,accel=kvm` for near-native speed with zero `qemu-user` overhead.
3. **In-guest `pure-rmemud-bridge` (~150 lines C)**:
   - Compile `ppemu`'s `rmemu-shim.so`, `rmemu-pkcs11.so`, and `rmemud` for `aarch64` inside a reproducible build (glibc 2.39 ABI matching Tatsu 3.27.x), **patching out TCP `:8888`** (listen on Unix socket only or talk directly to `/dev/virtio-ports/org.inkbot.pure.v1` wrapped in `PUREKVM1` framing). Mask `dropbear.socket` (no SSH needed).
   - Note: `PUREKVM1`'s `MSG_GESTURE` payload is ALREADY byte-for-byte identical to `rmemud.c`'s 16-byte input record, and `MSG_FRAME_RECT` carries the exact `(x, y, w, h, zlen, zlib(RGBA))` tiles from `fb.c`.
4. **In-guest Tatsu rootfs & InkBot offline demo boot**:
   - Switch-root / `chroot` into the read-only `virtio-blk` Tatsu rootfs with guest-private `overlayfs` upper for `/etc`, ephemeral `tmpfs` `/home` & `/data` (seeded with synthetic notebooks only), fake `/sys/...` mounts from `guest/init.sh`, and a second read-only `virtio-blk` seed volume containing the InkBot release bundle + XOVI + `qt-resource-rebuilder` + loopback-only `-demo` test observer (`127.0.0.1:47831` inside guest, never exposed to host).
   - Optional guest-internal `dummy0` renamed to `wlan0` if testing stock UI paths that probe interface presence (zero external route, `-nic none` preserved).
5. **Hardware calibration caveat (documented in [tests/device-qa.md](../device-qa.md#other-firmware-targets))**:
   - As `ppemu` documents, its shim pen (`0..14040 x 0..18720`) and touch (`0..1404 x 0..1872`) ranges are **synthetic**; Tatsu's device tree declares `elants_spi` marker `13000x9620` and touch `2400x1776` with `swap-axes`/`flip-pos-y`, and real physical evdev ranges, e-ink refresh, ghosting, palm rejection, and Marker feel can only be verified on physical Paper Pure hardware.
