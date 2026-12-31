#!/bin/sh
# Synthetic tablet protocol and lifecycle tests. No root, real services,
# mounts, SSH, network requests, tablet files or upstream binaries.
set -eu
umask 077
cd "$(dirname "$0")/.."
lab=$(mktemp -d /tmp/inkbot-standalone.XXXXXXXX)
trap 'rm -rf "$lab"' EXIT
export lab TEST_SH="${TEST_SH:-/bin/sh}" LC_ALL=C
home=$lab/home
app=$home/inkbot
backup=$home/.inkbot-previous-0.4.0
backup05=$home/.inkbot-previous-0.5.0
marker=$app/.inkbot-install
xovi=$home/xovi
qrr=$xovi/exthome/qt-resource-rebuilder
bundle=$lab/inkbot-bundle
fixture=$lab/fixture/xovi
mkdir -p "$lab/bin" "$lab/system" "$lab/proc/123" "$lab/proc/456" "$home" "$bundle/ui"
: > "$lab/mountinfo"; : > "$lab/proc/123/maps"; : > "$lab/events"
: > "$lab/xochitl"; chmod 700 "$lab/xochitl"
ln -s "$app/inkbot" "$lab/proc/456/exe"
ln -s "$lab/xochitl" "$lab/proc/123/exe"

# Intercept every service, clock, identity and networking command by absolute
# path. Path rewriting is confined to test copies of the tablet scripts.
cat > "$lab/bin/systemctl" <<'MOCK'
#!/bin/sh
set -eu
case "$*" in
    'show inkbot-setup.service --property=LoadState --value')
        if [ -f "$lab/busy" ]; then echo loaded; else echo not-found; fi ;;
    'show inkbot-update.service --property=LoadState --value')
        if [ -f "$lab/updating" ]; then echo loaded; else echo not-found; fi ;;
    'show inkbot.service --property=LoadState --value') echo not-found ;;
    'show inkbot.service --property=FragmentPath --value') echo "$lab/system/inkbot.service" ;;
    'show inkbot.service --property=DropInPaths --value') echo ;;
    'show xochitl.service --property=DropInPaths --value')
        if [ -d "$lab/drop" ]; then printf '%s ' "$lab/drop/00-xovi.conf" "$lab/drop/qt-resource-rebuilder.conf"; fi
        echo /usr/lib/systemd/system/xochitl.service.d/xochitl-service-override.conf ;;
    'show xochitl.service --property=MainPID --value') echo 123 ;;
    'show inkbot.service --property=MainPID --value') echo 456 ;;
    'show xochitl.service --property=NRestarts --value')
        if [ -d "$lab/drop" ] && [ -f "$lab/crash" ]; then echo 1; else echo 0; fi ;;
    'show xochitl.service --property=NeedDaemonReload --value') echo no ;;
    'show inkbot.service --property=NeedDaemonReload --value')
        if [ -f "$lab/unit-mtime" ] && [ "$(stat -c %y "$lab/home/inkbot/inkbot.service")" != "$(cat "$lab/unit-mtime")" ]; then echo yes; else echo no; fi ;;
    'is-active --quiet xochitl.service') [ ! -f "$lab/stopped" ] ;;
    'is-active --quiet inkbot.service') [ -f "$lab/running" ] ;;
    'is-active rm-agent.service'|'is-active inkcolumn.service'|'is-active --quiet rm-agent.service'|'is-active --quiet inkcolumn.service') exit 3 ;;
    'stop inkbot.service') echo bridge-stop >> "$lab/events"; rm -f "$lab/running" ;;
    'start inkbot.service') echo bridge-start >> "$lab/events"; : > "$lab/running" ;;
    'start xochitl.service') echo stock-recovery >> "$lab/events"; rm -f "$lab/stopped" ;;
    daemon-reload) : ;;
    *) echo unexpected-call >> "$lab/events"; exit 1 ;;
