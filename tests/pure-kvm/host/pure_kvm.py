"""Unprivileged KVM/QEMU lifecycle & QMP controller for Paper Pure harness.

Security & fleet invariants:
- Strictly unprivileged: refuses to run as UID 0; zero sudo, zero containers,
  zero host bridges, zero host cgroups, zero host filesystem mounts.
- Zero network: `-nic none` + `-nodefaults`, zero listening TCP/UDP ports.
- Hard resource caps: RAM <= 2048 MiB (default 512 MiB), vCPUs <= 4 (default 2).
- Optional virtio-blk images (`rootfs_image`, `seed_image`) are strictly
  regular files (no symlinks) attached `format=raw,readonly=on`.
- QEMU seccomp sandbox enabled (`-sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny`).
- Private `0700` ephemeral runtime directory cleaned up unconditionally on exit.
- Clean ACPI shutdown via QMP `system_powerdown` with verified zero-orphan teardown.
"""

from __future__ import annotations

import json
import os
import shutil
import signal
import socket
import subprocess
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

MAX_RAM_MB = 2048
MAX_VCPUS = 4
DEFAULT_RAM_MB = 512
DEFAULT_VCPUS = 2


class QmpClient:
    """Minimal synchronous QMP client over a private host AF_UNIX socket."""

    def __init__(self, sock_path: Path, timeout: float = 10.0) -> None:
        self.sock_path = sock_path
        self.timeout = timeout
        self.sock: socket.socket | None = None
        self._buf = bytearray()
        self.events: list[dict[str, Any]] = []
        self.greeting: dict[str, Any] = {}

    def connect(self, deadline_s: float = 10.0) -> None:
        end = time.monotonic() + deadline_s
        last_err: Exception | None = None
        while time.monotonic() < end:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(self.timeout)
            try:
                s.connect(str(self.sock_path))
                self.sock = s
                self._buf.clear()
                self.greeting = self._read_msg()
                self.execute("qmp_capabilities")
                return
            except OSError as exc:
                s.close()
                last_err = exc
                time.sleep(0.05)
        raise TimeoutError(f"failed to connect QMP at {self.sock_path}: {last_err}")

    def _read_msg(self) -> dict[str, Any]:
        assert self.sock is not None
        while True:
            nl = self._buf.find(b"\n")
            if nl != -1:
                line = bytes(self._buf[: nl + 1])
                del self._buf[: nl + 1]
                return json.loads(line.decode("utf-8"))
            if len(self._buf) >= 65536:
                raise ValueError("QMP line exceeds 65536 bytes")
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError("QMP socket closed")
            self._buf.extend(chunk)

    def execute(self, command: str, arguments: dict[str, Any] | None = None) -> dict[str, Any]:
        assert self.sock is not None
        req: dict[str, Any] = {"execute": command}
        if arguments:
            req["arguments"] = arguments
        self.sock.sendall((json.dumps(req) + "\n").encode("utf-8"))
        while True:
            msg = self._read_msg()
            if "event" in msg:
                self.events.append(msg)
                continue
            if "error" in msg:
                raise RuntimeError(f"QMP {command} error: {msg['error']}")
            return msg.get("return", {})

    def drain_events(self, wait_s: float = 0.0) -> list[dict[str, Any]]:
        assert self.sock is not None
        end = time.monotonic() + wait_s
        old_to = self.sock.gettimeout()
        try:
            while True:
                rem = max(0.02, end - time.monotonic())
                self.sock.settimeout(rem)
                try:
                    msg = self._read_msg()
                    if "event" in msg:
                        self.events.append(msg)
                except (socket.timeout, EOFError):
                    break
                if time.monotonic() >= end:
                    break
        finally:
            self.sock.settimeout(old_to)
        return list(self.events)

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.close()
            finally:
                self.sock = None
                self._buf.clear()


