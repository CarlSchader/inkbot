# shellcheck shell=bash
# Bash body for the Home Manager controller. The store is read-only and
# reNix has no user systemd session. Only explicit start publishes a QMD.
set -eu
unset ANTHROPIC_API_KEY ANTHROPIC_MODEL
umask 077
app=/home/root/inkbot
root=$(cd "$(dirname "$0")" && pwd -P)
unit=inkbot-hm.service
link=/run/systemd/system/$unit
patch=/home/root/xovi/exthome/qt-resource-rebuilder/inkbot.qmd

die() { echo "InkBot: $*" >&2; exit 1; }
exists() { [[ -e $1 || -L $1 ]]; }
ourUnit() { [[ -L $link && $(readlink "$link") == "$root/$unit" ]]; }
render() {
    printf 'VERSION "%s"\n; Managed by InkBot Home Manager: %s\n' "$1" "$root"
    cat "$root/inkbot.qmd.in"
}
ourPatch() {
    local first
    [[ -f $patch && ! -L $patch ]] && IFS= read -r first < "$patch" &&
        [[ $first =~ ^VERSION\ \"([0-9.]+)\"$ ]] &&
        render "${BASH_REMATCH[1]}" | cmp -s - "$patch"
}
checkLinks() {
    for path in /home/root/.vellum/share/inkbot /run/systemd/system/inkbot.service; do
        if exists "$path"; then die "remove the other InkBot install first: $path"; fi
    done
    if exists "$link" && ! ourUnit; then die "conflicting unit $link"; fi
    if exists "$patch" && ! ourPatch; then die "conflicting patch $patch"; fi
}
stop() {
    if ourUnit; then
        systemctl stop "$unit"
        rm "$link"
        systemctl daemon-reload
    fi
    if ourPatch; then rm "$patch"; fi
}

[[ $(id -u) == 0 ]] || die 'run on the tablet as root'
case ${1-} in
    check)
        # Pre-switch: allow only an alias belonging to the old HM generation.
        /bin/sh "$root/preflight.sh" preflight --layout-only
        if exists "$app"; then
            [[ -L $app && $app -ef $2 && -f $2/$unit && $(readlink "$app") == /nix/store/*-home-manager-files/inkbot \
                && $(readlink "$2") == /nix/store/*-inkbot-home ]] || die "conflicting $app; remove the old installation first"
            root=$(cd "$2" && pwd -P)
        fi
        checkLinks
        ;;
    start)
        [[ $# == 1 && -L $app && $app -ef $root ]] || die 'use ~/inkbot/inkbotctl start from the active generation'
        checkLinks
        version=$(/bin/sh "$root/preflight.sh" preflight)
        case "$(systemctl is-active inkbot.service 2>/dev/null || :)" in
            active|activating|reloading|deactivating) die 'stop the other InkBot service before starting this one' ;;
        esac
        if ! ourUnit && systemctl cat "$unit" >/dev/null 2>&1; then die "conflicting $unit"; fi
        "$root/launch" --check
        tmp=$(mktemp "${patch%/*}/.inkbot.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        render "$version" > "$tmp"
        if exists "$patch" && ! cmp -s "$tmp" "$patch"; then
            die 'firmware changed; stop InkBot, rebuild the XOVI hashtable and start again'
        fi
        if ! ourUnit; then ln -sT "$root/$unit" "$link"; fi
        if ! systemctl daemon-reload || ! systemctl restart "$unit"; then
            stop
            die 'bridge did not start'
        fi
        if ! exists "$patch" && ! ln -T "$tmp" "$patch"; then
            stop
            die 'could not publish the QMD; bridge stopped'
        fi
        echo 'Check http://127.0.0.1:47831/health before starting XOVI manually.'
        ;;
    stop) stop ;;
    *) die 'usage: ~/inkbot/inkbotctl start|stop' ;;
esac