esac
MOCK
cat > "$lab/bin/systemd-run" <<'MOCK'
#!/bin/sh
set -eu
case "$*" in
    '--quiet --wait --collect --unit=inkbot-setup.service --property=Type=exec --property=RuntimeMaxSec='*' --property=TimeoutStopSec=45 --property=KillMode=control-group --property=StandardOutput=null --property=StandardError=null /bin/sh '*) ;;
    *) exit 1 ;;
esac
while [ "$1" != /bin/sh ]; do shift; done; shift
[ "$2" = job ]
: > "$lab/busy"
trap 'rm -f "$lab/busy"' EXIT
"$TEST_SH" "$@" > "$lab/job.log" 2>&1
MOCK
cat > "$lab/bin/nc" <<'MOCK'
#!/bin/sh
[ "$*" = '127.0.0.1 47831' ] || exit 1
grep -Fq 'GET /health HTTP/1.0' || exit 1
printf 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n'
cat "$lab/response"
MOCK
chmod 700 "$lab/bin/"*
mock() {
    printf '#!%s\n' "$TEST_SH"
    cat <<'MOCK'
id() { echo 0; }
uname() { cat "$lab/arch"; }
stat() { command stat -c "$(printf '%s' "$2" | sed 's/^%u/0/')" "$3"; }
sleep() { :; }
MOCK
    sed -e '1d' -e "s|/home/root|$home|g" -e "s|/run/systemd/system|$lab/system|g" \
        -e "s|/etc/systemd/system/xochitl.service.d|$lab/drop|g" -e "s|/usr/bin/xochitl|$lab/xochitl|g" \
        -e "s|/usr/lib/systemd/system/inkbot.service.d|$lab/override|g" \
        -e "s|/proc/self/mountinfo|$lab/mountinfo|g" -e "s|/proc/|$lab/proc/|g" -e "s|/tmp/xovi-hashtab|$lab/temporary|g" \
        -e "s|/sys/devices/soc0/machine|$lab/model|g" -e "s|/etc/os-release|$lab/os-release|g" \
        -e 's|^export PATH=[^ ]* |export |' -e "s|/bin/bash -e|$(command -v bash) -e|g" \
        -e "s|systemctl |$lab/bin/systemctl |g" -e "s|systemd-run |$lab/bin/systemd-run |g" -e "s|nc 127|$lab/bin/nc 127|g" "$1"
}

# Pinned fixture with real archive layout and deliberately no actual XOVI.
mkdir -p "$fixture/extensions.d" "$fixture/exthome/qt-resource-rebuilder" "$fixture/services/xochitl.service"
for hook in pre-start post-start pre-stock post-stock; do mkdir -p "$fixture/scripts/$hook"; done
ln -s "$xovi/extensions.d" "$fixture/services/xochitl.service/extensions.d"
ln -s "$xovi/exthome" "$fixture/services/xochitl.service/exthome"
echo shim > "$fixture/xovi.so"
echo qrr > "$fixture/extensions.d/qt-resource-rebuilder.so"
echo config > "$fixture/services/xochitl.service/qt-resource-rebuilder.conf"
cat > "$fixture/rebuild_hashtable" <<'MOCK'
#!/bin/sh
set -eu
echo rebuild >> "$lab/events"
: > "$lab/stopped"
read -r unused
if [ -e "$lab/fail" ]; then exit 2; fi
printf '\000\000\000\0123.28.0.172\000/qml/device/view/documentview/DocumentView.qml\000' > "$HOME/xovi/exthome/qt-resource-rebuilder/hashtab"
MOCK
cat > "$fixture/start" <<'MOCK'
#!/bin/bash
echo activate >> "$lab/events"
[ "$(type -t umount)" = function ] || exit 1
umount -q "$lab/drop"
[ ! -e "$lab/no-runtime" ]
cp -R "$HOME/xovi/services/xochitl.service" "$lab/drop"
echo runtime > "$lab/drop/00-xovi.conf"
echo "1 2 3 4 $lab/drop 6 - tmpfs tmpfs rw" > "$lab/mountinfo"
printf '1 2 3 4 5 %s\n' "$HOME/xovi/xovi.so" "$HOME/xovi/extensions.d/qt-resource-rebuilder.so" > "$lab/proc/123/maps"
MOCK
cat > "$fixture/stock" <<'MOCK'
#!/bin/sh
echo stock >> "$lab/events"
rm -rf "$lab/drop"; : > "$lab/mountinfo"; : > "$lab/proc/123/maps"
MOCK
chmod 700 "$fixture/rebuild_hashtable" "$fixture/stock" "$fixture/start"
tar -czf "$lab/xovi.tar.gz" -C "$lab/fixture" xovi
sha() { sha256sum | cut -c1-64; }
hashes() { for path do sha < "$path"; done | sha; }
runtime=$(cd "$fixture" && hashes xovi.so extensions.d/qt-resource-rebuilder.so start stock rebuild_hashtable services/xochitl.service/qt-resource-rebuilder.conf)

