#!/usr/bin/env python3
"""End-to-end unprivileged KVM verification for real Paper Pure (Tatsu) + InkBot offline demo."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import socket
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "host"))

from protocol import (  # noqa: E402
    MSG_ACTIVITY,
    MSG_ERROR,
    MSG_FRAME_RECT,
    MSG_GET_STATE,
    MSG_HELLO,
    MSG_HELLO_REQ,
    MSG_STATE,
    PEN_RANGE,
    PEN_TOUCH,
    SCREEN_H,
    SCREEN_W,
    PureSerialClient,
)
from pure_kvm import GuestManifest, PureKvmSession  # noqa: E402


def drain_until_idle(
    client: PureSerialClient,
    idle_s: float = 4.5,
    timeout_s: float = 60.0,
    min_wait_s: float = 1.8,
) -> dict[str, int]:
    assert client.sock is not None
    start = time.monotonic()
    last_ev = start
    rects = 0
    acts = 0
    old_to = client.sock.gettimeout()
    client.sock.settimeout(0.25)
    try:
        while True:
            now = time.monotonic()
            if now - start >= timeout_s:
                break
            if now - start >= min_wait_s and now - last_ev >= idle_s:
                break
            try:
                mtype, _ = client.recv_one()
                if mtype == MSG_FRAME_RECT:
                    rects += 1
                    last_ev = time.monotonic()
                elif mtype == MSG_ACTIVITY:
                    acts += 1
                    last_ev = time.monotonic()
            except socket.timeout:
                continue
    finally:
        client.sock.settimeout(old_to)
    return {"rects": rects, "activity": acts, "elapsed_ms": int((time.monotonic() - start) * 1000)}


def get_state_draining(client: PureSerialClient) -> dict:
    assert client.sock is not None
    client._send(MSG_GET_STATE)
    while True:
        mtype, data = client.recv_one()
        if mtype == MSG_STATE:
            return data
        if mtype == MSG_ERROR:
            raise RuntimeError(f"guest error on GET_STATE: {data}")


def tap(client: PureSerialClient, x: float, y: float, hold_s: float = 0.08, idle_s: float = 4.0) -> dict:
    client.send_gesture("T", flags=16, x=x, y=y)
    time.sleep(hold_s)
    client.send_gesture("T", flags=0, x=x, y=y)
    return drain_until_idle(client, idle_s=idle_s, timeout_s=45.0, min_wait_s=1.5)


def draw_stroke(client: PureSerialClient, points: list[tuple[float, float]], pressure: int = 2600) -> dict:
    x0, y0 = points[0]
    client.send_gesture("P", flags=PEN_RANGE, x=x0, y=y0, pressure=0)
    time.sleep(0.03)
    for x, y in points:
        client.send_gesture("P", flags=PEN_RANGE | PEN_TOUCH, x=x, y=y, pressure=pressure)
        time.sleep(0.025)
    xl, yl = points[-1]
    client.send_gesture("P", flags=PEN_RANGE, x=xl, y=yl, pressure=0)
    time.sleep(0.03)
    client.send_gesture("P", flags=0, x=xl, y=yl, pressure=0)
    return drain_until_idle(client, idle_s=4.5, timeout_s=45.0, min_wait_s=2.0)


def find_inkbot_launcher(client: PureSerialClient) -> tuple[int, int] | None:
    """Locate the InkBot launcher icon on native 1404x1872 portrait Paper Pure."""
    slot = 112
    y = slot + 7 + 48
    target = None
    for x in (SCREEN_W - slot // 2, SCREEN_W - (3 * slot) // 2):
        outer = client.fb.count_dark_pixels(x - 36, y - 26, x + 36, y + 22, threshold=120)
        tail = client.fb.count_dark_pixels(x - 28, y + 30, x - 22, y + 35, threshold=120)
        center = client.fb.count_dark_pixels(x - 25, y - 18, x + 25, y + 11, threshold=120)
        if outer >= 1200 and tail >= 8 and 200 <= center <= 1300:
            if target is not None:
                return None
            target = (x, y)
    return target


def maybe_save_png(client: PureSerialClient, out_dir: Path | None, name: str) -> None:
    if out_dir is None:
        return
    out_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(out_dir, 0o700)
    out = out_dir / name
    png = client.fb.encode_png(scale=1)
    out.write_bytes(png)
    os.chmod(out, 0o600)
    print(f"  [PNG] saved {out} ({len(png)} B, 1404x1872)", flush=True)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--manifest", type=Path, required=True)
    ap.add_argument("--rootfs", type=Path, required=True)
    ap.add_argument("--seed", type=Path, required=True)
    ap.add_argument("--ram-mb", type=int, default=2048)
    ap.add_argument("--vcpus", type=int, default=4)
    ap.add_argument("--screenshots-dir", type=Path, default=None,
                    help="Optional private 0700 directory for local visual review PNGs (never commit)")
    args = ap.parse_args()

    manifest = GuestManifest.from_file(args.manifest)
    session = PureKvmSession(
        manifest,
        ram_mb=args.ram_mb,
        vcpus=args.vcpus,
        rootfs_image=args.rootfs,
        seed_image=args.seed,
    )
    client: PureSerialClient | None = None
    t0 = time.monotonic()

    try:
        session.start(boot_timeout_s=20.0)
        audit = session.audit_host_process()
        print("  host_audit:", json.dumps(audit), flush=True)
        assert audit["kvm_enabled"] is True
        assert audit["vm_running"] is True
        assert audit["kvm_fd_open"] is True
        assert audit["seccomp_line"].endswith("\t2")
        assert audit["has_nic_none"] is True
        assert audit["has_nodefaults"] is True
        assert audit["has_sandbox"] is True
        assert audit["has_host_mounts"] is False
        assert audit["inet_sockets_owned"] == 0
        assert audit["ro_virtio_drives"] == 2
        assert audit["all_drives_ro"] is True
        assert not audit["uid_line"].startswith("Uid:\t0\t")

        assert session.pure_sock is not None
        client = PureSerialClient(str(session.pure_sock), timeout=30.0)
        client.connect()

        hello = None
        assert client.sock is not None
        client.sock.settimeout(1.0)
        end = time.monotonic() + 20.0
        while time.monotonic() < end:
            client._send(MSG_HELLO_REQ)
            try:
                mtype, data = client.recv_one()
                if mtype == MSG_HELLO:
                    hello = data
                    break
            except socket.timeout:
                continue
        assert hello is not None, "did not receive MSG_HELLO"
        client.sock.settimeout(30.0)
        assert hello["mode"] == "tatsu"
        assert hello["model"] == "reMarkable Tatsu"
        assert hello["net_ifaces"] == ["lo"]
        assert hello["cgroup_isolated"] is True
        assert hello["binfmt_misc_ready"] is True
        assert hello["fake_sysfs_ok"] is True
        assert client.ping(b"tatsu-kvm-nonce") == b"tatsu-kvm-nonce"

        last_status = ""
        boot_deadline = time.monotonic() + 420.0
        while time.monotonic() < boot_deadline:
            if session.proc and session.proc.poll() is not None:
                raise RuntimeError(f"QEMU exited prematurely rc={session.proc.returncode}")
            st = get_state_draining(client)
            bs = st.get("boot_status", "")
            if bs != last_status or st.get("display_connected"):
                print(
                    f"  [+{time.monotonic()-t0:6.1f}s] status={bs!r} disp={st['display_connected']} "
                    f"frames={st['frames_relayed']} fb_rects={client.fb.rect_count}",
                    flush=True,
                )
                last_status = bs
            if "error_" in bs:
                raise RuntimeError(f"guest boot failed: {bs}")
            if st["display_connected"] and client.fb.rect_count > 0:
                break
            drain_until_idle(client, idle_s=3.0, timeout_s=3.5, min_wait_s=0.5)
        else:
            raise TimeoutError(f"timed out waiting for Tatsu xochitl; last_status={last_status}")

        drain_until_idle(client, idle_s=5.5, timeout_s=90.0, min_wait_s=3.5)
        client.request_full_frame()

        # Open a new synthetic notebook: "+" -> "Notebook" -> "Create"
        tap(client, 700, 1716)
        tap(client, 644, 1324, idle_s=5.0)
        tap(client, 1326, 56, idle_s=5.0)
        drain_until_idle(client, idle_s=5.0, timeout_s=45.0, min_wait_s=2.5)
        client.request_full_frame()

        # Draw a pen stroke on the exposed left notebook area
        before_dark = client.fb.count_dark_pixels(160, 1200, 560, 1520, threshold=120)
        pts = [
            (200, 1300), (240, 1260), (280, 1340), (320, 1260),
            (360, 1380), (400, 1280), (440, 1420), (480, 1320), (520, 1440),
        ]
        draw_stroke(client, pts)
        after_dark = client.fb.count_dark_pixels(160, 1200, 560, 1520, threshold=120)
        assert after_dark - before_dark > 50, f"expected visible pen stroke, delta={after_dark - before_dark}"
        client.request_full_frame()
        maybe_save_png(client, args.screenshots_dir, "tatsu_01_notebook_ink.png")

        launcher = find_inkbot_launcher(client)
        assert launcher is not None, "InkBot launcher not detected in open notebook"

        # Open InkBot panel, type "hi", switch to Ink, draw stroke, Send
        tap(client, launcher[0], launcher[1], idle_s=5.0)
        drain_until_idle(client, idle_s=4.5, timeout_s=45.0, min_wait_s=2.0)
        tap(client, 1048, 1564, idle_s=3.0)  # 'h'
        tap(client, 1194, 1489, idle_s=3.0)  # 'i'
        tap(client, 1011, 1804, idle_s=4.0)  # Ink tab
        pad_before = client.fb.count_dark_pixels(720, 1400, 1300, 1700, threshold=120)
        ink_pts = [(780 + i * 38, 1500 + (35 if i % 2 else -35)) for i in range(11)]
        draw_stroke(client, ink_pts)
        pad_after = client.fb.count_dark_pixels(720, 1400, 1300, 1700, threshold=120)
        assert pad_after - pad_before > 100, f"expected Ink pad stroke, delta={pad_after - pad_before}"
        client.request_full_frame()
        maybe_save_png(client, args.screenshots_dir, "tatsu_02_inkbot_ink_pad.png")

        tap(client, 1304, 1804, idle_s=5.5)  # Send
        drain_until_idle(client, idle_s=5.0, timeout_s=45.0, min_wait_s=2.5)
        client.request_full_frame()
        maybe_save_png(client, args.screenshots_dir, "tatsu_03_inkbot_demo_reply.png")

        exposed_dark = client.fb.count_dark_pixels(160, 1200, 560, 1520, threshold=120)
        assert exposed_dark > 50, "exposed notebook pen stroke disappeared"

        d_before = hashlib.sha256(client.fb.data).hexdigest()
        client.request_full_frame()
        d_after = hashlib.sha256(client.fb.data).hexdigest()
        assert d_before == d_after, "full-frame resync mismatch"

        client.close()
        client = None

        td = session.shutdown_clean(timeout_s=20.0)
        print("  teardown:", json.dumps(td), flush=True)
        assert td["acpi_clean"] is True
        assert td["exit_code"] == 0
        assert "SHUTDOWN" in td["qmp_events"]
        assert td["rundir_removed"] is True
        print(f"PASS: Paper Pure (Tatsu) + InkBot offline demo verified in {time.monotonic()-t0:.1f}s")
        return 0
    finally:
        if client is not None:
            client.close()
        if session.proc is not None and session.proc.poll() is None:
            session.shutdown_clean(timeout_s=15.0)
        elif session.rundir is not None and session.rundir.exists():
            session.shutdown_clean(timeout_s=2.0)


if __name__ == "__main__":
    raise SystemExit(main())
