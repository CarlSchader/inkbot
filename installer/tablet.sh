#!/bin/sh
# Embedded by build.sh. The desktop supplies only fixed commands and checked
# archives. probe/stage/clean run from stdin; everything else runs from stage.
# Each guard below rejects the action if *any* condition is false.
# shellcheck disable=SC2015
set -eu
umask 077
unset BASH_ENV ENV
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/home/root LC_ALL=C
cd "$HOME"
app=$HOME/inkbot
marker=$app/.inkbot-install
xovi=$HOME/xovi
qrr=$xovi/exthome/qt-resource-rebuilder
unit=/run/systemd/system/inkbot.service
drop=/etc/systemd/system/xochitl.service.d
service=inkbot-setup.service
app_version=0.20.0
legacy_components='ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript'
components="$legacy_components Updates"

fail() { echo "InkBot: $*" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
link() { [ -L "$1" ] && [ "$(readlink "$1" && printf .)" = "$(printf '%s\n.' "$2")" ]; }
dir() {
    [ -d "$1" ] && [ ! -L "$1" ] || return 1
    case $(stat -c '%u:%a' "$1") in 0:7[0145][0145]) ;; *) return 1 ;; esac
}
file() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    case $(stat -c '%u:%h:%a' "$1") in 0:1:[4567][0145][0145]) ;; *) return 1 ;; esac
}
# Names are compared as literals, including hidden files. Never list unknown
# contents (which might identify private user files) in diagnostics.
only() {
    here=$1; shift
    for entry in "$here"/* "$here"/.[!.]* "$here"/..?*; do
        exists "$entry" || continue
        for allowed do [ "${entry##*/}" != "$allowed" ] || continue 2; done
        return 1
    done
}
sha() { sha256sum | cut -c1-64; }
prop() { systemctl show "$1" --property="$2" --value; }
idle() { [ "$(prop "$service" LoadState)" = not-found ] || fail 'A setup job is still present. Wait for it to finish.'; }

