#!/usr/bin/env python3
"""End-to-end verification suite for the isolated Paper Pure KVM harness.

Runs:
1. Host-side protocol security unit tests (oversized length, zip bomb,
   out-of-bounds rect, disallowed msg_type, invalid gesture coords/ops).
2. Live unprivileged KVM/QEMU boot on an x86_64 Linux KVM host (`-nic none`, bounded
   512 MiB RAM, 2 vCPUs, seccomp `-sandbox`, zero host mounts/ports/sudo).
3. Guest isolation attestation (lo-only net, isolated cgroup2, binfmt_misc
   available inside guest only, Tatsu fake sysfs verified).
4. Bounded frame & gesture round-trip over private AF_UNIX virtio-serial:
   - Initial 1404x1872 full frame + baseline checksum
   - Pen stroke ('P') polyline -> dirty-rect update -> exact black ink check +
     zero bleed check outside stroke box
   - Finger tap ('T') on synthetic button -> UI toggle dirty rect verified
   - Hardware events: battery ('B' 42%), USB ('C'), marker ('M'), folio ('S'),
     power key ('K' 116) -> fake sysfs + state & visual updates verified
   - Full-frame resync ('REQ_FULL_FRAME') pixel parity check
5. Clean QMP ACPI shutdown (`system_powerdown` -> guest poweroff -> QEMU rc=0).
6. Zero-orphan teardown audit (PID gone, ephemeral rundir deleted).
"""

from __future__ import annotations

import hashlib
import json
import os
import struct
import sys
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "host"))

from protocol import (  # noqa: E402
    HDR_STRUCT,
    KEY_POWER,
    MAX_FRAME_ZLIB_BYTES,
    MSG_FRAME_RECT,
    MSG_HELLO,
    PEN_ERASER,
    PEN_RANGE,
    PEN_TOUCH,
    PURE_MAGIC,
    PURE_PROTO_VER,
    RECT_HDR_STRUCT,
    SCREEN_H,
    SCREEN_W,
    SW_LID,
    ProtocolError,
    PureSerialClient,
    decode_frame_rect,
    decode_header,
    encode_gesture_record,
)
from pure_kvm import GuestManifest, PureKvmSession  # noqa: E402


def assert_raises(exc_type, fn, label: str) -> None:
    try:
        fn()
    except exc_type as exc:
        print(f"  [PASS] rejected {label}: {exc}")
        return
    raise AssertionError(f"Expected {exc_type.__name__} for {label}, but call succeeded")


