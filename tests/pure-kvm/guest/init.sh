#!/bin/sh
# PID 1 init inside the disposable, unprivileged Paper Pure KVM guest.
# Supports two modes with identical strict host isolation (-nic none, no host mounts):
#   1. Mock mode (no /dev/vda): runs pure-mock-guest (fast self-test, 512 MiB).
#   2. Real Tatsu mode (/dev/vda = RO verified Tatsu rootfs ext4, /dev/vdb = RO seed ext4):
#      registers static qemu-aarch64 in guest-private binfmt_misc, overlays tmpfs over
#      the read-only Tatsu rootfs, starts zero-TCP pure-rmemud-bridge on virtio-serial,
#      and launches chrooted Tatsu userspace + XOVI + InkBot offline demo.

export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /run /tmp /sys/fs/cgroup
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs -o mode=0755,nodev,nosuid,size=768m tmpfs /run
mount -t tmpfs -o mode=1777,nodev,nosuid,size=256m tmpfs /tmp

# Guest-private cgroup v2 hierarchy (never touches host /sys/fs/cgroup!)
mount -t cgroup2 none /sys/fs/cgroup 2>/dev/null || true

# Guest-private binfmt_misc (never touches host /proc/sys/fs/binfmt_misc!)
mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true

# Bring up loopback ONLY (QEMU runs with -nic none; zero external NICs exist)
ip link set lo up 2>/dev/null || ifconfig lo 127.0.0.1 up 2>/dev/null || true
ip addr add 127.0.0.1/8 dev lo 2>/dev/null || true
hostname imx93-tatsu 2>/dev/null || true

# Load decompressed virtio + block + ext4 + overlay + ACPI power-button modules
for mod in \
  virtio_ring.ko \
  virtio.ko \
  virtio_pci_legacy_dev.ko \
  virtio_pci_modern_dev.ko \
  virtio_pci.ko \
  virtio_console.ko \
  virtio_blk.ko \
  crc16.ko \
  crc32c-cryptoapi.ko \
  mbcache.ko \
  jbd2.ko \
  ext4.ko \
  overlay.ko; do
  if [ -f "/lib/modules/$mod" ]; then
    insmod "/lib/modules/$mod" || echo "[init] WARN: insmod $mod failed"
  fi
done
if [ -f /lib/modules/tiny-power-button.ko ]; then
  insmod /lib/modules/tiny-power-button.ko power_signal=12 || echo "[init] WARN: insmod tiny-power-button failed"