# No probing of the library, user settings, service environment or logs.
[ "$(id -u)" = 0 ] && [ -x /usr/bin/xochitl ] && dir "$HOME" || fail 'Expected root on a reMarkable.'
case "$(uname -m):$(cat /sys/devices/soc0/machine)" in
    armv7l:*'reMarkable 1.0'*|armv7l:*'reMarkable 2.0'*)
        arch=armv7
        current=@ARMV7_SHA256@
        old04=655d7d3388a7f08206e489e552576e92854c789bb8d317c6b29ebd764cd84960
        old05=d56839bf67c941c4960bab29ca98dc82fe9e8793eb16c2cd72bf708cabf21a27
        old06=b5d6177167494f939f0e2b68aa99a15d3f54a1f5b435658c8fa94483020bd35c
        old07=c0ed9672a5fea3104a537603075da0b2372072093751bb845d46833f5c5d2dfb
        old071=0b8bf66ab2d6ee1aeb278f3c2cc5e620c4fdac6735aa8d9e99821952045927ea
        old08=0e70adf6582bb83f61f38ff605075e95fb29b73cd2f57cc512fc0af61b4241ce
        old09=a227be41e1296c2037fd0f0e6c8b292ddbe6ca247ec2aa77546dd9c82df6e0ab
        old010=72854b8b3326786c77a2a02788a80e0659a5ca4a683b78ac487d30078b6a1bc7
        old011=ca7ef05f27d8a3745789ea5ae3a83b79401c1deb027f306d6dd540130ce2be25
        old012=eb0f5a0d6d135a258bac47fcd131143e30e9987bb146c0d908492ae726316579
        old013=f3b7a2e66bd93d374cb5d71428b0b6e48942b2ed31692a526c8604a955847ae3
        old014=c58864f9795d2dfb80c9d4dc0dbe8ef14573d524ee98f2ee54a559a1e43af465
        old0141=5c94c5d069a3dea7319852b08a3a5d11f5330c5be69d4bb941f239344c573eaa
        old015=8cff91f8a2c47f773f6be5571afad77a1c9fb14bec97bab5a54bb4252484162c
        old016=86b1e6fe322a10925bd424a2fab62cabdcf4919c5a90a42f40670fa9ea38c6da
        old017=7bf6c7ab165eedadbba1dd47a09b988336cccc6ba0642d2d5337ffe4f8f9bfd6
        old018=1ea6cfdac427b22046c385accf57761d60bf0a83f679684bf590948a18b9ca34
        old019=e7ca045ed08a5ddcbfa5c9ff5ba291f37441c8f7870afb56af37cd90950bc064
        release=9aa00537ad41e9be0c3151992bfc25106465318cf5bb4c41cf59b3ddd4866377
        runtime=858758121b2dcb1e5d1690a82264bcdbbaffaa3afd14c81147bff023d986b5fd ;;
    aarch64:*Ferrari*|aarch64:*Chiappa*|aarch64:*Tatsu*)
        arch=arm64
        current=@ARM64_SHA256@
        old04=793f4d6b00063c4273c44ab8aab4d81872b0b658250c1ea1ab4ad687eba71721
        old05=1c5020247000d2ec6f65785d1217bac800ece57dc9c9712400aba881c01f0608
        old06=5db791742436c5ab95e92189581ffe37a95041e693668bbac298f214c330898a
        old07=7fdb29a8837276d314c56ee6ae5fd10bd091802e01f52fc02aad261a5a44abed
        old071=e9e507d1f99d7e983839fe1df6d173f6629cd7fe8fd06ebc8dbb49c2f410812a
        old08=d2462d4a62c5adba2359037ea4ade5112c9d53c0dbe6449a9834305a39f9bcf4
        old09=6670c69e8eda943d188e3cfe3273e5116af98766ddbe7c141705a42e98d8459b
        old010=5f033cfe75d089f2e4d892ed77fde92e9120691ea3b4c0d354d3019891037f34
        old011=1f4238fc649fdba0a5e2eedc4012018daf1dc19b3875acd13ba625aca4c0192b
        old012=faac5d928016f25034c8912b8bfb5b710c7573e28e71b23ff0adecbe96017f2d
        old013=f09ad7c90c6b13c5bd5e8d103ec19a81e014eeffbf654f12e59db8859b76483b
        old014=99c3285d4b754d26771d0254757e14b1271f523ca61db5c023ab746914ed237e
        old0141=1f02810d70505697508efb320768dfc30720075b10181c721046320dccb91d3a
        old015=eea714e86962148aa3b718105874e45dd86079c2981a8ae3b203a5e06706771d
        old016=96c95389ce1acaaaf51d6dcaf6a6219f96311a4b329fe7757a2e70b5a17a20bc
        old017=c7eaf5fbc5a47df4f1e4e225646ab05881ca66931cdb8c3f2c16b38b284802cf
        old018=11ceddfd97cc3bdbca9809584fd2dc29e5cf80018e7f13bd61081f00b1eb00a3
        old019=71061bcf3c41b46b9b712923e388646953ef84a399cd145855b5955ef66b6a02
        release=32d64d1262ddc984e3235c7d0340a398fe6d5b3efa6a979865f5977b32630d27
        runtime=7bd9e13c3c6bdf635e7aa1940e55a9cea3e6b7bd8b15b662c430eb93961127d0 ;;
    *) fail 'Unsupported tablet model or architecture.' ;;
esac
version=$(awk -F= '$1=="IMG_VERSION" {gsub(/"/,"",$2); print $2; exit}' /etc/os-release)
printf '%s\n' "$version" | grep -Eq '^3\.(2[4-9]|30)\.[0-9]+\.[0-9]+$' || fail 'Expected firmware 3.24 through 3.30.'

