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
autostart_unit=/etc/systemd/system/inkbot-autostart.service
xovi_start=/home/root/xovi/start
xovi_stock=/home/root/xovi/stock
src=$(CDPATH='' cd "$(dirname "$0")" && pwd -P)
ui_files='ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript Updates'

die() { echo "inkbot: $*" >&2; exit 1; }
usage() { die 'usage: inkbot.sh install | setup [--cli] | resume | login | status | logout | configure openai|openrouter|custom | start demo|live|chatgpt|openai|openrouter|custom | stop | autostart enable|disable|status|run | uninstall | stage armv7|arm64 NEW_DIR | preflight [--layout-only]'; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
regular() { [ ! -L "$1" ] && [ -f "$1" ]; }
# Keep trailing newlines significant when comparing literal link targets.
owned_link() { [ -L "$1" ] && [ "$(readlink "$1" && printf .)" = "$(printf '%s\n.' "$2")" ]; }
require_free() { if exists "$1"; then die "refusing to overwrite $1; remove the previous installation first"; fi; }
# The tablet's BusyBox lacks head -c and od -A/-t, but ships hexdump.
hex() { hexdump -v -e '1/1 "%02x"' "$@"; }

read_os_version() {
    awk -F= '$1 == "IMG_VERSION" {gsub(/"/, "", $2); print $2; exit}' /etc/os-release 2>/dev/null || :
}

read_etc_version() {
    if [ -r /etc/version ] && [ ! -L /etc/version ]; then
        IFS= read -r etc_ver < /etc/version || :
        printf '%s\n' "$etc_ver"
    fi
}

check_xovi() {
    [ -x /usr/bin/xochitl ] && [ -r /sys/devices/soc0/machine ] || die 'expected a reMarkable tablet'
    case "$(cat /sys/devices/soc0/machine)" in
        *'reMarkable 1.0'*|*'reMarkable 2.0'*|*Ferrari*|*Chiappa*|*Tatsu*) ;;
        *) die 'unrecognized tablet model' ;;
    esac
    version=$(read_os_version)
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

flags() {
    case "$1" in
        demo|chatgpt) printf 'INKBOT_FLAGS=-%s\n' "$1" ;;
        openai|openrouter|custom) printf 'INKBOT_FLAGS=-provider %s\n' "$1" ;;
        *) return 1 ;;
    esac
}

