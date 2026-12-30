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
ui_files='ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript Updates'

die() { echo "inkbot: $*" >&2; exit 1; }
usage() { die 'usage: inkbot.sh install | setup [--cli] | resume | login | status | logout | configure openai|openrouter|custom | start demo|live|chatgpt|openai|openrouter|custom | stop | uninstall | stage armv7|arm64 NEW_DIR | preflight [--layout-only]'; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
regular() { [ ! -L "$1" ] && [ -f "$1" ]; }
# Keep trailing newlines significant when comparing literal link targets.
owned_link() { [ -L "$1" ] && [ "$(readlink "$1" && printf .)" = "$(printf '%s\n.' "$2")" ]; }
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
esac

# Reject a competing manual lifecycle action while a confirmed in-app
# update owns this installation. The managed layouts never enroll.
app_version=0.18.0
marker=$app/.inkbot-install
if [ "$base" = "$app" ] && exists "$marker"; then
    case "$1" in
        setup|resume|start|stop|login|logout|configure|uninstall)
            [ "$(systemctl show inkbot-update.service --property=LoadState --value)" = not-found ] ||
                die 'an InkBot update is in progress; wait for it to finish' ;;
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
# queued drafts or study decks. Invoke only on explicit Vellum purge, after
# stopping the package's own bridge.
purge_history() {
    if [ -L "$HOME/.config" ]; then return 1; fi
    found=0
    for name in inkbot-history inkbot-drafts inkbot-study; do
        if exists "$HOME/.config/$name"; then
            found=1
        fi
    done
    if [ "$found" -eq 0 ]; then return 0; fi
    private_parents "$HOME" "$HOME/.config" "$HOME/.vellum" "$HOME/.vellum/share" "$base" || return 1
    for name in inkbot-history inkbot-drafts inkbot-study; do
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

# Exact launcher visibility preference, fixed field name and one LF.
launcher_setting() {
    for value in true false; do
        if printf '{"hideWithToolbar":%s}\n' "$value" | cmp -s - "$1"; then return 0; fi
    done
    return 1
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
                purge_profiles inkbot-chatgpt config.json
                purge_profiles inkbot-providers openai.json openrouter.json custom.json
                purge_custom_profiles
                if ! exists "$unit"; then
                    purge_profiles inkbot-web settings.json
                    purge_profiles inkbot-access settings.json
                    purge_profiles inkbot-layout settings.json
                    purge_profiles inkbot-launcher settings.json
                fi
                if ! purge_history; then
                    echo 'InkBot: Could not safely clear all chats, drafts or study decks. Check /home/root/.config/inkbot-{history,drafts,study} before removing anything.' >&2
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
        if owned_link "$patch" "$pin"; then rm "$patch"; fi
        for name in $ui_files; do rm -f "$app/ui/$name.qml"; done
        rm -f "$app/inkbot" "$app/inkbot-pdf" "$service" "$pin" "$app/inkbot.sh" "$app/demo.env" "$app/LICENSE" "$marker"
        rmdir "$app/ui" "$app"
        echo 'Removed InkBot. Kept saved chats, queued drafts and study decks in /home/root/.config/inkbot-{history,drafts,study}, Document access and Web settings, panel layout, provider profiles, custom presets, Claude key and ChatGPT authorization.'
        ;;
    *) usage ;;
esac