# The same order as build.sh and the in-app update job, before VERSION
# pinning. The two supported legacy releases had no Updates.qml.
app_digest() {
    for f in inkbot inkbot-pdf inkbot.sh inkbot.service LICENSE; do sha < "$1/$f"; done
    tail -n +2 "$1/inkbot.qmd" | sha
    for f in $2; do sha < "$1/ui/$f.qml"; done
}
app_file() {
    file "$1" && { [ "$layout" = "$legacy_components" ] || [ "$(stat -c %a "$1")" = "$2" ]; }
}
check_app() {
    provider=''
    if ! exists "$app"; then
        ! exists "$unit" && ! exists "$qrr/inkbot.qmd" || fail 'Found leftover InkBot links; check the manual guide.'
        installed=absent
        return
    fi
    dir "$app" && dir "$app/ui" && only "$app" inkbot inkbot-pdf inkbot.sh inkbot.service LICENSE inkbot.qmd ui \
        .inkbot-install demo.env chatgpt.env openai.env openrouter.env custom.env mode.env || fail 'Expected a standalone InkBot install. Use the original installation method.'
    layout=$legacy_components
    if exists "$app/ui/Updates.qml"; then
        layout=$components
        [ "$(stat -c %a "$app")" = 700 ] && [ "$(stat -c %a "$app/ui")" = 700 ] || fail 'Expected a private InkBot installation.'
    fi
    set --
    for name in $layout; do set -- "$@" "$name.qml"; done
    only "$app/ui" "$@" || fail 'Unexpected InkBot UI files.'
    for name in "$@"; do app_file "$app/ui/$name" 600 || fail 'Unexpected InkBot UI file.'; done
    for name in inkbot inkbot-pdf inkbot.sh; do app_file "$app/$name" 700 || fail 'Unexpected executable.'; done
    for name in inkbot.service LICENSE inkbot.qmd demo.env; do app_file "$app/$name" 600 || fail 'Unexpected InkBot file.'; done
    [ -x "$app/inkbot" ] && [ -x "$app/inkbot-pdf" ] && [ -x "$app/inkbot.sh" ] &&
        link "$qrr/inkbot.qmd" "$app/inkbot.qmd" && [ "$(head -n 1 "$app/inkbot.qmd")" = "VERSION \"$version\"" ] ||
        fail 'Unexpected app layout or firmware change. Follow the manual upgrade guide.'
    digest=$(app_digest "$app" "$layout" | sha)
    # Identify releases by the independently pinned payload, never by the
    # marker alone. A manual copy can be missing its marker.
    case $digest in
        "$current") installed=$app_version ;;
        "$old019") installed=0.19.0 ;;
        "$old018") installed=0.18.0 ;;
        "$old017") installed=0.17.0 ;;
        "$old016") installed=0.16.0 ;;
        "$old015") installed=0.15.0 ;;
        "$old0141") installed=0.14.1 ;;
        "$old014") installed=0.14.0 ;;
        "$old013") installed=0.13.0 ;;
        "$old012") installed=0.12.0 ;;
        "$old011") installed=0.11.0 ;;
        "$old010") installed=0.10.0 ;;
        "$old09") installed=0.9.0 ;;
        "$old08") installed=0.8.0 ;;
        "$old071") installed=0.7.1 ;;
        "$old07") installed=0.7.0 ;;
        "$old06") installed=0.6.0 ;;
        "$old05") installed=0.5.0 ;;
        "$old04") installed=0.4.0 ;;
        *) fail 'Modified or different app release. Use its matching setup script or original installation method.' ;;
    esac
    case $installed in
        0.4.0|0.5.0)
            [ "$layout" = "$legacy_components" ] && ! exists "$marker" || fail 'Unexpected legacy layout.' ;;
        *)
            [ "$layout" = "$components" ] || fail 'Incomplete release.'
            if exists "$marker"; then
                app_file "$marker" 600 && printf '%s %s\n' "$installed" "$digest" | cmp -s - "$marker" || fail 'Invalid update registration.'
            elif [ "$installed" = "$app_version" ]; then
                installed=manual
            fi ;;
    esac
    if [ "$installed" != "$app_version" ] && [ "$installed" != manual ] && exists "$HOME/.inkbot-previous-$installed"; then
        fail "Existing $installed backup; refusing to overwrite."
    fi
    # Only generated non-secret selectors may be carried across an upgrade.
    for mode in demo chatgpt openai openrouter custom; do
        flag=$app/$mode.env
        exists "$flag" || continue
        case $mode in demo|chatgpt) arg=-$mode ;; *) arg="-provider $mode" ;; esac
        app_file "$flag" 600 && printf 'INKBOT_FLAGS=%s\n' "$arg" | cmp -s "$flag" - || fail 'Unrecognized bridge selector.'
        if link "$app/mode.env" "$flag"; then provider=$mode; fi
    done
    if link "$app/mode.env" "$HOME/.config/inkbot.env"; then provider=anthropic; fi
    if exists "$app/mode.env" && [ -z "$provider" ]; then fail 'Unrecognized mode link.'; fi
}