# Exercise the production manual install, stage and preflight; use a stub for
# the independently tested wizard handoff and interrupted-upgrade failure.
mock tablet/inkbot.sh > "$lab/helper"
{
    printf '#!%s\n' "$TEST_SH"
    cat <<'MOCK'
case ${1-} in
    setup|resume)
        printf '%s\n' "$*" >> "$lab/events"
        [ ! -e "$lab/cancel" ] || exit 1
        ln -sf "$lab/home/inkbot/inkbot.service" "$lab/system/inkbot.service"
        if [ "$1" = setup ]; then ln -sf "$lab/home/inkbot/demo.env" "$lab/home/inkbot/mode.env"; fi
        : > "$lab/running"; echo demo; exit ;;
    preflight) if [ -f "$lab/rollback" ] && [ "$0" = "$lab/home/inkbot/inkbot.sh" ]; then exit 1; fi ;;
esac
MOCK
    tail -n +2 "$lab/helper"
} > "$bundle/inkbot.sh"
chmod 700 "$bundle/inkbot.sh"
cp tablet/inkbot.service tablet/inkbot.qmd LICENSE "$bundle/"
for name in ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript Updates; do echo "$name" > "$bundle/ui/$name.qml"; done
for arch in arm64 armv7; do echo new > "$bundle/inkbot-$arch"; echo pdf > "$bundle/inkbot-pdf-$arch"; done
digest() { (cd "$bundle" && hashes inkbot-arm64 inkbot-pdf-arm64 inkbot.sh inkbot.service LICENSE inkbot.qmd ui/*.qml); }
new=$(digest)
tar -czf "$lab/app.tar.gz" -C "$lab" inkbot-bundle
echo old019 > "$bundle/inkbot-arm64"; old019=$(digest)
echo old018 > "$bundle/inkbot-arm64"; old018=$(digest)
echo old017 > "$bundle/inkbot-arm64"; old017=$(digest)
echo old016 > "$bundle/inkbot-arm64"; old016=$(digest)
echo old015 > "$bundle/inkbot-arm64"; old015=$(digest)
echo old0141 > "$bundle/inkbot-arm64"; old0141=$(digest)
echo old014 > "$bundle/inkbot-arm64"; old014=$(digest)
echo old013 > "$bundle/inkbot-arm64"; old013=$(digest)
echo old012 > "$bundle/inkbot-arm64"; old012=$(digest)
echo old011 > "$bundle/inkbot-arm64"; old011=$(digest)
echo old010 > "$bundle/inkbot-arm64"; old010=$(digest)
echo old09 > "$bundle/inkbot-arm64"; old09=$(digest)
echo old08 > "$bundle/inkbot-arm64"; old08=$(digest)
echo old071 > "$bundle/inkbot-arm64"; old071=$(digest)
echo old07 > "$bundle/inkbot-arm64"; old07=$(digest)
echo old06 > "$bundle/inkbot-arm64"; old06=$(digest)
rm "$bundle/ui/Updates.qml"
echo old04 > "$bundle/inkbot-arm64"; old04=$(digest)
echo old05 > "$bundle/inkbot-arm64"; old05=$(digest)

# Optional offline check: INKBOT_TEST_PREVIOUS_BUNDLE=/path/to/inkbot-0.19.0.tar.gz
# Exercise the production pins with the exact published bytes as data only.
prior=''
mock019="s/old019=.*/old019=$old019/"
if [ -n "${INKBOT_TEST_PREVIOUS_BUNDLE:-}" ]; then
    cp -- "$INKBOT_TEST_PREVIOUS_BUNDLE" "$lab/previous.tar.gz"
    [ "$(sha < "$lab/previous.tar.gz")" = 6f1b815d5499ad5f3f45e7059d531733cb20965800794777a25c1e36621f3e53 ] || {
        echo 'Expected the official InkBot 0.19.0 archive.' >&2; exit 1
    }
    mkdir "$lab/previous"
    tar -xzf "$lab/previous.tar.gz" -C "$lab/previous"
    prior=$lab/previous/inkbot-bundle
    mock019=''
fi
mock installer/tablet.sh | sed -e "s/@APP_SHA256@/$(sha < "$lab/app.tar.gz")/" \
    -e "s/@ARM64_SHA256@/$new/" -e "s/@ARMV7_SHA256@/$new/" \
    -e "s/old04=.*/old04=$old04/" -e "s/old05=.*/old05=$old05/" \
    -e "s/old06=.*/old06=$old06/" -e "s/old07=.*/old07=$old07/" \
    -e "s/old071=.*/old071=$old071/" -e "s/old08=.*/old08=$old08/" \
    -e "s/old09=.*/old09=$old09/" -e "s/old010=.*/old010=$old010/" \
    -e "s/old011=.*/old011=$old011/" -e "s/old012=.*/old012=$old012/" \
    -e "s/old013=.*/old013=$old013/" -e "s/old014=.*/old014=$old014/" -e "s/old0141=.*/old0141=$old0141/" -e "s/old015=.*/old015=$old015/" -e "s/old016=.*/old016=$old016/" -e "s/old017=.*/old017=$old017/" -e "s/old018=.*/old018=$old018/" -e "$mock019" \
    -e "s/release=.*/release=$(sha < "$lab/xovi.tar.gz")/" -e "s/runtime=[0-9a-f]*/runtime=$runtime/" \
    -e "s/709b65cd[0-9a-f]*/$(echo runtime | sha)/" > "$lab/tablet.sh"

remote() { "$TEST_SH" -s -- "$@" < "$lab/tablet.sh"; }
action() { "$TEST_SH" "$stage/tablet.sh" "$@"; }
reject() { if "$@" > "$lab/out" 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
stage() {
    stage=$(remote stage)
    cp "$lab/tablet.sh" "$stage/tablet.sh"
    cp "$lab/app.tar.gz" "$stage/inkbot.tar.gz"
    cp "$lab/xovi.tar.gz" "$stage/xovi.tar.gz"
}
clean() { remote clean "$stage"; [ ! -e "$stage" ]; }

# Exercise the standalone allowlist, not actual firmware availability on a model.
reject_model() {
    reject remote probe
    grep -Fq 'Unsupported tablet model or architecture' "$lab/out"
}
probe_model() {
    echo "$1" > "$lab/model"
    echo "$2" > "$lab/arch"
    for firmware in 3.24.0.0 3.28.0.172 3.30.0.120; do
        printf 'IMG_VERSION="%s"\n' "$firmware" > "$lab/os-release"
        reply=$(remote probe)
        [ "$reply" = "$3 absent absent stock" ] || { echo "wrong probe for $1 on $firmware: $reply" >&2; exit 1; }
    done
    echo "$4" > "$lab/arch"; reject_model
}
probe_model 'reMarkable 1.0' armv7l armv7 aarch64
probe_model 'reMarkable 2.0' armv7l armv7 aarch64
probe_model 'reMarkable Ferrari' aarch64 arm64 armv7l  # Paper Pro
probe_model 'reMarkable Chiappa' aarch64 arm64 armv7l  # Paper Pro Move
probe_model 'reMarkable Tatsu' aarch64 arm64 armv7l    # Paper Pure
echo 'reMarkable Unknown' > "$lab/model"
for cpu in armv7l aarch64; do echo "$cpu" > "$lab/arch"; reject_model; done
echo 'reMarkable Ferrari' > "$lab/model"
echo x86_64 > "$lab/arch"; reject_model
echo aarch64 > "$lab/arch"
for firmware in 3.23.9.999 3.31.0.0 4.24.0.0 3.30.0 3.24.0.0-beta ''; do
    printf 'IMG_VERSION="%s"\n' "$firmware" > "$lab/os-release"
    reject remote probe
    grep -Fq 'Expected firmware 3.24 through 3.30' "$lab/out"
done
printf 'IMG_VERSION="3.28.0.172"\n' > "$lab/os-release"
[ "$(remote probe)" = 'arm64 absent absent stock' ]
[ ! -s "$lab/events" ]; [ ! -e "$xovi" ]; [ ! -e "$app" ]
ln -s "$lab/foreign" "$app"; reject remote probe; rm "$app"
mkdir -p "$home/.vellum/share/inkbot"; reject remote probe; rmdir "$home/.vellum/share/inkbot"
: > "$home/rm-agent"; reject remote probe; rm "$home/rm-agent"
mkdir "$lab/override"; reject remote probe; rmdir "$lab/override"
reject remote clean "$home"
stage
: > "$lab/busy"; reject remote clean "$stage"; rm "$lab/busy"
: > "$stage/unknown"; reject remote clean "$stage"; rm "$stage/unknown"
reject action install absent absent active
echo corrupt >> "$stage/inkbot.tar.gz"; reject action install absent absent stock; clean
stage; echo corrupt >> "$stage/xovi.tar.gz"; reject action install absent absent stock; clean
[ ! -s "$lab/events" ]
stage; : > "$lab/fail"; reject action install absent absent stock; clean; rm "$lab/fail"
[ ! -e "$lab/stopped" ] && [ ! -e "$xovi" ] && [ ! -e "$app" ]
stage; action install absent absent stock
[ ! -e "$home/.config/inkbot-web" ] && [ ! -L "$home/.config/inkbot-web" ]
registered() {
    [ -f "$marker" ] && [ ! -L "$marker" ] && [ "$(stat -c '%a:%h:%s' "$marker")" = 600:1:72 ] &&
        printf '0.20.0 %s\n' "$new" | cmp -s - "$marker"
}
registered
[ "$(remote probe)" = 'arm64 0.20.0 ready stock' ]
: > "$lab/updating"; reject remote probe; reject action setup; rm "$lab/updating"
chmod 644 "$marker"; reject remote probe; chmod 600 "$marker"
ln "$marker" "$lab/second"; reject remote probe; rm "$lab/second"
mv "$marker" "$lab/good-marker"
ln -s "$lab/good-marker" "$marker"; reject remote probe; rm "$marker"
printf '0.20.0 %s\n' "$old019" > "$marker"; reject remote probe
printf '0.19.0 %s\n' "$new" > "$marker"; reject remote probe
printf '0.20.0 %s' "$new" > "$marker"; reject remote probe; rm "$marker"
# Only an exact unmarked manual payload can be enrolled. Never silently
# upgrade on login, or accept modified bytes/modes as an official release.
[ "$(remote probe)" = 'arm64 manual ready stock' ]
reject action setup; reject action resume; reject action install manual ready stock
chmod 644 "$app/ui/Updates.qml"; reject action register; chmod 600 "$app/ui/Updates.qml"
echo tampered >> "$app/ui/Updates.qml"; reject action register
[ ! -e "$marker" ]; echo Updates > "$app/ui/Updates.qml"
action register; registered; reject action register
: > "$lab/cancel"; reject action setup; rm "$lab/cancel"
[ "$(action setup --cli)" = demo ]
echo '{"demo":false,"ok":true,"provider":"chatgpt","session":"abc123"}' > "$lab/response"
reject action health; reject action activate
if grep -Fq abc123 "$lab/out"; then exit 1; fi
for mode in chatgpt openai openrouter custom anthropic; do
    envfile=$app/$mode.env
    case $mode in
        anthropic) envfile=$home/.config/inkbot.env ;; # no actual key file
        chatgpt) echo 'INKBOT_FLAGS=-chatgpt' > "$envfile" ;;
        *) echo "INKBOT_FLAGS=-provider $mode" > "$envfile" ;;
    esac
    ln -sf "$envfile" "$app/mode.env"
    printf '{"demo":false,"documents":true,"ok":true,"provider":"%s","session":"abc123","streaming":true}\n' "$mode" > "$lab/response"
    [ "$(action health)" = "$mode" ]