copy_bundle() {
    mkdir "$1/ui"
    for name in $ui_files; do cp "$src/ui/$name.qml" "$1/ui/"; done
    cp "$src/inkbot-$2" "$1/inkbot"
    cp "$src/inkbot-pdf-$2" "$1/inkbot-pdf"
    cp "$src/inkbot.sh" "$src/inkbot.service" "$src/LICENSE" "$1/"
    flags demo > "$1/demo.env"
    write_patch "$src/inkbot.qmd" "$3" > "$1/inkbot.qmd"
    # Normalize even a read-only source. Only the release-pinned desktop
    # setup, not this copy routine, may enroll a standalone installation.
    chmod 700 "$1" "$1/ui" "$1/inkbot" "$1/inkbot-pdf" "$1/inkbot.sh"
    chmod 600 "$1/inkbot.service" "$1/inkbot.qmd" "$1/LICENSE" "$1/demo.env" "$1"/ui/*.qml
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
    install|vellum-link|setup|resume|login|configure|start|preflight)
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
    setup|resume|login|status|logout|configure|start)
        regular "$base/inkbot" && [ -x "$base/inkbot" ] || die 'missing or unexpected InkBot executable' ;;
    autostart)
        if [ "${2-}" = enable ]; then
            regular "$base/inkbot" && [ -x "$base/inkbot" ] || die 'missing or unexpected InkBot executable'
        fi ;;
esac

# Reject a competing manual lifecycle action while a confirmed in-app
# update owns this installation. The managed layouts never enroll.
app_version=0.19.0
marker=$app/.inkbot-install
if [ "$base" = "$app" ] && exists "$marker"; then
    case "$1" in
        setup|resume|start|stop|login|logout|configure|uninstall)
            [ "$(systemctl show inkbot-update.service --property=LoadState --value)" = not-found ] ||
                die 'an InkBot update is in progress; wait for it to finish' ;;
        autostart)
            if [ "${2-}" != status ]; then
                [ "$(systemctl show inkbot-update.service --property=LoadState --value)" = not-found ] ||
                    die 'an InkBot update is in progress; wait for it to finish'
            fi ;;
    esac
fi

generated_modes='chatgpt openai openrouter custom'
selected_mode() {
    [ -L "$mode" ] && [ "$(stat -c '%u:%h' "$mode")" = 0:1 ] || return 1
    if owned_link "$mode" "$config"; then printf 'live\n'; return; fi
    for name in demo $generated_modes; do
        if owned_link "$mode" "$base/$name.env"; then printf '%s\n' "$name"; return; fi
    done
    return 1
}
owned_mode() { selected_mode >/dev/null; }
valid_flags() {
    regular "$1" || return 1
    case "$(stat -c '%u:%a:%h' "$1")" in 0:600:1|0:644:1) ;; *) return 1 ;; esac
    flags "$2" | cmp -s "$1" -
}
generated_patch() {
    regular "$pin" && head -n 1 "$pin" | grep -Eq '^VERSION "3\.(2[4-9]|30)\.[0-9]+\.[0-9]+"$' &&
        tail -n +2 "$pin" | cmp -s "$template" -
}

# Check these before prompting for credentials and again before committing a
# mode switch. A failed or canceled picker leaves the previous bridge alone.
check_launch() {
    regular "$service" || die 'missing or unexpected InkBot service'
    if exists "$mode" && ! owned_mode; then die "conflicting $mode"; fi
    if ! owned_link "$unit" "$service"; then
        require_free "$unit"
        if systemctl cat inkbot.service >/dev/null 2>&1; then die 'conflicting inkbot.service'; fi
    fi
    if ! owned_link "$patch" "$pin"; then
        [ "$base" = "$package" ] || die 'missing manual QMD link; reinstall'
        require_free "$patch"
    fi
    if exists "$pin"; then
        if [ "$base" = "$package" ] && ! generated_patch; then die "conflicting $pin"; fi
        [ "$(head -n 1 "$pin")" = "VERSION \"$version\"" ] || die 'firmware changed; rebuild the hashtable and reinstall'
    fi
}

stop_bridge() {
    if owned_link "$unit" "$service"; then
        systemctl stop inkbot.service
        rm "$unit"
        systemctl daemon-reload
    fi
    if owned_mode; then rm "$mode"; fi
    for name in $generated_modes; do
        if valid_flags "$base/$name.env" "$name"; then rm "$base/$name.env"; fi
    done
}

# Never descend through a symlink or writable shared parent during purge.
private_parents() {
    for parent do
        [ ! -L "$parent" ] && [ -d "$parent" ] || return 1
        case "$(stat -c '%u:%a' "$parent")" in 0:7[0145][0145]) ;; *) return 1 ;; esac
    done
}

# The Go helper validates every record before deleting any local history,
# queued drafts, study decks or local semantic search store. Invoke only on
# explicit Vellum purge, after stopping the package's own bridge.
purge_history() {
    if [ -L "$HOME/.config" ]; then return 1; fi
    found=0
    for name in inkbot-history inkbot-drafts inkbot-study inkbot-semantic; do
        if exists "$HOME/.config/$name"; then
            found=1
        fi
    done
    if [ "$found" -eq 0 ]; then return 0; fi
    private_parents "$HOME" "$HOME/.config" "$HOME/.vellum" "$HOME/.vellum/share" "$base" || return 1
    for name in inkbot-history inkbot-drafts inkbot-study inkbot-semantic; do
        dir=$HOME/.config/$name
        if exists "$dir"; then
            [ ! -L "$dir" ] && [ -d "$dir" ] && [ "$(stat -c '%u:%a' "$dir")" = 0:700 ] || return 1
        fi
    done
    if exists "$unit" || ! regular "$base/inkbot"; then return 1; fi
    case "$(stat -c '%u:%a:%h' "$base/inkbot")" in 0:700:1|0:755:1) ;; *) return 1 ;; esac
    "$base/inkbot" history-purge >/dev/null 2>&1
}

purge_custom_profiles() {
    dir=$HOME/.config/inkbot-custom
    private_parents "$HOME" "$HOME/.config" || return 0
    if [ ! -L "$dir" ] && [ -d "$dir" ] && [ "$(stat -c '%u:%a' "$dir")" = 0:700 ]; then
        for file in "$dir"/*.json; do
            [ -e "$file" ] || continue
            base_name=$(basename "$file")
            if printf '%s\n' "$base_name" | LC_ALL=C grep -Eq '^(_active|[a-z0-9][a-z0-9_-]{0,31})\.json$' &&
                regular "$file" && [ "$(stat -c '%u:%a:%h' "$file")" = 0:600:1 ]; then
                rm "$file"
            fi
        done
        rmdir "$dir" 2>/dev/null || :
    fi
}

# Legacy booleans allow an optional LF. Named Exa consent requires one.
web_setting() {
    for value in true false; do
        if printf '{"enabled":%s}\n' "$value" | cmp -s - "$1" ||
           printf '{"enabled":%s}' "$value" | cmp -s - "$1"; then return 0; fi
    done
    printf '%s\n' '{"enabled":true,"engine":"exa"}' | cmp -s - "$1"
}

# Access settings include the remembered library and image choices even
# while text is off. Accept only the bridge's exact serialization and LF.
access_setting() {
    for text in true false; do
        for library in true false; do
            for images in true false; do
                if printf '{"text":%s,"library":%s,"images":%s}\n' "$text" "$library" "$images" | cmp -s - "$1"; then
                    return 0
                fi
            done
        done
    done
    return 1
}

# Two decimal sizes (0 or 1..9999), fixed field order and exactly one LF.
# Bound the read to 36..44 bytes; cmp catches NULs and trailing data.
layout_setting() {
    case "$(stat -c '%u:%s' "$1")" in 0:3[6-9]|0:4[0-4]) ;; *) return 1 ;; esac
    IFS= read -r layout < "$1" || return 1
    printf '%s\n' "$layout" | LC_ALL=C grep -Eq '^\{"dock":"(side|bottom)","side":(0|[1-9][0-9]{0,3}),"bottom":(0|[1-9][0-9]{0,3})\}$' &&
        printf '%s\n' "$layout" | cmp -s - "$1"
}

# Exact launcher visibility/placement preference, fixed field order and one LF.
launcher_setting() {
    for value in true false; do
        if printf '{"hideWithToolbar":%s}\n' "$value" | cmp -s - "$1"; then return 0; fi
    done
    printf '%s\n' '{"hideWithToolbar":true,"placement":"rail"}' | cmp -s - "$1"
}

# Remove only known, singly linked private files.
purge_profiles() {
    dir=$HOME/.config/$1
    shift
    private_parents "$HOME" "$HOME/.config" || return 0
    if [ ! -L "$dir" ] && [ -d "$dir" ] && [ "$(stat -c '%u:%a' "$dir")" = 0:700 ]; then
        for name do
            if regular "$dir/$name" && [ "$(stat -c '%u:%a:%h' "$dir/$name")" = 0:600:1 ]; then
                case $dir in
                    "$HOME/.config/inkbot-web") web_setting "$dir/$name" || continue ;;
                    "$HOME/.config/inkbot-access") access_setting "$dir/$name" || continue ;;
                    "$HOME/.config/inkbot-layout") layout_setting "$dir/$name" || continue ;;
                    "$HOME/.config/inkbot-launcher") launcher_setting "$dir/$name" || continue ;;
                esac
                rm "$dir/$name"
            fi
        done
        rmdir "$dir" 2>/dev/null || :
    fi
}

autostart_dir=$HOME/.config/inkbot-autostart
autostart_state=$autostart_dir/state

autostart_unit_body() {
    cat <<'EOF'
[Unit]
Description=InkBot opt-in startup after reboot (guarded)
After=local-fs.target xochitl.service home.mount
RequiresMountsFor=/home/root
Wants=xochitl.service

[Service]
Type=simple
Environment=HOME=/home/root
ExecStart=/home/root/inkbot/inkbot.sh autostart run
RuntimeMaxSec=90

[Install]
WantedBy=multi-user.target
EOF
}

owned_autostart_unit() {
    regular "$autostart_unit" || return 1
    case "$(stat -c '%u:%a:%h' "$autostart_unit")" in 0:600:1|0:644:1) ;; *) return 1 ;; esac
    autostart_unit_body | cmp -s - "$autostart_unit"
}

autostart_manifest_hash() {
    for rel in inkbot inkbot-pdf inkbot.sh inkbot.service inkbot.qmd; do
        regular "$base/$rel" || return 1
        case "$(stat -c '%u:%a:%h' "$base/$rel")" in 0:[4567][0145][0145]:1) ;; *) return 1 ;; esac
    done
    for name in $ui_files; do
        regular "$base/ui/$name.qml" || return 1
        case "$(stat -c '%u:%a:%h' "$base/ui/$name.qml")" in 0:[4567][0145][0145]:1) ;; *) return 1 ;; esac
    done
    (
        cd "$base" || exit 1
        sha256sum inkbot inkbot-pdf inkbot.sh inkbot.service inkbot.qmd \
            ui/ChatOverlay.qml ui/DocumentAccess.qml ui/InkPad.qml \
            ui/KeyButton.qml ui/PageContext.qml ui/RmShot.qml \
            ui/TextKeyboard.qml ui/Transcript.qml ui/Updates.qml
    ) | sha256sum | awk '{print $1}'
}

autostart_hashtab_hash() {
    regular /home/root/xovi/extensions.d/qt-resource-rebuilder.so || return 1
    regular "$qrr/hashtab" && [ -s "$qrr/hashtab" ] || return 1
    sha256sum "$qrr/hashtab" | awk '{print $1}'
}

autostart_health_check() {
    regular "$base/inkbot" && [ -x "$base/inkbot" ] && "$base/inkbot" health-check >/dev/null 2>&1
}

# Strictly parse key=value lines without sourcing untrusted shell syntax.
read_autostart_state() {
    as_enabled=''
    as_mode=''
    as_os_version=''
    as_etc_version=''
    as_manifest=''
    as_hashtab=''
    as_pending_boot=''
    as_reason=''
    private_parents "$HOME" "$HOME/.config" || return 1
    [ ! -L "$autostart_dir" ] && [ -d "$autostart_dir" ] && [ "$(stat -c '%u:%a' "$autostart_dir")" = 0:700 ] || return 1
    regular "$autostart_state" && [ "$(stat -c '%u:%a:%h' "$autostart_state")" = 0:600:1 ] || return 1
    as_size=$(stat -c '%u:%s' "$autostart_state")
    case "$as_size" in 0:[0-9]*) as_size=${as_size#0:} ;; *) return 1 ;; esac
    [ "$as_size" -le 2048 ] || return 1
    as_lines=0
    as_ver=''
    as_seen_etc=0
    as_seen_reason=0
    while IFS='=' read -r k v; do
        as_lines=$((as_lines + 1))
        case "$k" in
            version) [ -z "$as_ver" ] || return 1; as_ver=$v ;;
            enabled) [ -z "$as_enabled" ] || return 1; as_enabled=$v ;;
            mode) [ -z "$as_mode" ] || return 1; as_mode=$v ;;
            os_version) [ -z "$as_os_version" ] || return 1; as_os_version=$v ;;
            etc_version) [ "$as_seen_etc" -eq 0 ] || return 1; as_seen_etc=1; as_etc_version=$v ;;
            manifest_sha256) [ -z "$as_manifest" ] || return 1; as_manifest=$v ;;
            hashtab_sha256) [ -z "$as_hashtab" ] || return 1; as_hashtab=$v ;;
            pending_boot) [ -z "$as_pending_boot" ] || return 1; as_pending_boot=$v ;;
            disarmed_reason) [ "$as_seen_reason" -eq 0 ] || return 1; as_seen_reason=1; as_reason=$v ;;
            *) return 1 ;;
        esac
    done < "$autostart_state"
    [ "$as_lines" -eq 9 ] && [ "$as_ver" = 1 ] && [ "$as_seen_etc" -eq 1 ] && [ "$as_seen_reason" -eq 1 ] || return 1
    case "$as_enabled" in 0|1) ;; *) return 1 ;; esac
    case "$as_mode" in demo|live|chatgpt|openai|openrouter|custom) ;; *) return 1 ;; esac
    printf '%s\n' "$as_os_version" | LC_ALL=C grep -Eq '^3\.(2[4-9]|30)\.[0-9]+\.[0-9]+$' || return 1
    printf '%s\n' "$as_etc_version" | LC_ALL=C grep -Eq '^[A-Za-z0-9._-]{0,64}$' || return 1
    printf '%s\n' "$as_manifest" | LC_ALL=C grep -Eq '^[0-9a-f]{64}$' || return 1
    printf '%s\n' "$as_hashtab" | LC_ALL=C grep -Eq '^[0-9a-f]{64}$' || return 1
    printf '%s\n' "$as_pending_boot" | LC_ALL=C grep -Eq '^[0-9]{1,4}$' || return 1
    printf '%s\n' "$as_reason" | LC_ALL=C grep -Eq '^[a-z0-9_]{0,64}$' || return 1
    return 0
}

write_autostart_state() {
    if ! exists "$HOME/.config"; then
        mkdir -m 700 "$HOME/.config" || return 1
    fi
    private_parents "$HOME" "$HOME/.config" || return 1
    if ! exists "$autostart_dir"; then
        mkdir -m 700 "$autostart_dir" || return 1
    fi
    [ ! -L "$autostart_dir" ] && [ -d "$autostart_dir" ] && [ "$(stat -c '%u:%a' "$autostart_dir")" = 0:700 ] || return 1
    if exists "$autostart_state"; then
        regular "$autostart_state" && [ "$(stat -c '%u:%a:%h' "$autostart_state")" = 0:600:1 ] || return 1
    fi
    as_tmp=$(mktemp "$autostart_dir/.state.XXXXXX") || return 1
    if ! printf 'version=1\nenabled=%s\nmode=%s\nos_version=%s\netc_version=%s\nmanifest_sha256=%s\nhashtab_sha256=%s\npending_boot=%s\ndisarmed_reason=%s\n' \
            "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" > "$as_tmp" ||
        ! chmod 600 "$as_tmp"; then
        rm -f "$as_tmp"
        return 1
    fi
    sync
    if ! mv -f "$as_tmp" "$autostart_state"; then
        rm -f "$as_tmp"
        return 1
    fi
    sync
}

cleanup_autostart_unit() {
    wants_link=$(dirname "$autostart_unit")/multi-user.target.wants/inkbot-autostart.service
    if exists "$autostart_unit"; then
        owned_autostart_unit || return 1
        systemctl disable inkbot-autostart.service >/dev/null 2>&1 || :
        rm -f "$autostart_unit"
        systemctl daemon-reload >/dev/null 2>&1 || :
    elif exists "$wants_link"; then
        systemctl disable inkbot-autostart.service >/dev/null 2>&1 || :
        systemctl daemon-reload >/dev/null 2>&1 || :
    fi
}

purge_autostart_state() {
    private_parents "$HOME" "$HOME/.config" || return 0
    if [ ! -L "$autostart_dir" ] && [ -d "$autostart_dir" ] && [ "$(stat -c '%u:%a' "$autostart_dir")" = 0:700 ]; then
        if exists "$autostart_state"; then
            if read_autostart_state >/dev/null 2>&1; then
                rm "$autostart_state"
            fi
        fi
        rmdir "$autostart_dir" 2>/dev/null || :
    fi
}

autostart_ensure_stock_if_xovi_dropin() {
    dropin=$(dirname "$autostart_unit")/xochitl.service.d/00-xovi.conf
    if exists "$dropin" && [ ! -L "$xovi_stock" ] && [ -x "$xovi_stock" ]; then
        "$xovi_stock" >/dev/null 2>&1 || :
    fi
}

disarm_autostart() {
    disarm_reason=$1
    cleanup_autostart_unit || :
    if [ -n "${as_mode-}" ] && [ -n "${as_os_version-}" ] && [ -n "${as_manifest-}" ] && [ -n "${as_hashtab-}" ]; then
        write_autostart_state 0 "$as_mode" "$as_os_version" "${as_etc_version-}" "$as_manifest" "$as_hashtab" "${as_pending_boot:-0}" "$disarm_reason" >/dev/null 2>&1 || :
    fi
    echo "inkbot: autostart disarmed ($disarm_reason); stock xochitl kept active" >&2
}

autostart_rollback() {
    rollback_reason=$1
    stop_bridge >/dev/null 2>&1 || :
    if [ ! -L "$xovi_stock" ] && [ -x "$xovi_stock" ]; then
        "$xovi_stock" >/dev/null 2>&1 || :
    fi
    if ! systemctl is-active --quiet xochitl.service 2>/dev/null; then
        systemctl restart xochitl.service >/dev/null 2>&1 || :
    fi
    disarm_autostart "$rollback_reason"
}

autostart_check_mode_ready() {
    case "$1" in
        demo) valid_flags "$base/demo.env" demo ;;
        chatgpt) "$base/inkbot" chatgpt-status >/dev/null 2>&1 && valid_flags "$chatgpt_env" chatgpt ;;
        openai|openrouter|custom) "$base/inkbot" -provider "$1" -check-profile >/dev/null 2>&1 && valid_flags "$base/$1.env" "$1" ;;
        live) "$base/inkbot" claude-status >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

autostart_enable() {
    for old in $legacy_apps; do
        for path in "/home/root/$old" "/home/root/.vellum/share/$old" \
                    "$qrr/$old.qmd" "/run/systemd/system/$old.service"; do
            if exists "$path"; then die "found $path; uninstall $old first"; fi
        done
    done
    check_start
    check_launch
    pinned_mode=$(selected_mode) || die 'no active InkBot mode; run inkbot.sh setup or start first'
    autostart_check_mode_ready "$pinned_mode" || die "saved $pinned_mode mode is not ready; run inkbot.sh start $pinned_mode first"
    owned_link "$patch" "$pin" || die 'missing QMD link; run inkbot.sh start first'
    [ ! -L "$xovi_start" ] && [ -x "$xovi_start" ] && [ ! -L "$xovi_stock" ] && [ -x "$xovi_stock" ] ||
        die 'missing /home/root/xovi/start or /home/root/xovi/stock'
    if exists "$autostart_unit" && ! owned_autostart_unit; then
        die "refusing to overwrite unrecognized $autostart_unit"
    fi
    os_ver=$version
    etc_ver=$(read_etc_version)
    printf '%s\n' "$etc_ver" | LC_ALL=C grep -Eq '^[A-Za-z0-9._-]{0,64}$' || die 'unexpected /etc/version format'
    manifest_hash=$(autostart_manifest_hash) || die 'could not verify installed InkBot files'
    hashtab_hash=$(autostart_hashtab_hash) || die 'could not verify XOVI hashtable'
    printf '%s\n' "$manifest_hash" | LC_ALL=C grep -Eq '^[0-9a-f]{64}$' || die 'invalid manifest digest'
    printf '%s\n' "$hashtab_hash" | LC_ALL=C grep -Eq '^[0-9a-f]{64}$' || die 'invalid hashtable digest'
    write_autostart_state 1 "$pinned_mode" "$os_ver" "$etc_ver" "$manifest_hash" "$hashtab_hash" 0 '' ||
        die 'could not save autostart state; check permissions and free space'
    unit_dir=$(dirname "$autostart_unit")
    [ ! -L "$unit_dir" ] && [ -d "$unit_dir" ] || die "missing systemd directory $unit_dir"
    unit_tmp=$(mktemp "$unit_dir/.inkbot-autostart.XXXXXX") || die 'could not create autostart unit temp file'
    if ! autostart_unit_body > "$unit_tmp" || ! chmod 644 "$unit_tmp"; then
        rm -f "$unit_tmp"
        die 'could not write autostart unit'
    fi
    sync
    if ! mv -f "$unit_tmp" "$autostart_unit"; then
        rm -f "$unit_tmp"
        die 'could not install autostart unit'
    fi
    sync
    if ! systemctl daemon-reload || ! systemctl enable inkbot-autostart.service >/dev/null 2>&1; then
        rm -f "$autostart_unit"
        systemctl daemon-reload >/dev/null 2>&1 || :
        write_autostart_state 0 "$pinned_mode" "$os_ver" "$etc_ver" "$manifest_hash" "$hashtab_hash" 0 enable_failed >/dev/null 2>&1 || :
        die 'could not enable inkbot-autostart.service'
    fi
    echo "Enabled opt-in InkBot autostart (mode=$pinned_mode, OS $os_ver). Auto-disarms on OS update, file change, crash loop, or failed health settle."
}

autostart_disable() {
    if exists "$autostart_unit" && ! owned_autostart_unit; then
        die "refusing to remove unrecognized $autostart_unit"
    fi
    cleanup_autostart_unit || die "could not remove $autostart_unit"
    if read_autostart_state >/dev/null 2>&1; then
        write_autostart_state 0 "$as_mode" "$as_os_version" "$as_etc_version" "$as_manifest" "$as_hashtab" 0 disabled_by_user ||
            die 'could not update autostart state'
    fi
    echo 'Disabled InkBot autostart.'
}

autostart_status() {
    unit_ok=0
    if owned_autostart_unit && systemctl is-enabled inkbot-autostart.service >/dev/null 2>&1; then
        unit_ok=1
    fi
    if read_autostart_state >/dev/null 2>&1; then
        if [ "$as_enabled" = 1 ] && [ "$unit_ok" = 1 ]; then
            printf 'autostart: enabled\nmode: %s\npinned_os: %s\npending_boot: %s\nunit: %s\n' \
                "$as_mode" "$as_os_version" "$as_pending_boot" "$autostart_unit"
        elif [ -n "$as_reason" ] && [ "$as_reason" != disabled_by_user ]; then
            printf 'autostart: disarmed\ndisarmed_reason: %s\npinned_os: %s\npending_boot: %s\n' \
                "$as_reason" "$as_os_version" "$as_pending_boot"
        else
            printf 'autostart: disabled\n'
        fi
    else
        printf 'autostart: disabled\n'
    fi
}

autostart_pid_stable() {
    cur_pid=$(systemctl show xochitl.service --property=MainPID --value 2>/dev/null || :)
    case "$cur_pid" in ''|0|*[!0-9]*) return 1 ;; esac
    kill -0 "$cur_pid" 2>/dev/null || return 1
    if [ -n "${1-}" ] && [ "$cur_pid" != "$1" ]; then return 1; fi
    return 0
}

autostart_run() {
    if ! read_autostart_state >/dev/null 2>&1; then
        cleanup_autostart_unit || :
        echo 'inkbot: autostart disarmed (invalid_state); stock xochitl kept active' >&2
        exit 0
    fi
    if [ "$as_enabled" != 1 ]; then
        cleanup_autostart_unit || :
        exit 0
    fi
    # Dead-man's switch 2: boot-crash circuit breaker. Increment BEFORE
    # touching xochitl so one hard reboot always restores stock xochitl.
    new_pending=$((as_pending_boot + 1))
    if [ "$new_pending" -ge 2 ]; then
        as_pending_boot=$new_pending
        autostart_ensure_stock_if_xovi_dropin
        disarm_autostart boot_crash_loop
        exit 0
    fi
    # Dead-man's switch 1: firmware, XOVI hashtable, and InkBot manifest pin.
    cur_os=$(read_os_version)
    cur_etc=$(read_etc_version)
    if [ "$cur_os" != "$as_os_version" ] || [ "$cur_etc" != "$as_etc_version" ]; then
        autostart_ensure_stock_if_xovi_dropin
        disarm_autostart os_version_changed
        exit 0
    fi
    if ! (check_start) >/dev/null 2>&1; then
        autostart_ensure_stock_if_xovi_dropin
        disarm_autostart xovi_check_failed
        exit 0
    fi
    cur_hashtab=$(autostart_hashtab_hash 2>/dev/null || :)
    if [ "$cur_hashtab" != "$as_hashtab" ]; then
        autostart_ensure_stock_if_xovi_dropin
        disarm_autostart hashtab_changed
        exit 0
    fi
    cur_manifest=$(autostart_manifest_hash 2>/dev/null || :)
    if ! owned_link "$patch" "$pin" || [ "$cur_manifest" != "$as_manifest" ]; then
        autostart_ensure_stock_if_xovi_dropin
        disarm_autostart manifest_changed
        exit 0
    fi
    cur_mode=$(selected_mode 2>/dev/null || :)
    if [ "$cur_mode" != "$as_mode" ] || ! autostart_check_mode_ready "$as_mode"; then
        disarm_autostart mode_changed
        exit 0
    fi
    if [ -L "$xovi_start" ] || [ ! -x "$xovi_start" ] || [ -L "$xovi_stock" ] || [ ! -x "$xovi_stock" ]; then
        disarm_autostart xovi_scripts_missing
        exit 0
    fi
    # Persist pending_boot counter atomically + synced BEFORE touching xochitl.
    as_pending_boot=$new_pending
    if ! write_autostart_state 1 "$as_mode" "$as_os_version" "$as_etc_version" "$as_manifest" "$as_hashtab" "$as_pending_boot" ''; then
        disarm_autostart state_write_failed
        exit 0
    fi
    # Dead-man's switch 3: start bridge + XOVI, verify xochitl PID & /health
    # across the settle window, and auto-rollback + auto-disarm on ANY failure.
    if ! "$base/inkbot.sh" start "$as_mode" >/dev/null 2>&1; then
        stop_bridge >/dev/null 2>&1 || :
        disarm_autostart bridge_start_failed
        exit 0
    fi
    if ! "$xovi_start" >/dev/null 2>&1; then
        autostart_rollback xovi_start_failed
        exit 0
    fi
    settle=${INKBOT_AUTOSTART_SETTLE_SEC:-20}
    case "$settle" in ''|*[!0-9]*) settle=20 ;; esac
    if [ "$settle" -gt 120 ]; then settle=120; fi
    grace=5
    if [ "$settle" -lt "$grace" ]; then grace=$settle; fi
    waited=0
    ready=0
    initial_pid=''
    while :; do
        if systemctl is-active --quiet inkbot.service 2>/dev/null &&
            systemctl is-active --quiet xochitl.service 2>/dev/null &&
            autostart_pid_stable '' &&
            autostart_health_check; then
            initial_pid=$cur_pid
            ready=1
            break
        fi
        if [ "$waited" -ge "$grace" ]; then
            break
        fi
        sleep 1
        waited=$((waited + 1))
    done
    if [ "$ready" != 1 ]; then
        autostart_rollback health_check_failed
        exit 0
    fi
    initial_restarts=$(systemctl show xochitl.service --property=NRestarts --value 2>/dev/null || printf '0')
    if [ "$settle" -eq 0 ]; then
        if ! systemctl is-active --quiet inkbot.service 2>/dev/null ||
            ! systemctl is-active --quiet xochitl.service 2>/dev/null ||
            ! autostart_pid_stable "$initial_pid" ||
            [ "$(systemctl show xochitl.service --property=NRestarts --value 2>/dev/null || printf '0')" != "$initial_restarts" ] ||
            ! autostart_health_check; then
            autostart_rollback health_settle_failed
            exit 0
        fi
    else
        settled=0
        while [ "$settled" -lt "$settle" ]; do
            sleep 1
            settled=$((settled + 1))
            if ! systemctl is-active --quiet inkbot.service 2>/dev/null ||
                ! systemctl is-active --quiet xochitl.service 2>/dev/null ||
                ! autostart_pid_stable "$initial_pid" ||
                [ "$(systemctl show xochitl.service --property=NRestarts --value 2>/dev/null || printf '0')" != "$initial_restarts" ] ||
                ! autostart_health_check; then
                autostart_rollback health_settle_failed
                exit 0
            fi
        done
    fi
    as_pending_boot=0
    if ! write_autostart_state 1 "$as_mode" "$as_os_version" "$as_etc_version" "$as_manifest" "$as_hashtab" 0 ''; then
        autostart_rollback state_reset_failed
        exit 0
    fi
    exit 0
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
            cleanup_autostart_unit || :
            if [ "${2-}" = purge ]; then
                if [ ! -L "$HOME/.config" ] && regular "$config"; then rm "$config"; fi
                purge_profiles inkbot-chatgpt config.json
                purge_profiles inkbot-providers openai.json openrouter.json custom.json
                purge_custom_profiles
                purge_autostart_state
                if ! exists "$unit"; then
                    purge_profiles inkbot-web settings.json
                    purge_profiles inkbot-access settings.json
                    purge_profiles inkbot-layout settings.json
                    purge_profiles inkbot-launcher settings.json
                fi
                if ! purge_history; then
                    echo 'InkBot: Could not safely clear all chats, drafts, study decks or semantic search data. Check /home/root/.config/inkbot-{history,drafts,study,semantic} before removing anything.' >&2
                fi
            elif [ ! -L "$HOME/.config" ] && [ ! -L "$HOME/.config/inkbot-history" ] && [ -d "$HOME/.config/inkbot-history" ]; then
                echo 'InkBot: Kept saved chats in /home/root/.config/inkbot-history.'
            fi
            rm "$app"
        fi
        ;;
    setup|resume)
        # Direct callers may not have the standalone installer's hash checks.
        # Don't prompt for keys or resume through a shared writable launcher.
        case "$(stat -c '%u:%a' "$base")" in 0:7[0145][0145]) ;; *) die 'unsafe app directory' ;; esac
        for file in "$base/inkbot.sh" "$base/inkbot" "$service"; do
            regular "$file" || die 'unexpected launch file'
            case "$(stat -c '%u:%a:%h' "$file")" in 0:[4567][0145][0145]:1) ;; *) die 'unsafe launch file' ;; esac
        done
        if [ "$1" = setup ]; then
            [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$2" = --cli ]; } || usage
            check_start
            check_launch
            for name in demo $generated_modes; do
                if [ "$name" = demo ] || exists "$base/$name.env"; then
                    valid_flags "$base/$name.env" "$name" || die "invalid $name selector"
                fi
            done
            # The wizard prompts on stderr; accept exactly one allowlisted line
            # on stdout. A sentinel preserves extra or missing newlines.
            answer=$("$base/inkbot" "$@" && printf .) || exit 1
            suffix=$(printf '\n.')
            selected=${answer%"$suffix"}
            case "$selected" in demo|live|chatgpt|openai|openrouter|custom) ;; *) die 'invalid setup response' ;; esac
        else
            [ "$#" -eq 1 ] || usage
            selected=$(selected_mode) || die 'no previous InkBot mode; run setup'
            # Do not regenerate a missing or damaged selector on resume.
            if [ "$selected" != live ]; then
                valid_flags "$base/$selected.env" "$selected" || die 'invalid previous InkBot mode; run setup'
            fi
        fi
        "$base/inkbot.sh" start "$selected" >/dev/null
        printf '%s\n' "$selected"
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
    configure)
        [ "$#" -eq 2 ] || usage
        case "$2" in openai|openrouter|custom) ;; *) usage ;; esac
        exec "$base/inkbot" -provider "$2" -configure
        ;;
    start)
        [ "$#" -eq 2 ] || usage
        check_start
        case "$2" in
            demo) envfile=$base/demo.env ;;
            chatgpt)
                "$base/inkbot" chatgpt-status >/dev/null || die "run $app/inkbot.sh login first"
                envfile=$chatgpt_env ;;
            openai|openrouter|custom)
                # Validate the private profile offline before replacing the active mode.
                "$base/inkbot" -provider "$2" -check-profile
                envfile=$base/$2.env ;;
            live)
                # The Go validator accepts only the two documented Claude
                # assignments. Never source the file or pass its contents on argv.
                "$base/inkbot" claude-status
                envfile=$config ;;
            *) usage ;;
        esac
        check_launch
        tmp=''
        if ! exists "$pin"; then
            # Only managed installations defer pinning until explicit activation.
            tmp=$(mktemp "$base/.inkbot.XXXXXX")
            trap 'rm -f "$tmp"' EXIT
            write_patch "$template" "$version" > "$tmp"
        fi
        # Generate only a non-secret flag, not an environment copy of the profile.
        if [ "$2" != demo ] && [ "$2" != live ] && ! exists "$envfile"; then
            (set -C; flags "$2" > "$envfile")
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
    autostart)
        [ "$#" -eq 2 ] || usage
        case "$2" in
            enable) autostart_enable ;;
            disable) autostart_disable ;;
            status) autostart_status ;;
            run) autostart_run ;;
            *) usage ;;
        esac
        ;;
    uninstall)
        [ "$#" -eq 1 ] || usage
        [ "$base" = "$app" ] || die 'managed by Vellum; use vellum del inkbot'
        [ ! -L "$app/ui" ] || die 'unexpected UI symlink'
        if exists "$marker"; then
            # Version + one space + 64 lowercase hexadecimal digits + LF.
            marker_size=$((${#app_version} + 66))
            if ! regular "$marker" || [ "$(stat -c '%u:%h:%a:%s' "$marker")" != "0:1:600:$marker_size" ] ||
                ! IFS=' ' read -r registered digest < "$marker" || [ "$registered" != "$app_version" ] ||
                ! printf '%s\n' "$digest" | grep -Eq '^[0-9a-f]{64}$'; then
                die 'unexpected update marker; inspect it before uninstalling'
            fi
        fi
        stop_bridge
        cleanup_autostart_unit || :
        purge_autostart_state
        if owned_link "$patch" "$pin"; then rm "$patch"; fi
        for name in $ui_files; do rm -f "$app/ui/$name.qml"; done
        rm -f "$app/inkbot" "$app/inkbot-pdf" "$service" "$pin" "$app/inkbot.sh" "$app/demo.env" "$app/LICENSE" "$marker"
        rmdir "$app/ui" "$app"
        echo 'Removed InkBot. Kept saved chats, queued drafts, study decks and local semantic search data in /home/root/.config/inkbot-{history,drafts,study,semantic}, Document access and Web settings, panel layout, provider profiles, custom presets, Claude key and ChatGPT authorization.'
        ;;
    *) usage ;;
esac