# The pinned upstream start/stock scripts iterate services and execute hook
# scripts. Check every active input before running them, not just xovi.so.
service_layout() {
    dir "$1" && link "$1/extensions.d" "$xovi/extensions.d" && link "$1/exthome" "$xovi/exthome" &&
        file "$1/qt-resource-rebuilder.conf" && only "$1" extensions.d exthome qt-resource-rebuilder.conf "$2"
}
check_xovi() {
    for sub in . exthome exthome/qt-resource-rebuilder extensions.d services scripts; do dir "$xovi/$sub" || return 1; done
    [ ! -L "$xovi" ] && [ -x "$xovi/start" ] && [ -x "$xovi/stock" ] && [ -x "$xovi/rebuild_hashtable" ] &&
        only "$xovi/extensions.d" qt-resource-rebuilder.so && only "$xovi/services" xochitl.service &&
        service_layout "$xovi/services/xochitl.service" '' && only "$qrr" hashtab inkbot.qmd || return 1
    for sub in pre-start post-start pre-stock post-stock; do
        dir "$xovi/scripts/$sub" && only "$xovi/scripts/$sub" || return 1
    done
    set -- xovi.so extensions.d/qt-resource-rebuilder.so start stock rebuild_hashtable services/xochitl.service/qt-resource-rebuilder.conf
    for f do file "$xovi/$f" || return 1; done
    [ "$(for f do sha < "$xovi/$f"; done | sha)" = "$runtime" ]
}
check_table() {
    file "$qrr/hashtab" && [ -s "$qrr/hashtab" ] || return 1
    key=$(printf '%08x' "${#version}")$(printf '%s' "$version" | hexdump -v -e '1/1 "%02x"')
    hexdump -v -n 128 -e '1/1 "%02x"' "$qrr/hashtab" | grep -Fq "$key" &&
        tr '\000' '\n' < "$qrr/hashtab" | grep -Fq '/qml/device/view/documentview/DocumentView.qml'
}
runtime_mount() {
    awk -v d="$drop" '$5==d {n++; if (/ - tmpfs /) t++} END {exit !(n==1 && t==1)}' /proc/self/mountinfo
}
check_ui() {
    systemctl is-active --quiet xochitl.service && [ "$(prop xochitl.service NeedDaemonReload)" = no ] &&
        [ "$(prop xochitl.service NRestarts)" = 0 ] || return 1
    pid=$(prop xochitl.service MainPID)
    case $pid in ''|0|*[!0-9]*) return 1 ;; esac
    link "/proc/$pid/exe" /usr/bin/xochitl || return 1
    paths=$(prop xochitl.service DropInPaths) || return 1
    # Stock firmware may also have its own vendor override.
    paths=${paths%/usr/lib/systemd/system/xochitl.service.d/xochitl-service-override.conf}
    case ${paths% } in
        '')
            if exists "$drop"; then dir "$drop" && only "$drop" || return 1; fi
            awk -v d="$drop" '$5==d {exit 1}' /proc/self/mountinfo || return 1
            ui=stock ;;
        "$drop/00-xovi.conf $drop/qt-resource-rebuilder.conf")
            service_layout "$drop" 00-xovi.conf && file "$drop/00-xovi.conf" &&
                [ "$(sha < "$drop/00-xovi.conf")" = 709b65cd44766e98763e00577bfbe7d8f36f55c0f34894bfdbf0663d56b12a7a ] &&
                cmp -s "$drop/qt-resource-rebuilder.conf" "$xovi/services/xochitl.service/qt-resource-rebuilder.conf" || return 1
            runtime_mount || return 1
            ui=active ;;
        *) return 1 ;;
    esac
    awk -v root="$xovi" -v ui="$ui" '
        /\/(xovi|qt-resource-rebuilder)\.so/ {
            if ($6==root "/xovi.so" && NF==6) x=1
            else if ($6==root "/extensions.d/qt-resource-rebuilder.so" && NF==6) q=1
            else bad=1
        }
        END {exit (bad || (ui=="stock" ? x || q : !x || !q))}' "/proc/$pid/maps"
}
probe() {
    [ "$(prop inkbot-update.service LoadState)" = not-found ] || fail 'An in-app update is in progress. Wait for it to finish.'
    # Some stock firmware ships /etc/systemd/system as root:root 0775.
    dir "${unit%/*}" || fail 'Unexpected runtime service directory.'
    if ! dir "${drop%/*}"; then
        [ -d "${drop%/*}" ] && [ ! -L "${drop%/*}" ] && [ "$(stat -c '%u:%g:%a' "${drop%/*}")" = 0:0:775 ] ||
            fail 'Unexpected UI service directory.'
    fi
    for path in "$unit.d" "${drop%/*}/inkbot.service.d" /usr/lib/systemd/system/inkbot.service.d; do
        if exists "$path"; then fail 'Found an InkBot service override. Use the original installation method.'; fi
    done
    for name in rm-agent inkcolumn; do
        if systemctl is-active --quiet "$name.service"; then fail 'Stop the old chat bridge first.'; fi
        for path in "$HOME/$name" "$HOME/.vellum/share/$name" "$qrr/$name.qmd" "/run/systemd/system/$name.service"; do
            if exists "$path"; then fail 'Remove legacy rm-agent or InkColumn first.'; fi
        done
    done
    for path in "$HOME/.vellum/share/inkbot" "$HOME/.vellum/share/xovi" "$app/inkbot-hm.service"; do
        if exists "$path"; then fail 'Use Vellum or Home Manager for this installation.'; fi
    done
    if exists "$xovi"; then
        check_xovi || fail 'Need unmodified standalone XOVI v19-23052026 with only qt-resource-rebuilder enabled. Use the manual guide.'
        check_table || fail 'Missing or stale XOVI table. Save work, rebuild manually and check firmware.'
        framework=ready
    else
        framework=absent
    fi
    check_app
    if exists "$unit"; then
        link "$unit" "$app/inkbot.service" && [ "$(prop inkbot.service FragmentPath)" = "$unit" ] &&
            [ -z "$(prop inkbot.service DropInPaths)" ] && [ "$(prop inkbot.service NeedDaemonReload)" = no ] || fail 'Conflicting runtime unit.'
    else
        [ "$(prop inkbot.service LoadState)" = not-found ] || fail 'An existing service owns inkbot.service.'
    fi
    check_ui || fail 'Unsupported or inactive notebook UI. Return to stock and check the manual guide.'
    [ "$ui" = stock ] || [ "$framework" = ready ] || fail 'Inconsistent XOVI state.'
}

# Check the actual service, not just a socket. Neither raw headers, the
# random bridge session nor any response bytes ever go to the SSH client.
healthy() {
    [ -n "$provider" ] && link "$unit" "$app/inkbot.service" && systemctl is-active --quiet inkbot.service || return 1
    pid=$(prop inkbot.service MainPID)
    case $pid in ''|0|*[!0-9]*) return 1 ;; esac
    link "/proc/$pid/exe" "$app/inkbot" || return 1
    printf 'GET /health HTTP/1.0\r\nHost: 127.0.0.1:47831\r\n\r\n' | nc 127.0.0.1 47831 | awk -v p="$provider" '
        NR==1 {ok=($0 ~ /^HTTP\/1\.[01] 200 /)}
        body {
            n++; sub(/,"documents":true/, ""); sub(/,"rmShot":true/, ""); sub(/,"streaming":true/, "")
            sub(/,"session":"[0-9a-f]+"/, "")
            good=($0=="{\"demo\":" (p=="demo"?"true":"false") ",\"ok\":true,\"provider\":\"" p "\"}")
        }
        /^\r?$/ {body=1}
        END {exit !(ok && n==1 && good)}'
}

stage_dir() {
    work=$1
    case $work in "$HOME"/.inkbot-setup.????????) ;; *) fail 'Invalid staging path.' ;; esac
    case ${work##*.} in *[!a-zA-Z0-9]*) fail 'Invalid staging path.' ;; esac
    dir "$work" && [ "$(stat -c %a "$work")" = 700 ] && file "$work/.owner" &&
        [ "$(cat "$work/.owner")" = "inkbot-$app_version" ] || fail 'Not a private InkBot staging directory.'
}
cleanup() {
    idle
    stage_dir "$1"
    only "$work" .owner .inkbot-install tablet.sh inkbot.tar.gz xovi.tar.gz inkbot-bundle xovi candidate || fail 'Unexpected staging files; leaving them alone.'
    awk -v d="$work" '$5==d || index($5,d"/")==1 {exit 1}' /proc/self/mountinfo || fail 'Mounted staging directory.'
    rm -rf "$work"
}

# Only the approved transition runs in a bounded transient unit, independent
# of the SSH connection. Recover stock even when rebuilding fails/times out.
recover() {
    trap - EXIT INT TERM HUP
    set +e
    if [ "$rebuilding" = yes ]; then systemctl start xochitl.service; fi
    # The official stock script may have detached its tmpfs before a
    # daemon-reload/start failure. Never retry while the bad mount remains.
    if [ "$restoring" = yes ] && ! runtime_mount; then
        systemctl daemon-reload && systemctl start xochitl.service
    fi
    if [ "$switching" = yes ]; then
        if exists "$backup"; then
            if exists "$app"; then mv "$app" "$work/candidate" || exit 1; fi
            mv "$backup" "$app" || exit 1
        fi
        if [ "$running" = yes ]; then systemctl start inkbot.service; fi
    fi
    if [ "$added" = yes ] && ! exists "$app"; then mv "$xovi" "$work/xovi"; fi
}
# Only enroll an exact, independently pinned release, never a self-built
# archive. Publish the complete marker without overwriting an existing file.
enroll() {
    [ "$installed" = manual ] && [ "$framework" = ready ] && ! exists "$marker" || fail 'Not an unregistered official release.'
    (set -C; printf '%s %s\n' "$app_version" "$current" > "$work/.inkbot-install")
    ln "$work/.inkbot-install" "$marker"
    rm "$work/.inkbot-install"
    check_app
    [ "$installed" = "$app_version" ] || fail 'Update registration failed.'
}
install() {
    probe
    case $installed in absent|0.4.0|0.5.0|0.6.0|0.7.0|0.7.1|0.8.0|0.9.0|0.10.0|0.11.0|0.12.0|0.13.0|0.14.0|0.14.1|0.15.0|0.16.0|0.17.0|0.18.0|0.19.0) ;; *) fail 'Not eligible for installation.' ;; esac
    [ "$installed $framework $ui" = "$*" ] || fail 'Installation changed. Run setup again.'
    file "$work/inkbot.tar.gz" && [ "$(sha < "$work/inkbot.tar.gz")" = @APP_SHA256@ ] || fail 'Invalid InkBot archive.'
    ! exists "$work/inkbot-bundle" && ! exists "$work/candidate" || fail 'Already extracted.'
    tar -xzf "$work/inkbot.tar.gz" -C "$work"
    helper=$work/inkbot-bundle/inkbot.sh
    rebuilding=no switching=no added=no running=no restoring=no
    trap recover EXIT
    trap 'exit 1' INT TERM HUP
    if [ "$framework" = absent ]; then
        file "$work/xovi.tar.gz" && [ "$(sha < "$work/xovi.tar.gz")" = "$release" ] &&
            ! exists "$work/xovi" && ! exists /tmp/xovi-hashtab || fail 'Check the XOVI archive and temporary directory.'
        tar -xzf "$work/xovi.tar.gz" -C "$work"
        ! exists "$xovi" || fail 'XOVI already present.'
        mv "$work/xovi" "$xovi"
        added=yes
        check_xovi || fail 'Unsupported XOVI runtime.'
        rebuilding=yes
        printf '\n' | "$xovi/rebuild_hashtable"
        systemctl start xochitl.service
        rebuilding=no
    elif [ "$ui" = active ]; then
        restoring=yes
        /bin/bash -e "$xovi/stock"
    fi
    check_ui && [ "$ui" = stock ] || fail 'Could not verify stock UI.'
    restoring=no
    "$helper" preflight
    if [ "$installed" = absent ]; then
        "$helper" install
    else
        # Keep existing public links in place. Never copy a key or profile.
        "$helper" stage "$arch" "$work/candidate"
        { printf 'VERSION "%s"\n' "$version"; cat "$work/inkbot-bundle/inkbot.qmd"; } > "$work/candidate/inkbot.qmd"
        [ "$(app_digest "$work/candidate" "$components" | sha)" = "$current" ] || fail 'Invalid replacement.'
        # The existing runtime unit link survives the directory swap. Keep
        # the identical file's exact mtime so systemd does not see a change.
        cmp -s "$app/inkbot.service" "$work/candidate/inkbot.service" || fail 'Service definition changed.'
        touch -r "$app/inkbot.service" "$work/candidate/inkbot.service"
        [ "$(stat -c %y "$app/inkbot.service")" = "$(stat -c %y "$work/candidate/inkbot.service")" ] || fail 'Could not preserve service timestamp.'
        for mode in chatgpt openai openrouter custom; do
            if exists "$app/$mode.env"; then
                cp "$app/$mode.env" "$work/candidate/"
                chmod 600 "$work/candidate/$mode.env"
            fi
        done
        if [ -n "$provider" ]; then ln -s "$(readlink "$app/mode.env")" "$work/candidate/mode.env"; fi
        backup=$HOME/.inkbot-previous-$installed
        ! exists "$backup" || fail 'Backup path is occupied.'
        switching=yes
        if exists "$unit"; then
            if systemctl is-active --quiet inkbot.service; then running=yes; fi
            # Cancel a pending automatic restart as well as an active process.
            systemctl stop inkbot.service
        fi
        mv "$app" "$backup"
        mv "$work/candidate" "$app"
    fi
    probe
    [ "$installed" = manual ] && "$app/inkbot.sh" preflight || fail 'Post-install verification failed.'
    enroll
    trap - EXIT INT TERM HUP
}
require_app() {
    probe
    [ "$installed" = "$app_version" ] && [ "$framework" = ready ] || fail 'Run the installer first.'
}
undo_activation() {
    trap - EXIT INT TERM HUP
    # Called only after stock was verified. Recheck that the just-created
    # runtime is a single tmpfs and the pinned stock script is still safe.
    if runtime_mount && check_xovi; then
        /bin/bash -e "$xovi/stock"
    fi
}
job() {
    case $1 in
        install) shift; install "$@" ;;
        register) probe; enroll ;;
        activate|health)
            require_app
            i=0
            until healthy; do i=$((i+1)); [ "$i" -lt 8 ] || exit 1; sleep 1; done
            if [ "$1" = activate ]; then
                [ "$ui" = stock ] || fail 'UI already active.'
                trap undo_activation EXIT
                trap 'exit 1' INT TERM HUP
                # Stock has no drop-in mount to remove. Skip upstream's
                # unconditional umount and fail *before* copying any files if
                # its runtime tmpfs mount fails; never write through to disk.
                /bin/bash -ec 'umount() { :; }; source /home/root/xovi/start'
                i=0
                until check_ui && [ "$ui" = active ]; do i=$((i+1)); [ "$i" -lt 15 ] || exit 1; sleep 1; done
                started=$pid
                sleep 5
                check_ui && [ "$ui" = active ] && [ "$pid" = "$started" ] || fail 'Notebook UI did not remain stable.'
                healthy
                trap - EXIT INT TERM HUP
            fi ;;
        *) exit 1 ;;
    esac
}
run_job() {
    idle
    case $1 in install) seconds=240 ;; activate) seconds=75 ;; health|register) seconds=20 ;; esac
    systemd-run --quiet --wait --collect --unit="$service" --property=Type=exec \
        --property=RuntimeMaxSec="$seconds" --property=TimeoutStopSec=45 --property=KillMode=control-group \
        --property=StandardOutput=null --property=StandardError=null \
        /bin/sh "$work/tablet.sh" job "$@" || fail "Could not verify $1. Check the tablet and manual recovery guide before retrying."
}

case ${1-} in
    probe) [ "$#" = 1 ]; idle; probe; printf '%s %s %s %s\n' "$arch" "$installed" "$framework" "$ui"; exit ;;
    stage)
        [ "$#" = 1 ]; idle; probe
        work=$(mktemp -d "$HOME/.inkbot-setup.XXXXXXXX")
        printf 'inkbot-%s\n' "$app_version" > "$work/.owner"
        printf '%s\n' "$work"; exit ;;
    clean) [ "$#" = 2 ]; cleanup "$2"; exit ;;
esac
stage_dir "${0%/*}"
file "$work/tablet.sh" || fail 'Missing setup helper.'
case ${1-} in
    install) [ "$#" = 4 ]; run_job "$@" ;;
    register) [ "$#" = 1 ]; run_job register ;;
    setup|resume)
        case "$*" in setup|'setup --cli'|resume) ;; *) exit 1 ;; esac
        idle; require_app; exec "$app/inkbot.sh" "$@" ;;
    health) [ "$#" = 1 ]; run_job health; check_app; printf '%s\n' "$provider" ;;
    activate) [ "$#" = 1 ]; run_job activate ;;
    job) shift; job "$@" ;;
    *) fail 'Unknown setup action.' ;;
esac
