#!/bin/sh
# PID 1 init inside the disposable, unprivileged Paper Pure KVM guest.
# Owns its own kernel, cgroup v2, binfmt_misc, tmpfs, and fake Tatsu sysfs —
# zero host cgroups, zero host mounts, zero network interfaces besides lo.

export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /run /tmp /sys/fs/cgroup
mount -t tmpfs -o mode=0755,nodev,nosuid tmpfs /run
mount -t tmpfs -o mode=1777,nodev,nosuid tmpfs /tmp

# Guest-private cgroup v2 hierarchy (never touches host /sys/fs/cgroup!)
mount -t cgroup2 none /sys/fs/cgroup 2>/dev/null || true

# Guest-private binfmt_misc (for future in-guest qemu-aarch64 Tatsu rootfs)
mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true

# Bring up loopback ONLY (QEMU runs with -nic none; zero external NICs exist)
ip link set lo up 2>/dev/null || ifconfig lo 127.0.0.1 up 2>/dev/null || true

# Load decompressed virtio-serial + ACPI tiny-power-button + overlayfs modules
# tiny_power_button.power_signal=12 -> sends SIGUSR2 directly to PID 1 on QMP system_powerdown
for mod in \
  virtio_ring.ko \
  virtio.ko \
  virtio_pci_legacy_dev.ko \
  virtio_pci_modern_dev.ko \
  virtio_pci.ko \
  virtio_console.ko \
  overlay.ko; do
  if [ -f "/lib/modules/$mod" ]; then
    insmod "/lib/modules/$mod" || echo "[init] WARN: insmod $mod failed"
  fi
done
if [ -f /lib/modules/tiny-power-button.ko ]; then
  insmod /lib/modules/tiny-power-button.ko power_signal=12 || echo "[init] WARN: insmod tiny-power-button failed"
fi

# Populate writable Tatsu synthetic fake hardware tree in guest tmpfs
mkdir -p /run/rmemu/hw
cp -a /opt/rmemu/root/sys /run/rmemu/hw/

# Resolve /dev/virtio-ports/org.inkbot.pure.v1 symlink from sysfs (no udevd needed)
mkdir -p /dev/virtio-ports
PORT_DEV=""
for _try in $(seq 1 50); do
  for nfile in /sys/class/virtio-ports/vport*/name; do
    [ -f "$nfile" ] || continue
    pname=$(cat "$nfile" 2>/dev/null || true)
    vdev=$(basename "$(dirname "$nfile")")
    if [ -n "$pname" ] && [ -e "/dev/$vdev" ]; then
      ln -sf "/dev/$vdev" "/dev/virtio-ports/$pname"
      if [ "$pname" = "org.inkbot.pure.v1" ]; then
        PORT_DEV="/dev/virtio-ports/$pname"
      fi
    fi
  done
  [ -n "$PORT_DEV" ] && break
  sleep 0.05
done

NET_IFACES=""
for iface in /sys/class/net/*; do
  [ -e "$iface" ] || continue
  NET_IFACES="${NET_IFACES:+$NET_IFACES }$(basename "$iface")"
done

echo "[init] kernel=$(cat /proc/sys/kernel/osrelease) net=${NET_IFACES:-none} port=${PORT_DEV:-missing}"

SERVER_PID=""
do_poweroff() {
  echo "[init] ACPI/signal powerdown received; stopping guest server and powering off"
  if [ -n "$SERVER_PID" ]; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  sync
  poweroff -f
}

trap do_poweroff USR2 TERM INT

if [ -z "$PORT_DEV" ]; then
  echo "[init] FATAL: virtio-serial port org.inkbot.pure.v1 not found"
  poweroff -f
fi

/bin/pure-mock-guest "$PORT_DEV" &
SERVER_PID=$!

# Interruptible wait so SIGUSR2 (ACPI power button) immediately triggers do_poweroff
while kill -0 "$SERVER_PID" 2>/dev/null; do
  wait "$SERVER_PID"
  rc=$?
  # If interrupted by a trapped signal, wait returns >128 and trap already ran
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "[init] pure-mock-guest exited rc=$rc; powering off"
    break
  fi
done

sync
poweroff -f
