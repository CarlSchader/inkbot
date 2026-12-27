#!/bin/sh
# From the extracted bundle: install or stage. From the install: start/stop/uninstall.
set -eu
umask 077

app=/home/root/rm-agent
config=/home/root/.config/rm-agent.env
qrr=/home/root/xovi/exthome/qt-resource-rebuilder
patch=$qrr/rm-agent.qmd
unit=/run/systemd/system/rm-agent.service
src=$(CDPATH='' cd "$(dirname "$0")" && pwd)

die() { echo "rm-agent: $*" >&2; exit 1; }
usage() { die 'usage: rm-agent.sh install | start demo|live | stop | uninstall | stage armv7|arm64 NEW_DIR'; }
owned_link() { [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; }

copy_bundle() {
    mkdir "$1/ui"
    cp "$src"/ui/*.qml "$1/ui/"
    cp "$src/rm-agent-$2" "$1/rm-agent"
    cp "$src/rm-agent.sh" "$src/rm-agent.service" "$1/"
    chmod 700 "$1/rm-agent" "$1/rm-agent.sh"
    printf 'RM_AGENT_FLAGS=-demo\n' > "$1/demo.env"
    # Limit the installed QMLDiff to this exact OS build. Staging has no OS.
    if [ -n "$3" ]; then printf 'VERSION "%s"\n' "$3"; fi > "$1/rm-agent.qmd"
    cat "$src/rm-agent.qmd" >> "$1/rm-agent.qmd"
}

# A host-side dry run writes only to a new directory, never to system paths.
if [ "${1-}" = stage ]; then
    [ "$#" -eq 3 ] || usage
    case "$2" in armv7|arm64) ;; *) usage ;; esac
    mkdir "$3"
    copy_bundle "$3" "$2" ''
    exit 0
fi

[ "$#" -gt 0 ] || usage
[ "$(id -u)" = 0 ] && [ -x /usr/bin/xochitl ] && [ -r /sys/devices/soc0/machine ] ||
    die 'run this on your reMarkable as root, not on your computer'
case "$(cat /sys/devices/soc0/machine)" in
    *'reMarkable 1.0'*|*'reMarkable 2.0'*|*Ferrari*|*Chiappa*|*Tatsu*) ;;
    *) die 'unrecognized tablet model' ;;
esac

hex() { od -An -v -tx1 | tr -d '[:space:]'; }

check_xovi() {
    version=$(awk -F= '$1 == "IMG_VERSION" {gsub(/"/, "", $2); print $2; exit}' /etc/os-release)
    printf '%s\n' "$version" | grep -Eq '^3\.(2[4-9]|30)\.[0-9]+\.[0-9]+$' ||
        die "unsupported IMG_VERSION: $version (expected 3.24–3.30)"
    [ -f /home/root/xovi/extensions.d/qt-resource-rebuilder.so ] && [ -s "$qrr/hashtab" ] ||
        die 'install XOVI + qt-resource-rebuilder and run /home/root/xovi/rebuild_hashtable first'
    # QMLDiff loads hashes before evaluating VERSION. Include the header's
    # big-endian byte count so e.g. 3.29.0.12 cannot match 3.29.0.120.
    record=$(printf '%08x' "${#version}")$(printf '%s' "$version" | hex)
    head -c 128 "$qrr/hashtab" | hex | grep -Fq "$record" ||
        die 'stale hashtab; run /home/root/xovi/rebuild_hashtable'
    tr '\000' '\n' < "$qrr/hashtab" | grep -Fq '/qml/device/view/documentview/DocumentView.qml' ||
        die 'document hook not found; check firmware and rebuild the hashtable'
}

if [ "$1" = install ]; then
    [ "$#" -eq 1 ] || usage
    check_xovi
    case "$(uname -m)" in
        armv7l) arch=armv7 ;;
        aarch64) arch=arm64 ;;
        *) die 'unsupported tablet architecture' ;;
    esac
    for path in "$app" "$patch"; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || die "refusing to overwrite $path; uninstall first"
    done
    tmp=$(mktemp -d /home/root/.rm-agent.XXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    copy_bundle "$tmp" "$arch" "$version"
    mv "$tmp" "$app"
    if ! ln -s "$app/rm-agent.qmd" "$patch"; then
        mv "$app" "$tmp"
        die 'could not link the QMD; installation rolled back'
    fi
    echo "Installed for $arch, OS $version. Next: $app/rm-agent.sh start demo"
    exit 0
fi

[ ! -L "$app" ] && [ -f "$app/rm-agent.sh" ] && [ -f "$app/rm-agent.qmd" ] || die 'not installed'
case "$1" in
    start)
        [ "$#" -eq 2 ] || usage
        check_xovi
        if [ "$(head -n 1 "$app/rm-agent.qmd")" != "VERSION \"$version\"" ] || ! owned_link "$patch" "$app/rm-agent.qmd"; then
            die 'firmware or patch changed; rebuild the hashtable and reinstall'
        fi
        case "$2" in
            demo) envfile=$app/demo.env ;;
            live)
                [ -f "$config" ] && [ ! -L "$config" ] && [ "$(stat -c '%u:%a' "$config")" = 0:600 ] ||
                    die "create $config owned by root, mode 600"
                grep -Eq '^ANTHROPIC_API_KEY=[^[:space:]]+$' "$config" || die "missing ANTHROPIC_API_KEY in $config"
                envfile=$config ;;
            *) usage ;;
        esac
        if ! owned_link "$unit" "$app/rm-agent.service"; then
            if systemctl cat rm-agent.service >/dev/null 2>&1; then die 'conflicting rm-agent.service'; fi
            ln -s "$app/rm-agent.service" "$unit"
        fi
        ln -sfn "$envfile" "$app/mode.env"
        systemctl daemon-reload
        systemctl restart rm-agent.service
        echo "Started $2 bridge. Save and close documents before running /home/root/xovi/start."
        ;;
    stop|uninstall)
        [ "$#" -eq 1 ] || usage
        if owned_link "$unit" "$app/rm-agent.service"; then
            systemctl stop rm-agent.service
            rm "$unit"
            systemctl daemon-reload
        fi
        if [ "$1" = uninstall ]; then
            if owned_link "$patch" "$app/rm-agent.qmd"; then rm "$patch"; fi
            rm -f "$app"/ui/*.qml "$app/rm-agent" "$app/rm-agent.service" "$app/rm-agent.qmd" \
                "$app/rm-agent.sh" "$app/mode.env" "$app/demo.env"
            rmdir "$app/ui" "$app"
            echo "Removed rm-agent. Any key in $config was kept; remove it separately."
        fi
        ;;
    *) usage ;;
esac
