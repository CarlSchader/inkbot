#!/bin/sh
# Manual bundle installer, runtime controller and Vellum lifecycle hooks.
set -eu
umask 077

app=/home/root/inkbot
package=/home/root/.vellum/share/inkbot
config=/home/root/.config/inkbot.env
qrr=/home/root/xovi/exthome/qt-resource-rebuilder
patch=$qrr/inkbot.qmd
unit=/run/systemd/system/inkbot.service
src=$(CDPATH='' cd "$(dirname "$0")" && pwd -P)
ui_files='ChatOverlay InkPad KeyButton PageContext RmShot TextKeyboard Transcript'

die() { echo "inkbot: $*" >&2; exit 1; }
usage() { die 'usage: inkbot.sh install | login | status | logout | start demo|live|chatgpt | stop | uninstall | stage armv7|arm64 NEW_DIR | preflight [--layout-only]'; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
regular() { [ ! -L "$1" ] && [ -f "$1" ]; }
owned_link() { [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; }
require_free() { if exists "$1"; then die "refusing to overwrite $1; remove the previous installation first"; fi; }
# The tablet's BusyBox lacks head -c and od -A/-t, but ships hexdump.
hex() { hexdump -v -e '1/1 "%02x"' "$@"; }

check_xovi() {
    [ -x /usr/bin/xochitl ] && [ -r /sys/devices/soc0/machine ] || die 'expected a reMarkable tablet'
    case "$(cat /sys/devices/soc0/machine)" in
        *'reMarkable 1.0'*|*'reMarkable 2.0'*|*Ferrari*|*Chiappa*|*Tatsu*) ;;
        *) die 'unrecognized tablet model' ;;
    esac
    version=$(awk -F= '$1 == "IMG_VERSION" {gsub(/"/, "", $2); print $2; exit}' /etc/os-release)
    printf '%s\n' "$version" | grep -Eq '^3\.(2[4-9]|30)\.[0-9]+\.[0-9]+$' ||
        die "unsupported IMG_VERSION: $version (expected 3.24–3.30)"
    [ -f /home/root/xovi/extensions.d/qt-resource-rebuilder.so ] && [ -s "$qrr/hashtab" ] ||
        die 'install XOVI + qt-resource-rebuilder and run /home/root/xovi/rebuild_hashtable first'
    # QMLDiff loads hashes before evaluating VERSION. Include the header's
    # big-endian byte count so e.g. 3.29.0.12 cannot match 3.29.0.120.
    record=$(printf '%08x' "${#version}")$(printf '%s' "$version" | hex)
    hex -n 128 "$qrr/hashtab" | grep -Fq "$record" ||
        die 'stale hashtab; run /home/root/xovi/rebuild_hashtable'
    tr '\000' '\n' < "$qrr/hashtab" | grep -Fq '/qml/device/view/documentview/DocumentView.qml' ||
        die 'document hook not found; check firmware and rebuild the hashtable'
}

write_patch() {
    if [ -n "$2" ]; then printf 'VERSION "%s"\n' "$2"; fi
    cat "$1"
}

flags() { printf 'INKBOT_FLAGS=-%s\n' "$1"; }

copy_bundle() {
    mkdir "$1/ui"
    for name in $ui_files; do cp "$src/ui/$name.qml" "$1/ui/"; done
    cp "$src/inkbot-$2" "$1/inkbot"
    cp "$src/inkbot.sh" "$src/inkbot.service" "$src/LICENSE" "$1/"
    chmod 700 "$1/inkbot" "$1/inkbot.sh"
    flags demo > "$1/demo.env"
    write_patch "$src/inkbot.qmd" "$3" > "$1/inkbot.qmd"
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
[ "$(id -u)" = 0 ] || die 'run this on your reMarkable as root, not on your computer'

# Earlier versions use the same port and document hook. Never import or
# delete a previous installation or its API key.
legacy_apps='rm-agent inkcolumn'
case "$1" in
    install|vellum-link|login|start|preflight)
        for old in $legacy_apps; do
            for path in "/home/root/$old" "/home/root/.vellum/share/$old" \
                        "$qrr/$old.qmd" "/run/systemd/system/$old.service"; do
                if exists "$path"; then die "found $path; uninstall $old first"; fi
            done
        done ;;
esac

check_start() {
    check_xovi
    for old in $legacy_apps; do
        case "$(systemctl is-active "$old.service" 2>/dev/null || :)" in
            active|activating|reloading|deactivating) die "stop the $old service before starting InkBot" ;;
        esac
    done
}

