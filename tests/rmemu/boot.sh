#!/bin/sh
# Run only inside a fresh, network-isolated rmemu Paper Pro container.
set -eu
[ -f /run/.containerenv ] && [ "$(hostname)" = imx8mm-ferrari ] &&
    [ -S /run/rmemu/input.sock ] && [ ! -e /data/unboxed ] || exit 1
cd /home/root

# Equivalent to the upstream CLI's skip-setup, on disposable data only.
mkdir -p .config/remarkable
printf '[General]\nSetupState=Intro\n' > .config/remarkable/xochitl.conf
printf '[General]\nSetup=false\n' > /data/xochitl.conf
date > /data/unboxed

tar xzf /opt/rmemu/xovi.tar.gz
tar xzf /opt/rmemu/inkbot.tar.gz
export XOVI_ROOT=/home/root/xovi QML_DISABLE_DISK_CACHE=1
preload="$XOVI_ROOT/xovi.so:$LD_PRELOAD"
table=$XOVI_ROOT/exthome/qt-resource-rebuilder/hashtab

# As in XOVI's rebuild_hashtable, wait for the writer's actual completion
# message. No systemd, mounts, login, or device services on the host.
QMLDIFF_HASHTAB_CREATE="$table" LD_PRELOAD="$preload" /usr/bin/xochitl --system >/tmp/build-table.log 2>&1 &
pid=$!
left=110
while ! grep -Fq "Hashtab saved to $table" /tmp/build-table.log; do
    if [ "$left" -eq 0 ] || ! kill -0 "$pid"; then
        echo 'XOVI did not finish; check the private /tmp/build-table.log inside the emulator.' >&2
        exit 1
    fi
    left=$((left - 1))
    sleep 1
done
kill -TERM "$pid"
wait "$pid" || :
if [ -f /opt/rmemu/rm-shot-aarch64.so ]; then
    grep -q ' /run tmpfs ' /proc/mounts
    cp xovi/inactive-extensions/framebuffer-spy.so xovi/inactive-extensions/xovi-message-broker.so \
       /opt/rmemu/rm-shot-aarch64.so xovi/extensions.d/
fi
# Supply the installer's model check via the fake hardware tree only.
mkdir -p /opt/rmemu/root/sys/devices/soc0
printf 'reMarkable Ferrari\n' > /opt/rmemu/root/sys/devices/soc0/machine
./inkbot-bundle/inkbot.sh install
if [ -d /opt/rmemu/fixture ]; then
    library=/home/root/.local/share/remarkable/xochitl
    mkdir -p "$library"
    cp /opt/rmemu/fixture/* "$library/"
fi
rm /opt/rmemu/root/sys/devices/soc0/machine
exec env LD_PRELOAD="$preload" /usr/bin/xochitl --system >/tmp/inkbot-xochitl.log 2>&1
