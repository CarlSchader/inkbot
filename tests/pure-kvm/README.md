# Isolated Paper Pure (`ppemu`) KVM/QEMU Test Harness

Self-contained test harness implementing the hardware-virtualized isolation architecture documented in [tests/device-qa.md](../device-qa.md#other-firmware-targets) ("Other firmware targets -> Paper Pure").

Runs **strictly unprivileged** on an `x86_64` Linux KVM host (`/dev/kvm`), with zero `sudo`, zero privileged containers, zero host cgroup writes, zero host network bridges, zero host TCP/UDP ports, zero host filesystem mounts, and zero proprietary reMarkable firmware binaries.

> **Scope note:** This harness currently verifies the unprivileged KVM isolation boundary, bounded `PUREKVM1` frame/gesture transport, and clean ACPI teardown against a **synthetic `1404×1872` Tatsu mock guest** (`pure-mock-guest`). It does **not** run or verify real Paper Pure (`Tatsu`) firmware, which remains unverified without an entitled local Tatsu rootfs and the follow-up in-guest plug-in described in [DESIGN.md](DESIGN.md).

## Layout

| Path | Purpose |
| --- | --- |
| `default.nix` | Reproducible Nix build of `pure-mock-guest`, minimal Linux initramfs (~2.8 MiB, with Tatsu synthetic sysfs metadata + `virtio_console` / `tiny-power-button` / `overlay` modules), and `manifest.json` pinning exact Nix store paths (`qemu_test`, `linux`, `initrd`, `python3`, `qemu-user`). |
| `guest/init.sh` | Guest PID 1 init: mounts guest-private `cgroup2` and `binfmt_misc`, enables `lo` only, loads virtio-serial + ACPI `tiny-power-button` (`power_signal=12`), populates `/run/rmemu/hw/sys`, resolves `/dev/virtio-ports/org.inkbot.pure.v1`, and handles ACPI `SIGUSR2` for clean `poweroff -f`. |
| `guest/pure_mock_guest.c` | Synthetic Paper Pure (`1404x1872` RGB32/RGBA, `52x52` dirty tile rects, exact `ppemu`/`rmemud` 16-byte input records `'P','T','K','S','M','C','B'`) display/input server running inside the KVM guest. |
| `host/protocol.py` | Strictly bounded `PUREKVM1` wire codec over private `AF_UNIX`: hard caps on headers/payloads, allowlisted msg types & gesture ops, rect geometry validation, and zip-bomb-proof streaming zlib decompression (`max_length = expected_raw + 1`). |
| `host/pure_kvm.py` | Unprivileged QEMU/KVM session manager (`-accel kvm`, `-nic none`, `-nodefaults`, `-sandbox on,...`, `RAM <= 2048 MiB`, `vCPU <= 4`), live `/proc/<pid>` isolation auditor, QMP `system_powerdown` ACPI controller, and guaranteed `0700` ephemeral runtime directory teardown. |
| `tests/selftest.py` | End-to-end verification suite: 14 security/bounds unit tests + live KVM boot + guest isolation attestation + pen/eraser/touch/hardware frame & gesture round-trip + full-frame parity + clean QMP ACPI shutdown + zero-orphan audit. |
| `DESIGN.md` | Full read-only analysis of `renxida/paper-pure` (`d650c714`), guest-vs-host boundary map, what is proven today vs what remains to plug in real Paper Pure (`Tatsu`) userspace/firmware + InkBot offline demo QA. |

## Reproducible Build & Run

From the repository root on an `x86_64` Linux host with unprivileged `/dev/kvm` access:

```bash
harness=$(nix-build --no-out-link tests/pure-kvm/default.nix)
python3 tests/pure-kvm/tests/selftest.py "$harness/share/pure-kvm/manifest.json"
```

Each run creates a private `0700` ephemeral directory (`inkbot-pure-kvm-run.XXXXXX` via `tempfile.mkdtemp`) holding `qmp.sock`, `pure.sock`, and `console.log`, and removes it unconditionally on exit (including failures).

## Security Invariants Enforced

1. **Unprivileged only**: `PureKvmSession` refuses `euid == 0`; QEMU runs as an unprivileged user opening `/dev/kvm` directly, with Linux seccomp filtering enabled (`Seccomp: 2`, `-sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny`).
2. **Zero network**: `-nic none -nodefaults`; guest sees only `["lo"]`; host `/proc/<pid>/net/{tcp,tcp6,udp,udp6}` audit asserts `inet_sockets_owned == 0`.
3. **Zero host mounts**: no `-virtfs`, `9p`, `virtiofs`, or host bind mounts; guest sees only its immutable Nix initramfs and guest-private `tmpfs`.
4. **Bounded resources**: hard constructor caps `128..2048 MiB` RAM (self-test uses `512 MiB`) and `1..4` vCPUs (self-test uses `2`).
5. **Bounded serial data plane**: private `0700` `AF_UNIX` `virtio-serial` (`org.inkbot.pure.v1`) carrying only validated `PUREKVM1` frames (`<= 4 MiB` compressed, exact `w*h*4` inflated, inside `1404x1872`) and 16-byte `ppemu` gesture records; no SSH, no shell/exec RPC, no file transfer over the display/input channel.
6. **Clean ACPI teardown**: QMP `system_powerdown` -> guest `tiny-power-button` -> PID 1 stops server & executes `poweroff -f` -> QMP `POWERDOWN` + `SHUTDOWN` events -> QEMU exits `0` with zero leftover processes or runtime temp files.
