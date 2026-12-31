#!/bin/sh
# Offline lifecycle test: rewritten helper and mock binary. Optionally set
# INKBOT_TEST_CLI to a native build to test its real CLI on a private Python PTY.
set -eu
umask 077
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/inkbot-tablet.XXXXXX)
trap 'rm -rf "$work"' EXIT
export work HOME="$work/ignored"
home=$work/home
bundle=$work/bundle
app=$home/inkbot
marker=$app/.inkbot-install
helper=$app/inkbot.sh
package=$home/.vellum/share/inkbot
unit=$work/system/inkbot.service
profile=$home/.config/inkbot-chatgpt
providers=$home/.config/inkbot-providers
history=$home/.config/inkbot-history
web=$home/.config/inkbot-web
access=$home/.config/inkbot-access
layout=$home/.config/inkbot-layout
position=$layout/settings.json
docked='{"dock":"bottom","side":5100,"bottom":3500}'
launcher=$home/.config/inkbot-launcher
launcher_file=$launcher/settings.json
launcher_pref='{"hideWithToolbar":true}'
setting=$web/settings.json
preference=$access/settings.json
choices='{"text":false,"library":true,"images":false}'
thread=$history/$(printf '%064d' 1).json
mkdir -p "$bundle" "$work/system" "$work/etc-systemd/multi-user.target.wants" \
    "$home/xovi/exthome/qt-resource-rebuilder" "$home/xovi/extensions.d" \
    "$profile" "$providers" "$home/.vellum/share"
