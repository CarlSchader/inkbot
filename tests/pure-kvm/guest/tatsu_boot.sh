#!/bin/sh
# Runs inside the chrooted ARM64 Paper Pure (Tatsu) rootfs via guest-private
# binfmt_misc (qemu-aarch64). Zero network interfaces besides lo.
set -eu

export HOME=/home/root
export LANG=C.UTF-8
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export XOVI_ROOT=/home/root/xovi
export QML_DISABLE_DISK_CACHE=1
export MALLOC_ARENA_MAX=8
export RMEMU_TOKEN_DB=/run/rmemu/token.db

status() {
    printf '%s\n' "$1" > /run/rmemu/boot_status
    echo "[tatsu-boot] $1"
}

status "stage=chroot_started arch=$(uname -m) model=$(cat /sys/devices/soc0/machine 2>/dev/null || echo unknown)"

# Start system D-Bus (required by xochitl)
mkdir -p /run/dbus /var/lib/dbus /home/root/.config/remarkable /home/root/.local/share/remarkable/xochitl
chmod 0755 /run/dbus
rm -f /run/dbus/pid /run/dbus/system_bus_socket
dbus-daemon --system --fork
status "stage=dbus_ready"

# Skip first-boot onboarding on disposable ephemeral /home and /data only
printf '[General]\nSetupState=Intro\n' > /home/root/.config/remarkable/xochitl.conf
printf '[General]\nSetup=false\n' > /data/xochitl.conf
date > /data/unboxed

# Unpack pinned XOVI and InkBot release bundle into ephemeral /home/root
cd /home/root
tar -xzf /mnt/seed/xovi-aarch64.tar.gz
tar -xzf /mnt/seed/inkbot.tar.gz
chmod -R u+rwX /home/root/xovi /home/root/inkbot-bundle

SHIM=/opt/rmemu/rmemu-shim.so
PRELOAD="$XOVI_ROOT/xovi.so:$SHIM"
TABLE="$XOVI_ROOT/exthome/qt-resource-rebuilder/hashtab"

# Step 1: Build XOVI firmware hashtable for Tatsu 3.27.1.0 (suppress premature fb capture)
status "stage=xovi_hashtab_building"
RMEMU_FB_FORMAT=99 QMLDIFF_HASHTAB_CREATE="$TABLE" LD_PRELOAD="$PRELOAD" \
    /usr/bin/xochitl --system >/tmp/build-table.log 2>&1 &
XPID=$!
LEFT=240
while ! grep -Fq "Hashtab saved to $TABLE" /tmp/build-table.log 2>/dev/null; do
    if [ "$LEFT" -eq 0 ] || ! kill -0 "$XPID" 2>/dev/null; then
        status "stage=error_hashtab_failed"
        echo "[tatsu-boot] ERROR: XOVI hashtab build failed; last 40 lines:"
        tail -n 40 /tmp/build-table.log 2>/dev/null || true
        exit 1
    fi
    LEFT=$((LEFT - 1))
    sleep 1
done
kill -TERM "$XPID" 2>/dev/null || true
wait "$XPID" 2>/dev/null || true
status "stage=xovi_hashtab_ready"

# Step 2: Install InkBot v0.18.0 using unmodified inkbot.sh (checks Tatsu + IMG_VERSION + hashtab!)
/home/root/inkbot-bundle/inkbot.sh install
status "stage=inkbot_installed"

# Step 3: Start InkBot offline demo bridge on guest loopback 127.0.0.1:47831
/home/root/inkbot/inkbot -demo >/tmp/inkbot-demo.log 2>&1 &
IPID=$!
HEALTH_OK=0
for _i in $(seq 1 60); do
    if wget -q -O /tmp/inkbot-health.json http://127.0.0.1:47831/health 2>/dev/null; then
        if grep -q '"ok":true' /tmp/inkbot-health.json && grep -q '"demo":true' /tmp/inkbot-health.json; then
            HEALTH_OK=1
            break
        fi
    fi
    sleep 0.5
done
if [ "$HEALTH_OK" != 1 ]; then
    status "stage=error_inkbot_demo_health"
    echo "[tatsu-boot] ERROR: inkbot -demo failed health check:"
    cat /tmp/inkbot-demo.log 2>/dev/null || true
    exit 1
fi
status "stage=inkbot_demo_ready health=$(tr -d '\n' < /tmp/inkbot-health.json)"

# Step 4: Launch unmodified stock Tatsu xochitl with XOVI + rmemu-shim.so
status "stage=xochitl_starting"
LD_PRELOAD="$PRELOAD" /usr/bin/xochitl --system >/tmp/inkbot-xochitl.log 2>&1 &
XPID=$!

# Watch for XOVI loading inkbot.qmd and report readiness
QMD_OK=0
for _i in $(seq 1 180); do
    if ! kill -0 "$XPID" 2>/dev/null; then
        status "stage=error_xochitl_exited"
        echo "[tatsu-boot] ERROR: xochitl exited prematurely; last 50 lines:"
        tail -n 50 /tmp/inkbot-xochitl.log 2>/dev/null || true
        exit 1
    fi
    if grep -Fq "Loading file inkbot.qmd" /tmp/inkbot-xochitl.log 2>/dev/null; then
        QMD_OK=1
        break
    fi
    sleep 1
done

if [ "$QMD_OK" = 1 ]; then
    status "stage=ready qmd_loaded=1 inkbot_demo=1 xochitl_pid=$XPID"
else
    status "stage=xochitl_running_no_qmd_log xochitl_pid=$XPID"
    echo "[tatsu-boot] WARN: xochitl running but inkbot.qmd log line not seen yet; tail:"
    tail -n 30 /tmp/inkbot-xochitl.log 2>/dev/null || true
fi

# Keep supervising xochitl; print any critical crash lines to serial console
wait "$XPID" || true
echo "[tatsu-boot] xochitl exited; last 30 lines of /tmp/inkbot-xochitl.log:"
tail -n 30 /tmp/inkbot-xochitl.log 2>/dev/null || true
kill -TERM "$IPID" 2>/dev/null || true