# Home Manager checks for legacy paths before linking; XOVI and its
# firmware-specific table need only be ready when the user starts InkBot.
if [ "$1" = preflight ]; then
    if [ "$#" -eq 2 ] && [ "$2" = --layout-only ]; then exit 0; fi
    [ "$#" -eq 1 ] || usage
    check_start
    printf '%s\n' "$version"
    exit 0
fi

if [ "$1" = install ]; then
    [ "$#" -eq 1 ] || usage
    check_xovi
    case "$(uname -m)" in
        armv7l) arch=armv7 ;;
        aarch64) arch=arm64 ;;
        *) die 'unsupported tablet architecture' ;;
    esac
    require_free "$package"
    require_free "$app"
    require_free "$patch"
    tmp=$(mktemp -d /home/root/.inkbot.XXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    copy_bundle "$tmp" "$arch" "$version"
    mv "$tmp" "$app"
    if ! ln -s "$app/inkbot.qmd" "$patch"; then
        mv "$app" "$tmp"
        die 'could not link the QMD; installation rolled back'
    fi
    echo "Installed for $arch, OS $version. Next: $app/inkbot.sh start demo"
    exit 0
fi

# APK may unpack files even after a failed pre-install hook. Its payload
# lives outside the manual tree. Use physical link targets for ownership;
# only the Loader and service resolve files through the public alias.
base=$app
case "$1" in
    vellum-link|vellum-cleanup)
        [ "$src" = "$package" ] || die 'expected the Vellum helper'
        base=$package ;;
    *)
        if owned_link "$app" "$package"; then
            base=$package
        elif [ "$src" = "$package" ]; then
            die 'Vellum alias is missing or belongs to another install'
        fi ;;
esac
export HOME=/home/root
pin=$base/inkbot.qmd
template=$base/inkbot.qmd.in
mode=$base/mode.env
chatgpt_env=$base/chatgpt.env
service=$base/inkbot.service
if [ -L "$base" ] || ! regular "$base/inkbot.sh"; then die 'not installed or unrecognized app path'; fi
if [ "$base" = "$package" ]; then
    regular "$template" || die 'missing Vellum QMD template; reinstall with Vellum'
else
    if exists "$template" || ! regular "$pin"; then die 'not a manual installation'; fi
fi
case "$1" in
    login|status|logout|start)
        regular "$base/inkbot" && [ -x "$base/inkbot" ] || die 'missing or unexpected InkBot executable' ;;
esac

owned_mode() { owned_link "$mode" "$base/demo.env" || owned_link "$mode" "$config" || owned_link "$mode" "$chatgpt_env"; }
valid_flags() {
    regular "$1" || return 1
    case "$(stat -c '%u:%a' "$1")" in 0:600|0:644) ;; *) return 1 ;; esac
    flags "$2" | cmp -s "$1" -
}
generated_patch() {
    regular "$pin" && head -n 1 "$pin" | grep -Eq '^VERSION "3\.(2[4-9]|30)\.[0-9]+\.[0-9]+"$' &&
        tail -n +2 "$pin" | cmp -s "$template" -
}

stop_bridge() {
    if owned_link "$unit" "$service"; then
        systemctl stop inkbot.service
        rm "$unit"
        systemctl daemon-reload
    fi
    if owned_mode; then rm "$mode"; fi
    if valid_flags "$chatgpt_env" chatgpt; then rm "$chatgpt_env"; fi
}

# Purge only the private profile, never follow links or recursively delete.
purge_chatgpt() {
    dir=$HOME/.config/inkbot-chatgpt
    if [ ! -L "$HOME/.config" ] && [ ! -L "$dir" ] && [ -d "$dir" ] &&
        [ "$(stat -c '%u:%a' "$dir")" = 0:700 ] && regular "$dir/config.json" &&
        [ "$(stat -c '%u:%a' "$dir/config.json")" = 0:600 ]; then
        rm "$dir/config.json"
        rmdir "$dir" 2>/dev/null || :
    fi
}