fi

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
BOOT_PID=""
do_poweroff() {
  echo "[init] ACPI/signal powerdown received; stopping guest processes and powering off"
  if [ -n "$BOOT_PID" ]; then
    kill -TERM "$BOOT_PID" 2>/dev/null || true
    killall -TERM xochitl inkbot dbus-daemon 2>/dev/null || true
  fi
  if [ -n "$SERVER_PID" ]; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
  fi
  if [ -n "$BOOT_PID" ]; then
    sleep 0.5
    killall -KILL xochitl inkbot dbus-daemon 2>/dev/null || true
  fi
  if [ -n "$SERVER_PID" ]; then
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

# Wait briefly for /dev/vda if virtio-blk drives are attached
for _try in $(seq 1 20); do
  [ -b /dev/vda ] && break
  sleep 0.05
done

if [ ! -b /dev/vda ]; then
  # ---- Mode 1: Synthetic Mock Guest ----
  mkdir -p /run/rmemu/hw
  cp -a /opt/rmemu/root/sys /run/rmemu/hw/
  /bin/pure-mock-guest "$PORT_DEV" &
  SERVER_PID=$!
  while kill -0 "$SERVER_PID" 2>/dev/null; do
    wait "$SERVER_PID"
    rc=$?
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
      echo "[init] pure-mock-guest exited rc=$rc; powering off"
      break
    fi
  done
  sync
  poweroff -f
fi

# ---- Mode 2: Real Paper Pure (Tatsu) Userspace via Guest-Private binfmt_misc ----
echo "[init] /dev/vda detected: starting isolated Tatsu userspace mode"

# Register static qemu-aarch64 ONLY inside guest-private binfmt_misc (OCFP)
if [ -x /bin/qemu-aarch64 ] && [ -w /proc/sys/fs/binfmt_misc/register ]; then
  printf '%s' ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/bin/qemu-aarch64:OCFP' \
    > /proc/sys/fs/binfmt_misc/register || echo "[init] FATAL: binfmt_misc register failed"
  echo "[init] guest binfmt_misc qemu-aarch64 registered (OCFP)"
else
  echo "[init] FATAL: missing /bin/qemu-aarch64 or binfmt_misc"
  poweroff -f
fi

# Mount RO verified Tatsu ext4 + guest-private overlayfs upper (zero writes to /dev/vda!)
mkdir -p /mnt/tatsu-ro /mnt/tatsu /run/ovl/upper /run/ovl/work /run/rmemu/hw
mount -t ext4 -o ro,noload /dev/vda /mnt/tatsu-ro || {
  echo "[init] FATAL: failed to mount /dev/vda read-only"
  poweroff -f
}
mount -t overlay overlay -o lowerdir=/mnt/tatsu-ro,upperdir=/run/ovl/upper,workdir=/run/ovl/work /mnt/tatsu || {
  echo "[init] FATAL: failed to mount overlayfs on /mnt/tatsu"
  poweroff -f
}

# Mount RO seed disk (/dev/vdb) containing open-source ppemu shims, XOVI, InkBot bundle
mkdir -p /mnt/tatsu/mnt/seed
if [ -b /dev/vdb ]; then
  mount -t ext4 -o ro,noload /dev/vdb /mnt/tatsu/mnt/seed || {
    echo "[init] FATAL: failed to mount /dev/vdb seed disk"
    poweroff -f
  }
else
  echo "[init] FATAL: missing /dev/vdb seed disk"
  poweroff -f
fi

# Ephemeral guest-only writable tmpfs partitions matching tablet layout
# Note: tmpfs only allocates RAM for written pages; giving /home a 1536m cap
# avoids xochitl's "Storage is almost full" low-space warning & create block.
mkdir -p /mnt/tatsu/home /mnt/tatsu/data /mnt/tatsu/tmp /mnt/tatsu/var/volatile /mnt/tatsu/run /mnt/tatsu/opt/rmemu
mount -t tmpfs -o mode=0755,size=4096m tmpfs /mnt/tatsu/home
mount -t tmpfs -o mode=0755,size=128m tmpfs /mnt/tatsu/data
mount -t tmpfs -o mode=1777,size=256m tmpfs /mnt/tatsu/tmp
mount -t tmpfs -o mode=0755,size=64m tmpfs /mnt/tatsu/var/volatile
mkdir -p /mnt/tatsu/home/root

# Share /run and /dev and /proc between native x86_64 pure-rmemud-bridge and Tatsu chroot
mount --bind /run /mnt/tatsu/run
mount --bind /proc /mnt/tatsu/proc
mount --bind /dev /mnt/tatsu/dev
mkdir -p /mnt/tatsu/dev/pts
mount --bind /dev/pts /mnt/tatsu/dev/pts

# Install open-source ppemu shims + complete fake Tatsu hardware tree into guest tmpfs
cp -a /mnt/tatsu/mnt/seed/opt/rmemu/. /mnt/tatsu/opt/rmemu/
chmod 0755 /mnt/tatsu/opt/rmemu/rmemu-shim.so /mnt/tatsu/opt/rmemu/rmemu-pkcs11.so
cp -a /mnt/tatsu/opt/rmemu/root/sys /run/rmemu/hw/
# Ephemeral random 32-hex serial_number (/etc/machine-id symlinks here)
dd if=/dev/urandom bs=16 count=1 2>/dev/null | md5sum | cut -c1-32 > /run/rmemu/hw/sys/devices/soc0/serial_number
mount --bind /run/rmemu/hw/sys /mnt/tatsu/opt/rmemu/root/sys

# Bind fake Tatsu sysfs paths at real /sys paths inside chroot so static binaries see them
H=/run/rmemu/hw/sys
mkdir -p /run/rmemu/sys-orig
mount --rbind /sys /run/rmemu/sys-orig
mount --rbind /sys /mnt/tatsu/sys
mount -t tmpfs -o mode=0755 tmpfs /mnt/tatsu/sys/class
mkdir -p /mnt/tatsu/sys/class/net
mount --rbind /run/rmemu/sys-orig/class/net /mnt/tatsu/sys/class/net
for d in "$H"/class/*; do
  [ -d "$d" ] || continue
  b=$(basename "$d")
  mkdir -p "/mnt/tatsu/sys/class/$b"
  mount --bind "$d" "/mnt/tatsu/sys/class/$b"
done
mount -t tmpfs -o mode=0755 tmpfs /mnt/tatsu/sys/devices
for d in virtual system; do
  if [ -d "/run/rmemu/sys-orig/devices/$d" ]; then
    mkdir -p "/mnt/tatsu/sys/devices/$d"
    mount --rbind "/run/rmemu/sys-orig/devices/$d" "/mnt/tatsu/sys/devices/$d"
  fi
done
mkdir -p /mnt/tatsu/sys/devices/platform
for d in "$H"/devices/platform/* "$H"/devices/soc0; do
  [ -d "$d" ] || continue
  rel=${d#"$H"/devices/}
  mkdir -p "/mnt/tatsu/sys/devices/$rel"
  mount --bind "$d" "/mnt/tatsu/sys/devices/$rel"
done
mount -t tmpfs -o mode=0755 tmpfs /mnt/tatsu/sys/firmware
mkdir -p /mnt/tatsu/sys/firmware/devicetree
mount --bind "$H/firmware/devicetree" /mnt/tatsu/sys/firmware/devicetree
mount --bind "$H/power" /mnt/tatsu/sys/power
umount -l /run/rmemu/sys-orig 2>/dev/null || true

# Ensure clean localhost resolution inside Tatsu chroot
printf '127.0.0.1 localhost imx93-tatsu\n::1 localhost\n' > /mnt/tatsu/etc/hosts
printf 'imx93-tatsu\n' > /mnt/tatsu/etc/hostname
printf 'stage=init_bridge\n' > /run/rmemu/boot_status

# Start native x86_64 zero-TCP hardware hub + PUREKVM1 bridge
/bin/pure-rmemud-bridge "$PORT_DEV" &
SERVER_PID=$!

for _try in $(seq 1 50); do
  [ -S /run/rmemu/input.sock ] && [ -S /run/rmemu/display.sock ] && break
  sleep 0.05
done

# Launch ARM64 Tatsu userspace boot script inside chroot via guest binfmt_misc
echo "[init] launching chrooted ARM64 Tatsu userspace (/mnt/seed/tatsu_boot.sh)"
chroot /mnt/tatsu /bin/sh /mnt/seed/tatsu_boot.sh &
BOOT_PID=$!

# Interruptible wait so SIGUSR2 (ACPI power button) immediately triggers do_poweroff
while kill -0 "$SERVER_PID" 2>/dev/null; do
  wait "$SERVER_PID"
  rc=$?
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "[init] pure-rmemud-bridge exited rc=$rc; powering off"
    break
  fi
done

do_poweroff