done
ln -sf "$app/demo.env" "$app/mode.env"
echo '{"demo":true,"ok":true,"provider":"demo","session":"abc123"}' > "$lab/response"
[ "$(action health)" = demo ]
: > "$lab/no-runtime"; reject action activate; rm "$lab/no-runtime"; [ ! -e "$lab/drop" ]
: > "$lab/crash"; reject action activate; rm "$lab/crash"; [ ! -e "$lab/drop" ]
action activate
[ "$(remote probe)" = 'arm64 0.20.0 ready active' ]
reject action activate
[ "$(action resume)" = demo ]
[ "$(action setup)" = demo ]
: > "$qrr/foreign.qmd"; reject action setup; rm "$qrr/foreign.qmd"
: > "$xovi/scripts/pre-stock/unsafe.sh"; reject remote probe; rm "$xovi/scripts/pre-stock/unsafe.sh"
ln -s "$lab/foreign" "$xovi/services/another.service"; reject remote probe; rm "$xovi/services/another.service"
mv "$qrr/hashtab" "$lab/good"; echo stale > "$qrr/hashtab"; reject remote probe; mv "$lab/good" "$qrr/hashtab"
chmod 777 "$app/inkbot"; reject remote probe; chmod 700 "$app/inkbot"
clean

# The upgrade returns to stock before swapping; a failed postflight restores
# the working app + bridge, a successful retry keeps a separate old copy.
echo old04 > "$app/inkbot"
rm "$app/ui/Updates.qml"
reject remote probe  # Legacy payloads must not carry a registration marker.
rm "$marker"
stat -c %y "$app/inkbot.service" > "$lab/unit-mtime"
[ "$(remote probe)" = 'arm64 0.4.0 ready active' ]
mkdir "$backup"; reject remote probe; rmdir "$backup"
stage; : > "$lab/rollback"; reject action install 0.4.0 ready active; rm "$lab/rollback"
[ "$(remote probe)" = 'arm64 0.4.0 ready stock' ]
[ -f "$lab/running" ] && [ ! -e "$backup" ]; clean
stage; action install 0.4.0 ready stock
[ "$(remote probe)" = 'arm64 0.20.0 ready stock' ]
registered
[ "$(cat "$backup/inkbot")" = old04 ] && [ ! -e "$backup/.inkbot-install" ]
[ "$(readlink "$app/mode.env")" = "$app/demo.env" ]
[ "$(action resume)" = demo ]; clean
# A 0.5 installation can already have an unrelated 0.4 backup.
rm "$marker" "$app/ui/Updates.qml"; echo old05 > "$app/inkbot"
ln -sf "$app/chatgpt.env" "$app/mode.env"
[ "$(remote probe)" = 'arm64 0.5.0 ready stock' ]
mkdir "$backup05"; reject remote probe; rmdir "$backup05"
stage; action install 0.5.0 ready stock; clean
registered
[ "$(cat "$backup/inkbot")" = old04 ] && [ "$(cat "$backup05/inkbot")" = old05 ]
[ "$(readlink "$app/mode.env")" = "$app/chatgpt.env" ]
[ "$(remote probe)" = 'arm64 0.20.0 ready stock' ]
printf '%s\n' rebuild stock-recovery rebuild stock-recovery setup 'setup --cli' activate activate stock activate resume setup stock bridge-stop bridge-start bridge-stop resume bridge-stop | diff -u - "$lab/events"
# Prior updater releases have the same layout. Require the pinned digest
# and matching registration. Rollback or backup must not change user data.
history=$home/.config/inkbot-history
web=$home/.config/inkbot-web
access=$home/.config/inkbot-access
layout=$home/.config/inkbot-layout
launcher=$home/.config/inkbot-launcher
mkdir -p "$history" "$web" "$access" "$layout" "$launcher"
# Neither enrollment nor rollback may inspect, migrate or clear history.
record=$(printf '%064d.json' 1)
printf 'synthetic thread\n' > "$history/$record"
printf 'interrupted write' > "$history/.pending-$record"
printf '{"dock":"bottom","side":5100,"bottom":3500}\n' > "$layout/settings.json"
printf '{"hideWithToolbar":true}\n' > "$launcher/settings.json"
web_record='{"enabled":false}'
printf '%s\n' "$web_record" > "$web/settings.json"
printf '{"text":false,"library":true,"images":false}\n' > "$access/settings.json"
preference_stats() {
    stat -c '%i:%a:%y' "$history/$record" "$history/.pending-$record" "$web/settings.json" "$access/settings.json" "$layout/settings.json" "$launcher/settings.json"
}
preference_stats > "$lab/initial-stats"
preferences_unchanged() {
    preference_stats | cmp -s - "$lab/initial-stats"
    printf 'synthetic thread\n' | cmp -s - "$history/$record"
    printf 'interrupted write' | cmp -s - "$history/.pending-$record"
    printf '%s\n' "$web_record" | cmp -s - "$web/settings.json"
    printf '{"text":false,"library":true,"images":false}\n' | cmp -s - "$access/settings.json"
    printf '{"dock":"bottom","side":5100,"bottom":3500}\n' | cmp -s - "$layout/settings.json"
    printf '{"hideWithToolbar":true}\n' | cmp -s - "$launcher/settings.json"
}
previous='0.6.0 0.7.0 0.7.1 0.8.0 0.9.0 0.10.0 0.11.0 0.12.0 0.13.0 0.14.0 0.14.1 0.15.0 0.16.0 0.17.0 0.18.0 0.19.0'
upgrade() {
    arch=$1 old=$2 registration=$3
    saved=$home/.inkbot-previous-$old
    case $old in
        0.6.0) binary=old06; pin=$old06 ;;
        0.7.0) binary=old07; pin=$old07 ;;
        0.7.1) binary=old071; pin=$old071 ;;
        0.8.0) binary=old08; pin=$old08 ;;
        0.9.0) binary=old09; pin=$old09 ;;
        0.10.0) binary=old010; pin=$old010 ;;
        0.11.0) binary=old011; pin=$old011 ;;
        0.12.0) binary=old012; pin=$old012 ;;
        0.13.0) binary=old013; pin=$old013 ;;
        0.14.0) binary=old014; pin=$old014 ;;
        0.14.1) binary=old0141; pin=$old0141 ;;
        0.15.0) binary=old015; pin=$old015 ;;
        0.16.0) binary=old016; pin=$old016 ;;
        0.17.0) binary=old017; pin=$old017 ;;
        0.18.0) binary=old018; pin=$old018 ;;
        0.19.0) binary=old019; pin=$old019 ;;
    esac
    if [ "$registration" = manual ]; then
        rm "$marker"; echo unofficial > "$app/inkbot"; reject remote probe
    fi
    if [ "$old" = 0.19.0 ] && [ -n "$prior" ]; then
        cmp "$prior/inkbot.service" "$app/inkbot.service"
        tail -n +2 "$app/inkbot.qmd" | cmp - "$prior/inkbot.qmd"
        cp "$prior/inkbot-$arch" "$app/inkbot"
        cp "$prior/inkbot-pdf-$arch" "$app/inkbot-pdf"
        cp "$prior/inkbot.sh" "$prior/LICENSE" "$app/"
        cp "$prior"/ui/*.qml "$app/ui/"
        pin=$(cd "$prior" && hashes "inkbot-$arch" "inkbot-pdf-$arch" inkbot.sh inkbot.service LICENSE inkbot.qmd ui/*.qml)
    else
        echo "$binary" > "$app/inkbot"
    fi
    if [ "$registration" = registered ]; then
        reject remote probe
        printf '0.20.0 %s\n' "$pin" > "$marker"; reject remote probe
        printf '%s %s\n' "$old" "$pin" > "$marker"
    fi
    [ "$(remote probe)" = "$arch $old ready stock" ]
    prior_binary=$(sha < "$app/inkbot")
    stage
    # A backup added even after staging must never be overwritten.
    mkdir "$saved"; echo keep > "$saved/sentinel"
    reject remote probe; reject action install "$old" ready stock
    grep -Fxq keep "$saved/sentinel"; rm "$saved/sentinel"; rmdir "$saved"
    reject action setup; reject action resume; reject action register
    : > "$lab/updating"; reject action install "$old" ready stock; rm "$lab/updating"
    : > "$lab/rollback"; reject action install "$old" ready stock; rm "$lab/rollback"; clean
    grep -Fq 'Post-install verification failed.' "$lab/job.log"
    [ ! -e "$saved" ]; [ "$(remote probe)" = "$arch $old ready stock" ]
    preferences_unchanged
    stage; action install "$old" ready stock; clean; registered
    [ "$(sha < "$saved/inkbot")" = "$prior_binary" ]
    if [ "$registration" = registered ]; then
        printf '%s %s\n' "$old" "$pin" | cmp -s - "$saved/.inkbot-install"
    else
        [ ! -e "$saved/.inkbot-install" ]
    fi
    [ "$(readlink "$app/mode.env")" = "$app/chatgpt.env" ]
    [ "$(remote probe)" = "$arch 0.20.0 ready stock" ]
    preferences_unchanged
}
for old in $previous; do upgrade arm64 "$old" registered; done
mv "$home/.inkbot-previous-0.19.0" "$lab/registered-arm64"
upgrade arm64 0.19.0 manual
[ "$(cat "$backup/inkbot")" = old04 ] && [ "$(cat "$backup05/inkbot")" = old05 ]
[ "$(cat "$home/.inkbot-previous-0.6.0/inkbot")" = old06 ]
# Also install on ARMv7 with an existing clean XOVI table and no UI restart.
[ ! -e "$lab/running" ]
for old in $previous; do mv "$home/.inkbot-previous-$old" "$lab/archived-$old"; done
mv "$app" "$lab/archived"; rm "$qrr/inkbot.qmd" "$lab/system/inkbot.service"
echo armv7l > "$lab/arch"; echo 'reMarkable 2.0' > "$lab/model"; : > "$lab/events"
stage; action install absent ready stock; clean
registered
[ "$(remote probe)" = 'armv7 0.20.0 ready stock' ]
echo 'INKBOT_FLAGS=-chatgpt' > "$app/chatgpt.env"; ln -s "$app/chatgpt.env" "$app/mode.env"
for old in $previous; do upgrade armv7 "$old" manual; done
mv "$home/.inkbot-previous-0.19.0" "$lab/manual-armv7"
upgrade armv7 0.19.0 registered
# Installing must never translate an earlier On choice into Exa consent,
# or clear an existing named choice when returning from a rollback.
for state in legacy exa; do
    mv "$home/.inkbot-previous-0.19.0" "$lab/before-$state"
    case $state in
        legacy) web_record='{"enabled":true}' ;;
        exa) web_record='{"enabled":true,"engine":"exa"}' ;;
    esac
    printf '%s\n' "$web_record" > "$web/settings.json"
    preference_stats > "$lab/initial-stats"
    upgrade armv7 0.19.0 registered
done
[ ! -s "$lab/events" ]
echo 'Standalone tablet probe, consent boundaries, archive checks, recovery, upgrade, health and cleanup passed.'