case "$1" in
    vellum-link)
        [ "$#" -eq 1 ] || usage
        if owned_link "$app" "$package"; then exit 0; fi
        require_free "$app"
        require_free "$patch"
        ln -s "$package" "$app"
        ;;
    vellum-cleanup)
        [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$2" = purge ]; } || usage
        stop_bridge
        if owned_link "$patch" "$pin"; then rm "$patch"; fi
        if generated_patch; then rm "$pin"; fi
        if owned_link "$app" "$package"; then
            if [ "${2-}" = purge ]; then
                if [ ! -L "$HOME/.config" ] && regular "$config"; then rm "$config"; fi
                purge_chatgpt
            fi
            rm "$app"
        fi
        ;;
    login)
        [ "$#" -eq 1 ] || usage
        "$base/inkbot" chatgpt-login
        exec "$base/inkbot.sh" start chatgpt
        ;;
    status)
        [ "$#" -eq 1 ] || usage
        exec "$base/inkbot" chatgpt-status
        ;;
    logout)
        [ "$#" -eq 1 ] || usage
        if owned_link "$mode" "$chatgpt_env"; then stop_bridge; fi
        exec "$base/inkbot" chatgpt-logout
        ;;
    start)
        [ "$#" -eq 2 ] || usage
        check_start
        case "$2" in
            demo) envfile=$base/demo.env ;;
            chatgpt)
                "$base/inkbot" chatgpt-status >/dev/null || die "run $app/inkbot.sh login first"
                envfile=$chatgpt_env ;;
            live)
                [ ! -L /home/root/.config ] && regular "$config" && [ "$(stat -c '%u:%a' "$config")" = 0:600 ] ||
                    die "create $config owned by root, mode 600"
                grep -Eq '^ANTHROPIC_API_KEY=[^[:space:]]+$' "$config" || die "missing ANTHROPIC_API_KEY in $config"
                if grep -Eq '^[[:space:]]*(INKBOT_FLAGS|HOME)[[:space:]]*=' "$config"; then
                    die "remove INKBOT_FLAGS and HOME overrides from $config"
                fi
                envfile=$config ;;
            *) usage ;;
        esac
        if exists "$mode" && ! owned_mode; then die "conflicting $mode"; fi
        if ! owned_link "$unit" "$service"; then
            require_free "$unit"
            if systemctl cat inkbot.service >/dev/null 2>&1; then die 'conflicting inkbot.service'; fi
        fi
        if ! owned_link "$patch" "$pin"; then
            [ "$base" = "$package" ] || die 'missing manual QMD link; reinstall'
            require_free "$patch"
        fi
        tmp=''
        if exists "$pin"; then
            if [ "$base" = "$package" ] && ! generated_patch; then die "conflicting $pin"; fi
            [ "$(head -n 1 "$pin")" = "VERSION \"$version\"" ] || die 'firmware changed; rebuild the hashtable and reinstall'
        else
            # Only managed installations defer pinning until explicit activation.
            tmp=$(mktemp "$base/.inkbot.XXXXXX")
            trap 'rm -f "$tmp"' EXIT
            write_patch "$template" "$version" > "$tmp"
        fi
        # Generate only a non-secret flag, not an environment copy of the profile.
        if [ "$2" = chatgpt ] && ! exists "$envfile"; then
            (set -C; flags chatgpt > "$envfile")
        fi
        if [ "$2" != live ] && ! valid_flags "$envfile" "$2"; then die "invalid $envfile"; fi
        if ! owned_link "$unit" "$service"; then ln -s "$service" "$unit"; fi
        ln -sfn "$envfile" "$mode"
        if ! systemctl daemon-reload || ! systemctl restart inkbot.service; then
            stop_bridge
            die 'bridge did not start'
        fi
        if [ -n "$tmp" ] && ! ln "$tmp" "$pin"; then
            stop_bridge
            die 'could not pin the QMD; bridge stopped'
        fi
        if ! owned_link "$patch" "$pin" && ! ln -s "$pin" "$patch"; then
            stop_bridge
            die 'could not link the QMD; bridge stopped'
        fi
        echo "Started $2 bridge. Save and close documents before running /home/root/xovi/start."
        ;;
    stop)
        [ "$#" -eq 1 ] || usage
        stop_bridge
        ;;
    uninstall)
        [ "$#" -eq 1 ] || usage
        [ "$base" = "$app" ] || die 'managed by Vellum; use vellum del inkbot'
        [ ! -L "$app/ui" ] || die 'unexpected UI symlink'
        stop_bridge
        if owned_link "$patch" "$pin"; then rm "$patch"; fi
        for name in $ui_files; do rm -f "$app/ui/$name.qml"; done
        rm -f "$app/inkbot" "$service" "$pin" "$app/inkbot.sh" "$app/demo.env" "$app/LICENSE"
        rmdir "$app/ui" "$app"
        echo 'Removed InkBot. Any Claude key and ChatGPT authorization were kept.'
        ;;
    *) usage ;;
esac