@dataclass(frozen=True)
class GuestManifest:
    qemu_bin: str
    kernel_bzimage: str
    kernel_version: str
    initrd: str
    python3: str

    @classmethod
    def from_file(cls, path: Path) -> "GuestManifest":
        data = json.loads(path.read_text(encoding="utf-8"))
        return cls(
            qemu_bin=data["qemu_bin"],
            kernel_bzimage=data["kernel_bzimage"],
            kernel_version=data["kernel_version"],
            initrd=data["initrd"],
            python3=data["python3"],
        )


def _validate_ro_image(path: Path | None, label: str) -> Path | None:
    if path is None:
        return None
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"{label} must be a regular file (no symlinks): {path}")
    if "," in str(path):
        raise ValueError(f"{label} path must not contain commas: {path}")
    if not os.access(path, os.R_OK):
        raise PermissionError(f"{label} is not readable: {path}")
    return path.resolve()


class PureKvmSession:
    """Manages one disposable, unprivileged KVM guest run and guarantees teardown."""

    def __init__(
        self,
        manifest: GuestManifest,
        ram_mb: int = DEFAULT_RAM_MB,
        vcpus: int = DEFAULT_VCPUS,
        sandbox_resourcecontrol: str = "deny",
        rootfs_image: Path | None = None,
        seed_image: Path | None = None,
    ) -> None:
        if os.geteuid() == 0:
            raise PermissionError("Refusing to run as root/sudo; harness must run unprivileged")
        if not (128 <= ram_mb <= MAX_RAM_MB):
            raise ValueError(f"ram_mb={ram_mb} outside allowed bounds 128..{MAX_RAM_MB}")
        if not (1 <= vcpus <= MAX_VCPUS):
            raise ValueError(f"vcpus={vcpus} outside allowed bounds 1..{MAX_VCPUS}")
        if not os.access("/dev/kvm", os.R_OK | os.W_OK):
            raise PermissionError("/dev/kvm is not read/write accessible to current unprivileged user")
        if (rootfs_image is None) != (seed_image is None):
            raise ValueError("rootfs_image and seed_image must either both be set or both be None")

        self.manifest = manifest
        self.ram_mb = ram_mb
        self.vcpus = vcpus
        self.sandbox_resourcecontrol = sandbox_resourcecontrol
        self.rootfs_image = _validate_ro_image(rootfs_image, "rootfs_image")
        self.seed_image = _validate_ro_image(seed_image, "seed_image")

        self.rundir: Path | None = None
        self.qmp_sock: Path | None = None
        self.pure_sock: Path | None = None
        self.console_log: Path | None = None
        self.proc: subprocess.Popen[bytes] | None = None
        self.qmp: QmpClient | None = None
        self.cmdline: list[str] = []
        self.last_console_text: str = ""
        self.last_exit_code: int | None = None
        self.shutdown_events: list[dict[str, Any]] = []

    def build_cmdline(self) -> list[str]:
        assert self.qmp_sock is not None
        assert self.pure_sock is not None
        assert self.console_log is not None

        sandbox_opt = (
            "on,obsolete=deny,elevateprivileges=deny,spawn=deny,"
            f"resourcecontrol={self.sandbox_resourcecontrol}"
        )
        cmd = [
            self.manifest.qemu_bin,
            "-name", "inkbot-pure-kvm",
            "-machine", "q35,accel=kvm,usb=off,vmport=off,dump-guest-core=off",
            "-cpu", "host",
            "-smp", str(self.vcpus),
            "-m", f"{self.ram_mb}M",
            "-nic", "none",
            "-nographic",
            "-display", "none",
            "-vga", "none",
            "-audio", "none",
            "-no-user-config",
            "-nodefaults",
            "-no-reboot",
            "-sandbox", sandbox_opt,
            "-kernel", self.manifest.kernel_bzimage,
            "-initrd", self.manifest.initrd,
            "-append", "console=ttyS0 panic=1 quiet rdinit=/init",
            "-chardev", f"file,id=con0,path={self.console_log}",
            "-device", "isa-serial,chardev=con0",
            "-chardev", f"socket,id=qmp0,path={self.qmp_sock},server=on,wait=off",
            "-object", "monitor-qmp,id=mon0,chardev=qmp0",
            "-chardev", f"socket,id=pure0,path={self.pure_sock},server=on,wait=off",
            "-device", "virtio-serial-pci,id=vser0",
            "-device", "virtserialport,bus=vser0.0,chardev=pure0,name=org.inkbot.pure.v1",
        ]
        if self.rootfs_image is not None and self.seed_image is not None:
            cmd.extend([
                "-drive", f"file={self.rootfs_image},if=virtio,format=raw,readonly=on",
                "-drive", f"file={self.seed_image},if=virtio,format=raw,readonly=on",
            ])
        return cmd

    def start(self, boot_timeout_s: float = 15.0) -> None:
        rundir = Path(tempfile.mkdtemp(prefix="inkbot-pure-kvm-run."))
        os.chmod(rundir, 0o700)
        self.rundir = rundir
        self.qmp_sock = rundir / "qmp.sock"
        self.pure_sock = rundir / "pure.sock"
        self.console_log = rundir / "console.log"
        self.cmdline = self.build_cmdline()

        old_umask = os.umask(0o077)
        try:
            self.proc = subprocess.Popen(
                self.cmdline,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                close_fds=True,
            )
        finally:
            os.umask(old_umask)

        self.qmp = QmpClient(self.qmp_sock, timeout=boot_timeout_s)
        try:
            self.qmp.connect(deadline_s=boot_timeout_s)
        except Exception:
            if self.proc.poll() is not None:
                _, err = self.proc.communicate(timeout=2)
                raise RuntimeError(
                    f"QEMU exited prematurely rc={self.proc.returncode}: {err.decode('utf-8', 'replace')}"
                )
            raise

        end = time.monotonic() + boot_timeout_s
        while not self.pure_sock.exists():
            if self.proc.poll() is not None:
                _, err = self.proc.communicate(timeout=2)
                raise RuntimeError(f"QEMU exited before pure.sock ready: {err.decode('utf-8', 'replace')}")
            if time.monotonic() >= end:
                raise TimeoutError(f"pure.sock did not appear at {self.pure_sock}")
            time.sleep(0.05)

    def read_console(self) -> str:
        if self.console_log is not None and self.console_log.exists():
            return self.console_log.read_text(encoding="utf-8", errors="replace")
        return ""

    def audit_host_process(self) -> dict[str, Any]:
        """Inspect live /proc/<pid> of QEMU to verify strict isolation invariants."""
        assert self.proc is not None
        assert self.qmp is not None
        pid = self.proc.pid
        kvm_info = self.qmp.execute("query-kvm")
        status_info = self.qmp.execute("query-status")
        cmdline_raw = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\x00")
        argv = [a.decode("utf-8", "replace") for a in cmdline_raw if a]
        status_txt = Path(f"/proc/{pid}/status").read_text(encoding="utf-8")
        uid_line = next((l for l in status_txt.splitlines() if l.startswith("Uid:")), "")
        seccomp_line = next((l for l in status_txt.splitlines() if l.startswith("Seccomp:")), "")
        seccomp_filters = next((l for l in status_txt.splitlines() if l.startswith("Seccomp_filters:")), "")

        fd_targets = []
        sock_inodes: set[str] = set()
        for entry in Path(f"/proc/{pid}/fd").iterdir():
            try:
                target = os.readlink(entry)
                fd_targets.append(target)
                if target.startswith("socket:[") and target.endswith("]"):
                    sock_inodes.add(target[8:-1])
            except OSError:
                pass

        inet_sock_matches = 0
        for proc_net in ("tcp", "tcp6", "udp", "udp6"):
            net_path = Path(f"/proc/{pid}/net/{proc_net}")
            if not net_path.exists():
                continue
            for line in net_path.read_text(encoding="utf-8").splitlines()[1:]:
                cols = line.split()
                if len(cols) >= 10 and cols[9] in sock_inodes:
                    inet_sock_matches += 1

        drives = [argv[i + 1] for i, a in enumerate(argv) if a == "-drive" and i + 1 < len(argv)]
        all_drives_ro = all("readonly=on" in d and "format=raw" in d for d in drives)

        return {
            "pid": pid,
            "kvm_enabled": bool(kvm_info.get("enabled")),
            "kvm_present": bool(kvm_info.get("present")),
            "vm_status": status_info.get("status"),
            "vm_running": bool(status_info.get("running")),
            "uid_line": uid_line,
            "seccomp_line": seccomp_line,
            "seccomp_filters": seccomp_filters,
            "has_nic_none": "-nic" in argv and argv[argv.index("-nic") + 1] == "none",
            "has_nodefaults": "-nodefaults" in argv,
            "has_sandbox": "-sandbox" in argv,
            "has_host_mounts": any(f in argv for f in ("-virtfs", "-fsdev", "virtio-9p-pci", "vhost-user-fs-pci")),
            "inet_sockets_owned": inet_sock_matches,
            "ram_arg": argv[argv.index("-m") + 1] if "-m" in argv else None,
            "smp_arg": argv[argv.index("-smp") + 1] if "-smp" in argv else None,
            "kvm_fd_open": any("/dev/kvm" in t for t in fd_targets),
            "ro_virtio_drives": len(drives),
            "all_drives_ro": all_drives_ro,
        }

    def shutdown_clean(self, timeout_s: float = 15.0) -> dict[str, Any]:
        """Request clean ACPI guest shutdown via QMP system_powerdown, then verify exit."""
        used_fallback = None
        if self.proc is not None and self.proc.poll() is None:
            if self.qmp is not None:
                try:
                    self.qmp.execute("system_powerdown")
                    end = time.monotonic() + timeout_s
                    while self.proc.poll() is None and time.monotonic() < end:
                        self.qmp.drain_events(wait_s=0.1)
                        time.sleep(0.05)
                    self.shutdown_events = list(self.qmp.events)
                except Exception:
                    pass

            if self.proc.poll() is None and self.qmp is not None:
                used_fallback = "qmp_quit"
                try:
                    self.qmp.execute("quit")
                    self.proc.wait(timeout=3.0)
                except Exception:
                    pass

            if self.proc.poll() is None:
                used_fallback = "sigterm"
                self.proc.send_signal(signal.SIGTERM)
                try:
                    self.proc.wait(timeout=3.0)
                except subprocess.TimeoutExpired:
                    used_fallback = "sigkill"
                    self.proc.kill()
                    self.proc.wait(timeout=3.0)

        if self.qmp is not None:
            self.qmp.close()
            self.qmp = None

        stderr_text = ""
        if self.proc is not None:
            try:
                _, err = self.proc.communicate(timeout=2.0)
                stderr_text = err.decode("utf-8", "replace")
            except Exception:
                pass
            self.last_exit_code = self.proc.returncode

        if self.console_log is not None and self.console_log.exists():
            self.last_console_text = self.console_log.read_text(encoding="utf-8", errors="replace")

        rundir_removed = False
        old_rundir = str(self.rundir) if self.rundir else None
        if self.rundir is not None and self.rundir.exists():
            shutil.rmtree(self.rundir, ignore_errors=False)
            rundir_removed = not self.rundir.exists()

        return {
            "exit_code": self.last_exit_code,
            "acpi_clean": used_fallback is None and self.last_exit_code == 0,
            "fallback": used_fallback,
            "qmp_events": [e.get("event") for e in self.shutdown_events],
            "rundir": old_rundir,
            "rundir_removed": rundir_removed,
            "qemu_stderr": stderr_text.strip(),
        }

    def __enter__(self) -> "PureKvmSession":
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.shutdown_clean()