def run_protocol_security_tests() -> None:
    print("== 1. Bounded Protocol Security Unit Tests ==")

    # Bad magic
    bad_magic = HDR_STRUCT.pack(b"NOPE", PURE_PROTO_VER, MSG_HELLO, 0, 0)
    assert_raises(ProtocolError, lambda: decode_header(bad_magic), "invalid magic")

    # Unknown / disallowed msg_type (e.g. arbitrary 0x99 exec attempt)
    bad_type = HDR_STRUCT.pack(PURE_MAGIC, PURE_PROTO_VER, 0x99, 0, 4)
    assert_raises(ProtocolError, lambda: decode_header(bad_type), "disallowed msg_type 0x99")

    # Oversized control message (> 4096 B)
    big_hello = HDR_STRUCT.pack(PURE_MAGIC, PURE_PROTO_VER, MSG_HELLO, 0, 8192)
    assert_raises(ProtocolError, lambda: decode_header(big_hello), "oversized MSG_HELLO (8192B)")

    # Oversized compressed frame (> 4 MiB)
    big_frame = HDR_STRUCT.pack(
        PURE_MAGIC, PURE_PROTO_VER, MSG_FRAME_RECT, 0, RECT_HDR_STRUCT.size + MAX_FRAME_ZLIB_BYTES + 1
    )
    assert_raises(ProtocolError, lambda: decode_header(big_frame), "oversized FRAME_RECT (>4MiB)")

    # Out-of-bounds rectangle (x+w > 1404)
    tiny_z = zlib.compress(b"\x00" * (10 * 10 * 4))
    oob_payload = RECT_HDR_STRUCT.pack(1400, 0, 10, 10, len(tiny_z)) + tiny_z
    assert_raises(ProtocolError, lambda: decode_frame_rect(oob_payload), "out-of-bounds rect x+w>1404")

    # Zip bomb: claims 10x10 rect (400 raw bytes) but zlib expands to 2 MiB
    bomb_z = zlib.compress(b"\x00" * (2 * 1024 * 1024), level=9)
    bomb_payload = RECT_HDR_STRUCT.pack(0, 0, 10, 10, len(bomb_z)) + bomb_z
    assert_raises(ProtocolError, lambda: decode_frame_rect(bomb_payload), "zlib zip bomb (2MiB into 400B rect)")

    # Trailing junk after valid zlib stream
    junk_payload = RECT_HDR_STRUCT.pack(0, 0, 10, 10, len(tiny_z) + 4) + tiny_z + b"JUNK"
    assert_raises(ProtocolError, lambda: decode_frame_rect(junk_payload), "trailing bytes after zlib")

    # Disallowed outbound gesture op & out-of-range coordinates
    assert_raises(ProtocolError, lambda: encode_gesture_record("X"), "disallowed gesture op 'X'")
    assert_raises(ProtocolError, lambda: encode_gesture_record("P", 3, 2000, 100), "pen x>1404")
    assert_raises(ProtocolError, lambda: encode_gesture_record("T", 16, -5, 100), "touch x<0")
    assert_raises(ProtocolError, lambda: encode_gesture_record("B", 0, 150, 0), "battery >100%")
    assert_raises(ProtocolError, lambda: encode_gesture_record("P", 3, 100, 100, pressure=5000), "pressure >4095")

    # Resource cap enforcement on PureKvmSession constructor
    dummy_manifest = GuestManifest("/nonexistent", "/nonexistent", "0", "/nonexistent", "/nonexistent")
    assert_raises(ValueError, lambda: PureKvmSession(dummy_manifest, ram_mb=4096, vcpus=2), "ram_mb > 2048 cap")
    assert_raises(ValueError, lambda: PureKvmSession(dummy_manifest, ram_mb=512, vcpus=8), "vcpus > 4 cap")
    # Unpaired virtio-blk image rejected
    assert_raises(
        ValueError,
        lambda: PureKvmSession(dummy_manifest, ram_mb=512, vcpus=2, rootfs_image=Path("/dev/null")),
        "unpaired rootfs_image without seed_image",
    )
    # Non-regular file / symlink virtio-blk image rejected
    import tempfile
    with tempfile.TemporaryDirectory() as td:
        real_f = Path(td) / "real.img"
        real_f.write_bytes(b"")
        sym_f = Path(td) / "sym.img"
        sym_f.symlink_to(real_f)
        assert_raises(
            ValueError,
            lambda: PureKvmSession(dummy_manifest, ram_mb=512, vcpus=2, rootfs_image=sym_f, seed_image=real_f),
            "symlink rootfs_image refused",
        )