cp LICENSE tablet/inkbot.qmd tablet/inkbot.service "$bundle/"
ln -s "$PWD/ui" "$bundle/ui"
grep -Fxq 'Environment=HOME=/home/root' "$bundle/inkbot.service"
# Tablet xochitl omits Qt's Accessible type; guard uses behind typeof Accessible.
if grep -rnE '^[[:space:]]*Accessible\.[A-Za-z0-9_.]+[[:space:]]*:' ui/*.qml; then
    echo 'unguarded static Accessible property in ui/*.qml' >&2
    exit 1
fi

# Redirect tablet paths before execution; never require root, a service manager
# or the real bridge. Keep the actual mode bits when simulating root ownership.
{
    printf '#!%s\n' "${TEST_SH:-/bin/sh}"
    cat <<'MOCK'
id() { printf '0\n'; }
uname() { printf 'aarch64\n'; }
stat() { command stat -c "0:${2#%u:}" "$3"; }
read_os_version() {
    if [ -f "$work/os-version" ]; then cat "$work/os-version"; else printf '3.29.0.120\n'; fi
}
read_etc_version() {
    if [ -f "$work/etc-version" ]; then cat "$work/etc-version"; else printf '20260101000000\n'; fi
}
check_xovi() { [ ! -f "$work/incompatible" ] || die 'incompatible'; version=$(read_os_version); }
systemctl() {
    case "$*" in
        'is-active rm-agent.service'|'is-active inkcolumn.service'|'cat inkbot.service') return 1 ;;
        'show inkbot-update.service --property=LoadState --value')
            if [ -e "$work/updating" ]; then echo loaded; else echo not-found; fi ;;
        'is-active --quiet inkbot.service')
            [ -L "$work/system/inkbot.service" ] && [ ! -f "$work/inkbot-inactive" ] ;;
        'is-active --quiet xochitl.service')
            [ ! -f "$work/xochitl-inactive" ] ;;
        'show xochitl.service --property=MainPID --value')
            if [ -f "$work/xochitl-pid-flip" ]; then
                count=0
                if [ -f "$work/xochitl-pid-calls" ]; then count=$(cat "$work/xochitl-pid-calls"); fi
                count=$((count + 1))
                printf '%s\n' "$count" > "$work/xochitl-pid-calls"
                if [ "$count" -ge 2 ]; then
                    printf '999999\n'
                else
                    printf '%s\n' "$$"
                fi
            else
                printf '%s\n' "$$"
            fi ;;
        'show xochitl.service --property=NRestarts --value')
            if [ -f "$work/xochitl-restarts" ]; then cat "$work/xochitl-restarts"; else printf '0\n'; fi ;;
        'restart xochitl.service')
            printf 'restart-xochitl\n' >> "$work/log"
            rm -f "$work/xochitl-inactive" ;;
        'enable inkbot-autostart.service')
            printf 'enable-autostart\n' >> "$work/log"
            [ ! -f "$work/fail-enable-autostart" ] || return 1
            ln -sfn "$work/etc-systemd/inkbot-autostart.service" "$work/etc-systemd/multi-user.target.wants/inkbot-autostart.service" ;;
        'disable inkbot-autostart.service')
            printf 'disable-autostart\n' >> "$work/log"
            rm -f "$work/etc-systemd/multi-user.target.wants/inkbot-autostart.service" ;;
        'is-enabled inkbot-autostart.service')
            [ -L "$work/etc-systemd/multi-user.target.wants/inkbot-autostart.service" ] ;;
        daemon-reload) ;;
        'stop inkbot.service'|'restart inkbot.service')
            printf '%s\n' "$1" >> "$work/log"
            [ "$1" = stop ] || [ ! -f "$work/fail-start" ] ;;
        *) printf 'unexpected: %s\n' "$*" >> "$work/log"; return 1 ;;
    esac
}
MOCK
    sed -e '1d' -e '/^read_os_version() {/,/^}/d' -e '/^read_etc_version() {/,/^}/d' \
        -e '/^check_xovi() {/,/^}/d' -e "s|/home/root|$home|g" \
        -e "s|/run/systemd/system|$work/system|g" \
        -e "s|/etc/systemd/system|$work/etc-systemd|g" tablet/inkbot.sh
} > "$bundle/inkbot.sh"
cat > "$bundle/inkbot-arm64" <<'MOCK'
#!/bin/sh
set -eu
[ "$HOME" = "$work/home" ] || exit 1
if [ "$1" = setup ]; then
    case "$*" in setup|'setup --cli') ;; *) exit 1 ;; esac
    echo "$*" >> "$work/log"
    echo 'private prompt' >&2
    cat "$work/answer"
    [ ! -f "$work/cancel" ] || exit 2
    exit 0
fi
if [ "$1" = -provider ]; then
    [ "$#" = 3 ] || exit 1
    case "$2" in openai|openrouter|custom) ;; *) exit 1 ;; esac
    case "$3" in
        -configure) echo "configure-$2" >> "$work/log"; : > "$work/$2-ready" ;;
        -check-profile) echo "check-$2" >> "$work/log"; [ -f "$work/$2-ready" ] || exit 3 ;;
        *) exit 1 ;;
    esac
    exit 0
fi
[ "$#" = 1 ] || exit 1
if [ "$1" = health-check ]; then
    [ ! -f "$work/health-fail" ]
    exit $?
fi
printf '%s\n' "$1" >> "$work/log"
case "$1" in
    chatgpt-login) printf 'browser prompt\n'; [ ! -f "$work/cancel" ] || exit 2; : > "$work/consent" ;;
    chatgpt-status) [ -f "$work/consent" ] || exit 3; printf 'configured\n' ;;
    chatgpt-logout) rm -f "$work/consent" ;;
    claude-status) printf 'ANTHROPIC_API_KEY=fixture\n' | cmp -s - "$HOME/.config/inkbot.env" ;;
    history-purge)
        [ "$0" = "$HOME/.vellum/share/inkbot/inkbot" ] || exit 1
        [ ! -L "$work/system/inkbot.service" ] && [ ! -f "$work/history-refuse" ] || exit 1
        rm -f "$HOME/.config/inkbot-history/$(printf '%064d' 1).json"
        rm -f "$HOME/.config/inkbot-semantic/settings.json" "$HOME/.config/inkbot-semantic/index.json"
        rmdir "$HOME/.config/inkbot-semantic" 2>/dev/null || : ;;
    *) exit 1 ;;
esac
MOCK
printf '#!/bin/sh\nexit 1\n' > "$bundle/inkbot-pdf-arm64"
chmod +x "$bundle/inkbot.sh"
: > "$work/log"
reject() { if "$@" >/dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ] || { echo "unexpected: $1" >&2; exit 1; }; }
calls() {
    for event do printf '%s\n' "$event"; done | diff -u - "$work/log"
    : > "$work/log"
}

"$bundle/inkbot.sh" install >/dev/null
# Neither manual copy nor stage self-authorizes an arbitrary local build.
absent "$marker"
for f in "$app" "$app/ui" "$helper" "$app/inkbot" "$app/inkbot-pdf"; do [ "$(stat -c %a "$f")" = 700 ]; done
for f in "$app/ui/Updates.qml" "$app/inkbot.service" "$app/LICENSE" "$app/demo.env" "$app/inkbot.qmd"; do
    [ "$(stat -c %a "$f")" = 600 ]
done
printf '0.20.0 %064d\n' 1 > "$marker"
[ "$(stat -c %s "$marker")" = 72 ]
: > "$work/updating"
for op in stop uninstall setup resume; do reject "$helper" "$op"; done
reject "$helper" start demo
rm "$work/updating"
reject "$helper" resume
reject "$helper" resume demo
reject "$helper" setup extra
reject "$helper" setup --cli extra
: > "$work/incompatible"
reject "$helper" setup
rm "$work/incompatible"
ln -s "$work/foreign" "$unit"
reject "$helper" setup
rm "$unit"
for file in "$app" "$app/inkbot" "$app/inkbot.service"; do
    before=$(stat -c %a "$file")
    chmod 777 "$file"
    reject "$helper" setup
    chmod "$before" "$file"
done
calls
printf 'demo\n' > "$work/answer"
[ "$("$helper" setup 2> "$work/prompt")" = demo ]
grep -Fxq 'private prompt' "$work/prompt"
printf 'INKBOT_FLAGS=-demo\n' | cmp - "$app/mode.env"
absent "$app/chatgpt.env"
calls setup restart
# A canceled or malformed selector never replaces the active bridge.
: > "$work/cancel"
reject "$helper" setup --cli
rm "$work/cancel"
calls 'setup --cli'
for output in '' 'demo' 'custom\nextra\n' 'demo\n\n' '../openai\n' 'live \n' 'not-a-mode\n'; do
    printf '%b' "$output" > "$work/answer"
    reject "$helper" setup
    calls setup
done
[ "$(readlink "$app/mode.env")" = "$app/demo.env" ]; [ -L "$unit" ]
rm "$unit"  # reboot: runtime links disappear, private mode selection persists
[ "$("$helper" resume)" = demo ]
calls restart
rm "$app/mode.env"
wrong=$(printf '%s\n.' "$app/demo.env")
ln -s "${wrong%.}" "$app/mode.env"
reject "$helper" resume
reject "$helper" setup
rm "$app/mode.env"
ln -s "$app/chatgpt.env" "$app/mode.env"
reject "$helper" resume
absent "$app/chatgpt.env"
rm "$app/mode.env"
"$helper" start demo >/dev/null
ln -s "$work/legacy" "$home/rm-agent"
reject "$helper" login
reject "$helper" configure custom
reject "$helper" setup
reject "$helper" resume
rm "$home/rm-agent"
: > "$work/cancel"
reject "$helper" login
rm "$work/cancel"
reject "$helper" status
reject "$helper" start chatgpt
"$helper" logout
calls restart chatgpt-login chatgpt-status chatgpt-status chatgpt-logout
[ "$(readlink "$app/mode.env")" = "$app/demo.env" ]

"$helper" login > "$work/result"
grep -Fxq 'browser prompt' "$work/result"
[ "$("$helper" status)" = configured ]
[ "$(readlink "$app/mode.env")" = "$app/chatgpt.env" ]
printf 'INKBOT_FLAGS=-chatgpt\n' | cmp - "$app/mode.env"
[ "$("$helper" resume)" = chatgpt ]
rm "$work/consent"
reject "$helper" resume
[ "$(readlink "$app/mode.env")" = "$app/chatgpt.env" ]
"$helper" logout
reject "$helper" resume
calls chatgpt-login chatgpt-status restart chatgpt-status chatgpt-status restart chatgpt-status stop chatgpt-logout
absent "$unit"; absent "$app/mode.env"; absent "$app/chatgpt.env"

# A missing/invalid profile cannot switch a working bridge. Configuration
# only saves settings; neither the helper nor the mode file sees a key.
"$helper" start demo >/dev/null
reject "$helper" configure chatgpt
reject "$helper" configure openai extra
reject "$helper" start ../custom
reject "$helper" start openai
absent "$app/openai.env"
[ "$(readlink "$app/mode.env")" = "$app/demo.env" ]
calls restart check-openai
for name in openai openrouter custom; do
    previous=$(readlink "$app/mode.env")
    "$helper" configure "$name"
    [ "$(readlink "$app/mode.env")" = "$previous" ]
    printf '%s\n' "$name" > "$work/answer"
    [ "$("$helper" setup --cli 2> "$work/prompt")" = "$name" ]
    grep -Fxq 'private prompt' "$work/prompt"
    [ "$("$helper" resume)" = "$name" ]
    "$helper" logout
    [ "$(readlink "$app/mode.env")" = "$app/$name.env" ]
    printf 'INKBOT_FLAGS=-provider %s\n' "$name" | cmp - "$app/mode.env"
    calls "configure-$name" 'setup --cli' "check-$name" restart "check-$name" restart chatgpt-logout
done
rm "$work/custom-ready"
reject "$helper" resume
calls check-custom
: > "$work/custom-ready"
printf 'INKBOT_FLAGS=-provider openai\n' > "$app/custom.env"
reject "$helper" resume
reject "$helper" setup
calls
printf 'INKBOT_FLAGS=-provider custom\n' > "$app/custom.env"
rm "$app/openai.env"
ln -s "$work/foreign" "$app/openai.env"
reject "$helper" start openai
ln "$app/openrouter.env" "$work/linked"
reject "$helper" start openrouter
rm "$work/linked"
printf 'INKBOT_FLAGS=-provider custom\n' > "$app/openrouter.env"
reject "$helper" start openrouter
[ "$(readlink "$app/mode.env")" = "$app/custom.env" ]
"$helper" stop
calls check-openai check-openrouter check-openrouter stop
absent "$unit"; absent "$app/mode.env"; absent "$app/custom.env"
[ -L "$app/openai.env" ]; [ -f "$app/openrouter.env" ]
rm "$app/openai.env" "$app/openrouter.env"
: > "$work/fail-start"
reject "$helper" setup
rm "$work/fail-start"
reject "$helper" resume
calls setup check-custom restart stop
absent "$unit"; absent "$app/mode.env"; absent "$app/custom.env"

# A live environment cannot override the mode. Logging out leaves Claude alone.
key=$home/.config/inkbot.env
printf 'ANTHROPIC_API_KEY=fixture\nINKBOT_FLAGS=-chatgpt\n' > "$key"
reject "$helper" start live
printf 'ANTHROPIC_API_KEY=fixture\n' > "$key"
printf 'live\n' > "$work/answer"
[ "$("$helper" setup 2> "$work/prompt")" = live ]
[ "$("$helper" resume)" = live ]
"$helper" logout
[ "$(readlink "$app/mode.env")" = "$key" ]
: > "$work/consent"
printf 'INKBOT_FLAGS=-chatgpt\n' > "$app/demo.env"
reject "$helper" start demo
ln -s "$app/demo.env" "$app/chatgpt.env"
reject "$helper" start chatgpt
[ -L "$app/chatgpt.env" ]; rm "$app/chatgpt.env"
: > "$work/fail-start"
reject "$helper" start chatgpt
rm "$work/fail-start"
calls claude-status setup claude-status restart claude-status restart chatgpt-logout chatgpt-status chatgpt-status restart stop
absent "$unit"; absent "$app/mode.env"; absent "$app/chatgpt.env"

# A colliding Vellum package cannot purge manual profiles, permissions or chats.
mkdir -m700 "$history" "$web" "$access" "$layout" "$launcher"
printf '%s\n' "$docked" > "$position"
printf '%s\n' "$launcher_pref" > "$launcher_file"
printf '{"enabled":false}\n' > "$setting"
printf '%s\n' "$choices" > "$preference"
printf 'synthetic thread\n' > "$thread"
: > "$profile/config.json"
: > "$providers/custom.json"
"$bundle/inkbot.sh" stage arm64 "$package"
absent "$package/.inkbot-install"
[ -f "$package/ui/Updates.qml" ]
mv "$package/inkbot.qmd" "$package/inkbot.qmd.in"
chmod 644 "$package/demo.env"
managed=$package/inkbot.sh
reject "$managed" vellum-link
"$managed" vellum-cleanup purge
mv "$marker" "$work/marker"
ln -s "$work/marker" "$marker"; reject "$helper" uninstall; rm "$marker"
ln "$work/marker" "$marker"; reject "$helper" uninstall; rm "$marker"
echo unknown > "$marker"; reject "$helper" uninstall; rm "$marker"
printf '0.7.1 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.8.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.9.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.10.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.11.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.12.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.13.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.14.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.14.1 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.15.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.16.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.17.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.18.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.19.0 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.20.1 %064d\n' 1 > "$marker"; reject "$helper" uninstall
printf '0.20.0 %064d' 1 > "$marker"; reject "$helper" uninstall
printf '0.20.0 %063dX\n' 1 > "$marker"; reject "$helper" uninstall
printf '\n0.20.0 %064d' 1 > "$marker"; reject "$helper" uninstall; rm "$marker"
mv "$work/marker" "$marker"
"$helper" uninstall > "$work/removed"
grep -Fq 'Kept saved chats' "$work/removed"
grep -Fq 'Document access and Web settings' "$work/removed"
grep -Fxq 'synthetic thread' "$thread"
printf '{"enabled":false}\n' | cmp -s - "$setting"
printf '%s\n' "$choices" | cmp -s - "$preference"
printf '%s\n' "$docked" | cmp -s - "$position"
printf '%s\n' "$launcher_pref" | cmp -s - "$launcher_file"
absent "$marker"
absent "$app"
[ -f "$profile/config.json" ]; [ -f "$key" ]; [ -f "$providers/custom.json" ]
"$managed" vellum-link
printf 'chatgpt\n' > "$work/answer"
[ "$("$helper" setup 2> "$work/prompt")" = chatgpt ]
[ "$(readlink "$app/mode.env")" = "$package/chatgpt.env" ]
"$helper" start custom >/dev/null
[ "$(readlink "$app/mode.env")" = "$package/custom.env" ]
[ "$("$helper" resume)" = custom ]
absent "$package/.inkbot-install"
"$managed" vellum-cleanup > "$work/removed"
grep -Fq 'Kept saved chats' "$work/removed"
grep -Fxq 'synthetic thread' "$thread"
mv "$history" "$work/kept-history"
printf '{"enabled":false}\n' | cmp -s - "$setting"
mv "$web" "$work/kept-web"
printf '%s\n' "$choices" | cmp -s - "$preference"
mv "$access" "$work/kept-access"
printf '%s\n' "$docked" | cmp -s - "$position"
mv "$layout" "$work/kept-layout"
printf '%s\n' "$launcher_pref" | cmp -s - "$launcher_file"
mv "$launcher" "$work/kept-launcher"
calls setup chatgpt-status restart check-custom restart check-custom restart stop
absent "$app"; absent "$package/chatgpt.env"; absent "$package/custom.env"
[ -f "$profile/config.json" ]; [ -f "$providers/custom.json" ]

purge() { "$managed" vellum-link; "$managed" vellum-cleanup purge; }
for path in "$profile/config.json" "$profile" "$home/.config"; do
    mv "$path" "$work/foreign"
    ln -s "$work/foreign" "$path"
    purge
    [ -L "$path" ]; [ -f "$profile/config.json" ]
    rm "$path"; mv "$work/foreign" "$path"
done
chmod 644 "$profile/config.json"; purge; [ -f "$profile/config.json" ]
chmod 600 "$profile/config.json"
chmod 755 "$profile"; purge; [ -f "$profile/config.json" ]
chmod 700 "$profile"
: > "$profile/keep"
purge
absent "$profile/config.json"; [ -f "$profile/keep" ]; absent "$providers/custom.json"

mkdir -p "$providers"
: > "$providers/openai.json"
for path in "$providers/openai.json" "$providers" "$home/.config"; do
    mv "$path" "$work/foreign"
    ln -s "$work/foreign" "$path"
    purge
    [ -L "$path" ]; [ -f "$providers/openai.json" ]
    rm "$path"; mv "$work/foreign" "$path"
done
for path in "$home" "$home/.config" "$providers"; do
    chmod 777 "$path"; purge; [ -f "$providers/openai.json" ]; chmod 700 "$path"
done
ln "$providers/openai.json" "$work/linked"
purge; [ -f "$providers/openai.json" ]; rm "$work/linked"
chmod 644 "$providers/openai.json"; purge; [ -f "$providers/openai.json" ]
chmod 600 "$providers/openai.json"
: > "$providers/openrouter.json"; : > "$providers/custom.json"; : > "$providers/other.json"
purge
for name in openai openrouter custom; do absent "$providers/$name.json"; done
[ -f "$providers/other.json" ]
calls

# Explicit purge may remove exact private preferences only, not arbitrary
# JSON, linked files, shared settings or anything alongside them.
for store in web access layout launcher; do
    folder=$home/.config/inkbot-$store
    file=$folder/settings.json
    mv "$work/kept-$store" "$folder"
    : > "$folder/keep"
    for path in "$file" "$folder"; do
        mv "$path" "$work/foreign"; ln -s "$work/foreign" "$path"
        purge; [ -L "$path" ]; [ -f "$file" ]
        rm "$path"; mv "$work/foreign" "$path"
    done
    ln "$file" "$work/linked"; purge; [ -f "$file" ]; rm "$work/linked"
    chmod 755 "$folder"; purge; [ -f "$file" ]; chmod 700 "$folder"
    chmod 644 "$file"; purge; [ -f "$file" ]; chmod 600 "$file"
    ln -s "$work/foreign" "$unit"; purge; [ -f "$file" ]; rm "$unit"
done
for other in '{}' '{"enabled":false,"extra":1}' '{"enabled":false}\n' '{"enabled":null}'; do
    printf '%b\n' "$other" > "$setting"; purge; printf '%b\n' "$other" | cmp -s - "$setting"
done
for value in true false; do
    printf '{"enabled":%s}\n' "$value" > "$setting"; purge; absent "$setting"
    printf '{"enabled":%s}' "$value" > "$setting"; purge; absent "$setting"
done
# Named consent is not a generic enabled record. Require the exact bytes,
# private single-link storage and explicit purge, not ordinary removal.
exa='{"enabled":true,"engine":"exa"}'
for other in "$exa" "$exa\n\n" "$exa\r\n" "$exa\0\n" "$exa\nX" \
             '{"enabled":false,"engine":"exa"}\n' '{"engine":"exa","enabled":true}\n' \
             '{"enabled":true, "engine":"exa"}\n' '{"enabled":true,"engine":"EXA"}\n' \
             '{"enabled":true,"engine":"other"}\n' '{"enabled":true,"engine":"exa","extra":1}\n'; do
    printf '%b' "$other" > "$setting"; purge; printf '%b' "$other" | cmp -s - "$setting"
done
printf '%s\n' "$exa" > "$setting"
"$managed" vellum-link; "$managed" vellum-cleanup
printf '%s\n' "$exa" | cmp -s - "$setting"
ln "$setting" "$work/linked"; purge; [ -f "$setting" ]; rm "$work/linked"
chmod 644 "$setting"; purge; [ -f "$setting" ]; chmod 600 "$setting"
purge; absent "$setting"
[ -f "$web/keep" ]
# Access files require exactly the three fields, in order, with a single LF.
for other in "$choices" "$choices\n\n" '{"enabled":false}\n' '{"library":false,"text":true,"images":true}\n' \
             '{"text":false,"library":true,"images":false,"extra":1}\n'; do
    printf '%b' "$other" > "$preference"; purge; printf '%b' "$other" | cmp -s - "$preference"
done
for text in true false; do
    for library in true false; do
        for images in true false; do
            printf '{"text":%s,"library":%s,"images":%s}\n' "$text" "$library" "$images" > "$preference"
            purge; absent "$preference"
        done
    done
done
# Only exact layout records with integer dimensions 0..9999 and LF.
for other in "$docked" "$docked\n\n" "$docked\r\n" "$docked\nX" \
             '{"dock":"side","side":1,"bottom":0}\0\n' \
             '{"dock":"left","side":1,"bottom":0}\n' \
             '{"dock":"side","side":00,"bottom":0}\n' \
             '{"dock":"side","side":0,"bottom":10000}\n' \
             '{"dock":"side","side":-1,"bottom":0}\n' \
             '{"dock":"side","side":1.5,"bottom":0}\n' \
             '{"dock":"side","side":0,"bottom":"5"}\n' \
             '{"side":0,"dock":"bottom","bottom":0}\n' \
             '{"dock":"side", "side":0,"bottom":0}\n' \
             '{"dock":"side","side":0,"bottom":0,"x":1}\n'; do
    printf '%b' "$other" > "$position"; purge; printf '%b' "$other" | cmp -s - "$position"
done
for dock in side bottom; do
    for size in 0 1 9999; do
        printf '{"dock":"%s","side":%s,"bottom":%s}\n' "$dock" "$size" "$size" > "$position"
        purge; absent "$position"
    done
done
printf '{"dock":"side","side":0,"bottom":9999}\n' > "$position"; purge; absent "$position"
# Only exact launcher visibility/placement records with a single LF.
for other in "$launcher_pref" "$launcher_pref\n\n" "$launcher_pref\r\n" "$launcher_pref\nX" \
             '{"hideWithToolbar":true}\0\n' \
             '{"hideWithToolbar":null}\n' \
             '{"hideWithToolbar":"true"}\n' \
             '{"hideWithToolbar":1}\n' \
             '{"hideWithToolbar": true}\n' \
             '{"hideWithToolbar":false,"placement":"rail"}\n' \
             '{"hideWithToolbar":true,"placement":"corner"}\n' \
             '{"hideWithToolbar":true,"placement":"left"}\n' \
             '{"hideWithToolbar":true,"extra":1}\n'; do
    printf '%b' "$other" > "$launcher_file"; purge; printf '%b' "$other" | cmp -s - "$launcher_file"
done
for value in '{"hideWithToolbar":true}' '{"hideWithToolbar":false}' '{"hideWithToolbar":true,"placement":"rail"}'; do
    printf '%s\n' "$value" > "$launcher_file"
    purge; absent "$launcher_file"
done
[ -f "$access/keep" ] && [ -f "$web/keep" ] && [ -f "$layout/keep" ] && [ -f "$launcher/keep" ]

# Vellum purge can delegate only to its own checked binary, with no active
# unit, and must preserve data if the store or helper cannot be verified.
refuse_history() {
    purge 2> "$work/warning"
    grep -Fq 'Could not safely clear all chats' "$work/warning"
    grep -Fxq 'synthetic thread' "$thread"
}
ln -s "$work/kept-history" "$history"; refuse_history; rm "$history"
mv "$work/kept-history" "$history"
chmod 755 "$history"; refuse_history; chmod 700 "$history"
chmod 777 "$package/inkbot"; refuse_history; chmod 700 "$package/inkbot"
ln "$package/inkbot" "$work/linked"; refuse_history; rm "$work/linked"
ln -s "$work/foreign" "$unit"; refuse_history; rm "$unit"
calls
: > "$work/history-refuse"; refuse_history; rm "$work/history-refuse"
calls history-purge
"$managed" vellum-link
"$helper" start demo >/dev/null
"$managed" vellum-cleanup purge
calls restart stop history-purge
absent "$thread"

# Opt-in autostart with triple dead-man's switch & semantic storage lifecycle.
as_unit=$work/etc-systemd/inkbot-autostart.service
as_wants=$work/etc-systemd/multi-user.target.wants/inkbot-autostart.service
as_dir=$home/.config/inkbot-autostart
as_state=$as_dir/state
sem_dir=$home/.config/inkbot-semantic
printf 'synthetic-qrr-so\n' > "$home/xovi/extensions.d/qt-resource-rebuilder.so"
printf 'synthetic-hashtab-v1\n' > "$home/xovi/exthome/qt-resource-rebuilder/hashtab"
cat > "$home/xovi/start" <<'MOCK'
#!/bin/sh
set -eu
# Switch 2 invariant: pending_boot=1 MUST already be persisted before touching xochitl!
grep -Fxq 'pending_boot=1' "$work/home/.config/inkbot-autostart/state"
printf 'xovi-start\n' >> "$work/log"
[ ! -f "$work/fail-xovi-start" ]
MOCK
cat > "$home/xovi/stock" <<'MOCK'
#!/bin/sh
set -eu
printf 'xovi-stock\n' >> "$work/log"
MOCK
chmod 700 "$home/xovi/start" "$home/xovi/stock"

# Fresh manual install: autostart MUST be OFF by default.
mv "$package" "$work/saved-package"
"$bundle/inkbot.sh" install >/dev/null
absent "$as_unit"; absent "$as_wants"; absent "$as_state"
[ "$("$helper" autostart status)" = 'autostart: disabled' ]
reject "$helper" autostart enable  # no active mode yet
reject "$helper" autostart invalid
reject "$helper" autostart status extra

"$helper" start demo >/dev/null
calls restart
# Refuses to overwrite a foreign unit file.
printf 'foreign unit\n' > "$as_unit"
reject "$helper" autostart enable
reject "$helper" autostart disable
grep -Fxq 'foreign unit' "$as_unit"
rm "$as_unit"

# Enable autostart: creates 0644 Type=simple unit + 0600 state in 0700 dir, enables unit.
"$helper" autostart enable >/dev/null
calls enable-autostart
[ -f "$as_unit" ] && [ "$(stat -c %a "$as_unit")" = 644 ]
grep -Fxq 'After=local-fs.target xochitl.service home.mount' "$as_unit"
grep -Fxq "RequiresMountsFor=$home" "$as_unit"
grep -Fxq 'Type=simple' "$as_unit"
grep -Fxq 'RuntimeMaxSec=90' "$as_unit"
[ -L "$as_wants" ]
[ "$(stat -c %a "$as_dir")" = 700 ]
[ "$(stat -c %a "$as_state")" = 600 ]
"$helper" autostart status > "$work/as-status"
grep -Fxq 'autostart: enabled' "$work/as-status"
grep -Fxq 'mode: demo' "$work/as-status"
grep -Fxq 'pinned_os: 3.29.0.120' "$work/as-status"
grep -Fxq 'pending_boot: 0' "$work/as-status"

# Disable autostart: disables & removes unit cleanly.
"$helper" autostart disable >/dev/null
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
[ "$("$helper" autostart status)" = 'autostart: disabled' ]

# Re-enable and verify clean boot settle (Switch 2 sets pending_boot=1 before
# xovi/start, then Switch 3 resets pending_boot=0 after healthy settle).
"$helper" autostart enable >/dev/null
calls enable-autostart
rm "$unit"  # simulate reboot: /run/systemd/system unit cleared
INKBOT_AUTOSTART_SETTLE_SEC=1 "$helper" autostart run
calls restart xovi-start
[ -f "$as_unit" ] && [ -L "$as_wants" ]
grep -Fxq 'enabled=1' "$as_state"
grep -Fxq 'pending_boot=0' "$as_state"
"$helper" autostart status | grep -Fxq 'autostart: enabled'

# Switch 1a: OS version update (IMG_VERSION) immediately auto-disarms without touching xochitl.
printf '3.30.0.1\n' > "$work/os-version"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status > "$work/as-status"
grep -Fxq 'autostart: disarmed' "$work/as-status"
grep -Fxq 'disarmed_reason: os_version_changed' "$work/as-status"
rm "$work/os-version"

# Switch 1b: XOVI hashtable change immediately auto-disarms without touching xochitl.
"$helper" autostart enable >/dev/null
calls enable-autostart
printf 'modified-hashtab-v2\n' > "$home/xovi/exthome/qt-resource-rebuilder/hashtab"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status | grep -Fxq 'disarmed_reason: hashtab_changed'

# Switch 1c: Installed InkBot file modification immediately auto-disarms without touching xochitl.
"$helper" autostart enable >/dev/null
calls enable-autostart
cp "$app/ui/KeyButton.qml" "$work/orig-keybutton.qml"
printf '// tampered\n' >> "$app/ui/KeyButton.qml"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status | grep -Fxq 'disarmed_reason: manifest_changed'
mv "$work/orig-keybutton.qml" "$app/ui/KeyButton.qml"
chmod 600 "$app/ui/KeyButton.qml"

# Switch 1d: Missing/deleted $app/inkbot executable on boot must auto-disarm cleanly (exit 0, no xochitl touch).
"$helper" autostart enable >/dev/null
calls enable-autostart
mv "$app/inkbot" "$work/saved-inkbot-bin"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status | grep -Fxq 'disarmed_reason: manifest_changed'
mv "$work/saved-inkbot-bin" "$app/inkbot"
chmod 700 "$app/inkbot"

# Switch 2: Boot-crash circuit breaker (previous boot died with pending_boot=1,
# so next reboot increments to 2 >= 2 and immediately auto-disarms without touching xochitl!).
"$helper" autostart enable >/dev/null
calls enable-autostart
sed 's/^pending_boot=0$/pending_boot=1/' "$as_state" > "$as_state.new"
chmod 600 "$as_state.new"; mv "$as_state.new" "$as_state"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls disable-autostart
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status > "$work/as-status"
grep -Fxq 'autostart: disarmed' "$work/as-status"
grep -Fxq 'disarmed_reason: boot_crash_loop' "$work/as-status"

# Switch 2b: If a persistent XOVI drop-in remained after a crash, disarm also calls xovi/stock.
"$helper" autostart enable >/dev/null
calls enable-autostart
mkdir -p "$work/etc-systemd/xochitl.service.d"
printf '[Service]\n' > "$work/etc-systemd/xochitl.service.d/00-xovi.conf"
sed 's/^pending_boot=0$/pending_boot=1/' "$as_state" > "$as_state.new"
chmod 600 "$as_state.new"; mv "$as_state.new" "$as_state"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
calls xovi-stock disable-autostart
rm -rf "$work/etc-systemd/xochitl.service.d"
absent "$as_unit"; absent "$as_wants"
"$helper" autostart status | grep -Fxq 'disarmed_reason: boot_crash_loop'

# Switch 3a: Failed /health triggers auto-rollback (stop bridge + xovi/stock) and auto-disarms!
"$helper" autostart enable >/dev/null
calls enable-autostart
: > "$work/health-fail"
INKBOT_AUTOSTART_SETTLE_SEC=0 "$helper" autostart run 2> "$work/as-err"
rm "$work/health-fail"
calls restart xovi-start stop xovi-stock disable-autostart
absent "$as_unit"; absent "$as_wants"; absent "$unit"
"$helper" autostart status > "$work/as-status"
grep -Fxq 'autostart: disarmed' "$work/as-status"
grep -Fxq 'disarmed_reason: health_check_failed' "$work/as-status"

# Switch 3b: xochitl PID crash/change mid-settle triggers auto-rollback and auto-disarms!
"$helper" start demo >/dev/null
"$helper" autostart enable >/dev/null
calls restart enable-autostart
: > "$work/xochitl-pid-flip"
rm -f "$work/xochitl-pid-calls"
INKBOT_AUTOSTART_SETTLE_SEC=1 "$helper" autostart run 2> "$work/as-err"
rm -f "$work/xochitl-pid-flip" "$work/xochitl-pid-calls"
calls restart xovi-start stop xovi-stock disable-autostart
absent "$as_unit"; absent "$as_wants"; absent "$unit"
"$helper" autostart status > "$work/as-status"
grep -Fxq 'autostart: disarmed' "$work/as-status"
grep -Fxq 'disarmed_reason: health_settle_failed' "$work/as-status"

# Uninstall disables & removes autostart unit + state, while keeping inkbot-semantic.
"$helper" start demo >/dev/null
"$helper" autostart enable >/dev/null
calls restart enable-autostart
mkdir -m700 "$sem_dir"
printf '{"enabled":false,"customSlug":"","model":""}\n' > "$sem_dir/settings.json"
"$helper" uninstall > "$work/removed"
calls stop disable-autostart
absent "$as_unit"; absent "$as_wants"; absent "$as_state"; absent "$as_dir"
[ -f "$sem_dir/settings.json" ]
grep -Fq 'inkbot-{history,drafts,study,semantic}' "$work/removed"

# Vellum cleanup purge removes autostart unit/state AND validates/purges inkbot-semantic.
mv "$work/saved-package" "$package"
"$managed" vellum-link
"$helper" start demo >/dev/null
"$helper" autostart enable >/dev/null
calls restart enable-autostart
chmod 755 "$sem_dir"
"$managed" vellum-cleanup purge 2> "$work/warning"
calls stop disable-autostart
grep -Fq 'Could not safely clear all chats' "$work/warning"
[ -f "$sem_dir/settings.json" ]
absent "$as_unit"; absent "$as_wants"; absent "$as_state"
chmod 700 "$sem_dir"
"$managed" vellum-link
"$managed" vellum-cleanup purge
calls history-purge
absent "$sem_dir/settings.json"; absent "$sem_dir"

echo 'Tablet mode and lifecycle checks passed'

if [ -n "${INKBOT_TEST_CLI:-}" ]; then
    python3 - "$INKBOT_TEST_CLI" "$work" <<'PY'
import os, pathlib, secrets, select, signal, subprocess, sys, termios, time

exe = str(pathlib.Path(sys.argv[1]).resolve(strict=True))
cmd = [exe, 'setup', '--cli']
key = secrets.token_hex(24).encode()  # synthetic marker, never an actual API key
for action in ['interrupt', 'disconnect', 'cancel', 'save']:
    home = pathlib.Path(sys.argv[2]) / ('tty-' + action)
    home.mkdir(mode=0o700)
    env = {'HOME': str(home), 'PATH': os.environ['PATH']}
    master, slave = os.openpty()
    state = termios.tcgetattr(slave)
    transcript = bytearray()
    def until(label):
        end = time.monotonic() + 5
        while label not in transcript:
            left = end - time.monotonic()
            assert left > 0 and select.select([master], [], [], left)[0], 'CLI prompt timeout'
            transcript.extend(os.read(master, 4096))
    p = subprocess.Popen(cmd, stdin=slave, stdout=subprocess.PIPE, stderr=slave, env=env)
    try:
        until(b'Choose 1')
        os.write(master, b'2\n')
        until(b'Claude model ID')
        os.write(master, b'\n')
        until(b'API key (hidden):')
        assert not termios.tcgetattr(slave)[3] & termios.ECHO
        if action == 'interrupt':
            p.send_signal(signal.SIGINT)
        else:
            os.write(master, key + b'\n')
            until(b'Save this profile')
            assert termios.tcgetattr(slave) == state
            if action == 'disconnect':
                os.close(master)
                master = None
            else:
                os.write(master, b'y\n' if action == 'save' else b'n\n')
        result, _ = p.communicate(timeout=5)
        if master is not None:
            assert termios.tcgetattr(slave) == state
            while select.select([master], [], [], 0)[0]:
                transcript.extend(os.read(master, 4096))
        assert key not in transcript and key not in result
        if action == 'save':
            assert p.returncode == 0 and result == b'live\n'
            f = home / '.config' / 'inkbot.env'
            assert f.stat().st_mode & 0o777 == 0o600
            assert f.read_bytes() == b'ANTHROPIC_API_KEY=' + key + b'\n'
            check = subprocess.run([exe, 'claude-status'], env=env, capture_output=True, timeout=5)
            assert check.returncode == 0 and not check.stdout and not check.stderr
        else:
            assert p.returncode != 0 and not result and not (home / '.config').exists()
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()
        if master is not None:
            os.close(master)
        os.close(slave)
piped = subprocess.run(cmd, env=env, input=b'6\n', capture_output=True, timeout=5)
assert piped.returncode != 0 and not piped.stdout and key not in piped.stderr
print('CLI PTY echo, cancellation, disconnect, private save and offline status passed')
PY
fi