def run_live_kvm_selftest(manifest_path: Path) -> None:
    print("== 2. Live Unprivileged KVM Boot & Isolation Audit ==")
    manifest = GuestManifest.from_file(manifest_path)

    # Confirm non-root user and /dev/kvm access
    assert os.geteuid() != 0, "must not run as root"

    t0 = time.monotonic()
    session = PureKvmSession(manifest, ram_mb=512, vcpus=2)
    qemu_pid: int | None = None
    rundir_path: Path | None = None
    client: PureSerialClient | None = None

    try:
        session.start(boot_timeout_s=15.0)
        qemu_pid = session.proc.pid if session.proc else None
        rundir_path = session.rundir
        assert rundir_path is not None and (rundir_path.stat().st_mode & 0o777) == 0o700

        host_audit = session.audit_host_process()
        print("  host_audit:", json.dumps(host_audit))
        assert host_audit["kvm_enabled"] is True, "KVM must be enabled"
        assert host_audit["vm_running"] is True, "VM must be running"
        assert host_audit["has_nic_none"] is True, "-nic none required"
        assert host_audit["has_nodefaults"] is True, "-nodefaults required"
        assert host_audit["has_sandbox"] is True, "-sandbox required"
        assert host_audit["has_host_mounts"] is False, "zero host mounts allowed"
        assert host_audit["inet_sockets_owned"] == 0, f"QEMU owns TCP/UDP sockets: {host_audit['inet_sockets_owned']}"
        assert host_audit["ram_arg"] == "512M"
        assert host_audit["smp_arg"] == "2"
        assert host_audit["kvm_fd_open"] is True
        assert "Seccomp:\t2" in host_audit["seccomp_line"], f"expected SECCOMP_MODE_FILTER, got {host_audit['seccomp_line']!r}"
        assert (session.qmp_sock.stat().st_mode & 0o077) == 0, "qmp.sock must be private (0700/0600)"
        assert (session.pure_sock.stat().st_mode & 0o077) == 0, "pure.sock must be private (0700/0600)"
        print(f"  [PASS] unprivileged KVM booted (pid={qemu_pid}, seccomp filter active, -nic none, 0 inet sockets, 512M/2vCPU)")

        print("== 3. Virtio-Serial Handshake & Guest Isolation Attestation ==")
        assert session.pure_sock is not None
        client = PureSerialClient(str(session.pure_sock), timeout=15.0)
        client.connect()
        hello, init_rect = client.handshake(deadline_s=15.0)
        boot_elapsed = time.monotonic() - t0
        print(f"  guest_hello ({boot_elapsed:.2f}s):", json.dumps(hello))

        assert hello["protocol"] == 1
        assert hello["model"] == "reMarkable Tatsu"
        assert hello["width"] == SCREEN_W and hello["height"] == SCREEN_H
        assert hello["dpi"] == 226 and hello["bpp"] == 24
        assert hello["net_ifaces"] == ["lo"], f"expected lo-only net_ifaces, got {hello['net_ifaces']}"
        assert hello["vcpus"] == 2
        assert 128_000 <= hello["mem_total_kib"] <= 524_288, f"unexpected MemTotal: {hello['mem_total_kib']}"
        assert hello["cgroup_isolated"] is True
        assert hello["binfmt_misc_ready"] is True
        assert hello["fake_sysfs_ok"] is True
        assert (init_rect.x, init_rect.y, init_rect.w, init_rect.h) == (0, 0, SCREEN_W, SCREEN_H)
        print(f"  [PASS] guest isolation verified (lo-only, cgroup2 isolated, binfmt_misc ready, initial frame zlen={init_rect.compressed_len}B)")

        # Liveness PING/PONG
        nonce = b"pure-kvm-ping-nonce-01"
        pong = client.ping(nonce)
        assert pong == nonce
        print("  [PASS] PING/PONG verified over private AF_UNIX virtio-serial")

        print("== 4. Bounded Frame & Gesture Exchange ==")
        # Verify canvas region is clean paper white before pen stroke
        dark_before = client.fb.count_dark_pixels(400, 500, 1000, 700)
        assert dark_before == 0, f"expected 0 dark pixels in stroke region before drawing, got {dark_before}"

        # Draw a diagonal pen stroke from (500, 550) -> (900, 650) using ppemu 'P' records
        client.send_gesture("P", PEN_RANGE, 500, 550, pressure=0)
        stroke_rects = 0
        for step in range(9):
            px = 500 + step * 50
            py = 550 + step * 12.5
            ack, rects = client.send_gesture("P", PEN_RANGE | PEN_TOUCH, px, py, pressure=2500)
            assert ack["op"] == "P" and ack["touching"] is True
            stroke_rects += len(rects)
        client.send_gesture("P", PEN_RANGE, 900, 650, pressure=0)
        client.send_gesture("P", 0, 900, 650, pressure=0)

        dark_after = client.fb.count_dark_pixels(480, 530, 920, 670)
        dark_unrelated = client.fb.count_dark_pixels(100, 900, 350, 1150)
        assert stroke_rects >= 1, "expected at least one dirty FRAME_RECT for pen stroke"
        assert dark_after > 500, f"expected black ink pixels along pen stroke, got {dark_after}"
        assert dark_unrelated == 0, f"unexpected ink bleed in unrelated canvas area: {dark_unrelated}"
        # Spot-check exact midpoint pixel (700, 600) is pure black
        assert client.fb.pixel_rgb(700, 600) == (0, 0, 0), f"midpoint pixel was {client.fb.pixel_rgb(700, 600)}"
        print(f"  [PASS] pen stroke ('P'): {stroke_rects} dirty rects, {dark_after} dark pixels landed, 0 bleed")

        # Erase small segment with PEN_ERASER and verify pixel returns to paper white
        client.send_gesture("P", PEN_RANGE | PEN_TOUCH | PEN_ERASER, 700, 600, pressure=3200)
        client.send_gesture("P", 0, 700, 600, pressure=0)
        assert client.fb.pixel_rgb(700, 600) == (0xFA, 0xFA, 0xF8), "eraser did not clear midpoint"
        print("  [PASS] pen eraser ('P' + PEN_ERASER) cleared targeted pixels cleanly")

        # Tap synthetic InkBot button at (1240, 1725) -> toggles button fill from light to dark
        btn_before = client.fb.pixel_rgb(1240, 1725)
        ack_t_down, rects_t = client.send_gesture("T", 16, 1240, 1725)
        client.send_gesture("T", 0, 1240, 1725)
        btn_after = client.fb.pixel_rgb(1240, 1725)
        assert ack_t_down["ui_button_toggled"] is True
        assert len(rects_t) >= 1
        assert btn_before == (0xEC, 0xEC, 0xE8) and btn_after == (0x20, 0x20, 0x20)
        print(f"  [PASS] touch tap ('T'): button toggled {btn_before} -> {btn_after}")

        # Hardware events: Battery 42%, USB connect, Marker dock, Folio close, Power key
        ack_b, rects_b = client.send_gesture("B", 0, 42, 0)
        ack_c, rects_c = client.send_gesture("C", 1, 0, 0)
        ack_m, _ = client.send_gesture("M", 1, 0, 0)
        ack_s, _ = client.send_gesture("S", 1, SW_LID, 0)
        ack_k, rects_k = client.send_gesture("K", 1, KEY_POWER, 0)
        client.send_gesture("K", 0, KEY_POWER, 0)

        assert ack_b["battery"] == 42 and len(rects_b) >= 1
        assert ack_c["usb_connected"] is True and len(rects_c) >= 1
        assert ack_m["marker_docked"] is True
        assert ack_s["folio_closed"] is True
        assert ack_k["power_sleep"] is True and len(rects_k) >= 1

        state = client.get_state()
        print("  guest_state:", json.dumps(state))
        assert state["battery"] == 42 and state["battery_sysfs"] == "42"
        assert state["usb_connected"] is True
        assert state["marker_docked"] is True
        assert state["folio_closed"] is True
        assert state["power_sleep"] is True
        assert state["ui_button_toggled"] is True
        assert state["net_ifaces"] == ["lo"]
        print("  [PASS] hardware events ('B','C','M','S','K') updated in-guest fake sysfs + framebuffer")

        # Full-frame resync parity check + PNG encode check
        digest_before = hashlib.sha256(client.fb.data).hexdigest()
        full_rect = client.request_full_frame()
        digest_after = hashlib.sha256(client.fb.data).hexdigest()
        assert (full_rect.w, full_rect.h) == (SCREEN_W, SCREEN_H)
        assert digest_before == digest_after, "dirty-rect framebuffer diverged from full-frame resync!"
        png_bytes = client.fb.encode_png(scale=2)
        assert png_bytes.startswith(b"\x89PNG\r\n\x1a\n") and len(png_bytes) > 500
        print(f"  [PASS] full-frame resync parity 100% match (sha256={digest_after[:16]}..., 1/2x PNG={len(png_bytes)}B)")

        client.close()
        client = None

        print("== 5. Clean QMP ACPI Shutdown & Teardown Audit ==")
        td = session.shutdown_clean(timeout_s=10.0)
        print("  teardown:", json.dumps(td))
        assert td["acpi_clean"] is True, f"expected clean ACPI QMP shutdown, got {td}"
        assert td["exit_code"] == 0
        assert "SHUTDOWN" in td["qmp_events"], f"expected QMP SHUTDOWN event, got {td['qmp_events']}"
        assert td["rundir_removed"] is True
        assert "ACPI/signal powerdown received" in session.last_console_text
        print("  [PASS] QMP system_powerdown triggered guest ACPI shutdown -> QEMU exit 0 (zero fallback kills)")

    except Exception:
        td = session.shutdown_clean(timeout_s=5.0)
        print("  [DEBUG] teardown on failure:", json.dumps(td), file=sys.stderr)
        if session.last_console_text:
            print("  [DEBUG] guest console.log:\n" + session.last_console_text, file=sys.stderr)
        raise
    finally:
        if client is not None:
            client.close()
        # Ensure teardown even on test failure
        if session.proc is not None and session.proc.poll() is None:
            session.shutdown_clean(timeout_s=5.0)
        elif session.rundir is not None and session.rundir.exists():
            session.shutdown_clean(timeout_s=2.0)

    print("== 6. Zero-Orphan Host Verification ==")
    assert qemu_pid is not None
    assert not Path(f"/proc/{qemu_pid}").exists(), f"QEMU pid {qemu_pid} still exists!"
    assert rundir_path is not None and not rundir_path.exists(), f"rundir {rundir_path} still exists!"
    print(f"  [PASS] pid={qemu_pid} gone, ephemeral rundir {rundir_path} completely removed")


def main() -> int:
    manifest_path = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "result/share/pure-kvm/manifest.json"
    if not manifest_path.exists():
        print(f"ERROR: manifest not found at {manifest_path} (run `nix-build` first)", file=sys.stderr)
        return 2
    run_protocol_security_tests()
    run_live_kvm_selftest(manifest_path)
    print("\nALL PAPER PURE KVM HARNESS SELF-TESTS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
