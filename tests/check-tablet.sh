#!/bin/sh
# Offline lifecycle test: only the rewritten helper and mock binary run.
set -eu
umask 077
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/inkbot-tablet.XXXXXX)
trap 'rm -rf "$work"' EXIT
export work HOME="$work/ignored"
home=$work/home
bundle=$work/bundle
app=$home/inkbot
helper=$app/inkbot.sh
package=$home/.vellum/share/inkbot
unit=$work/system/inkbot.service
profile=$home/.config/inkbot-chatgpt
providers=$home/.config/inkbot-providers
mkdir -p "$bundle" "$work/system" "$home/xovi/exthome/qt-resource-rebuilder" "$profile" "$providers" "$home/.vellum/share"
cp LICENSE tablet/inkbot.qmd tablet/inkbot.service "$bundle/"
ln -s "$PWD/ui" "$bundle/ui"
grep -Fxq 'Environment=HOME=/home/root' "$bundle/inkbot.service"

# Redirect tablet paths before execution; never require root, a service manager
# or the real bridge. Keep the actual mode bits when simulating root ownership.
{
    printf '#!%s\n' "${TEST_SH:-/bin/sh}"
    cat <<'MOCK'
id() { printf '0\n'; }
uname() { printf 'aarch64\n'; }
stat() { command stat -c "0:${2#%u:}" "$3"; }
check_xovi() { version=3.29.0.120; }
systemctl() {
    case "$*" in
        'is-active rm-agent.service'|'is-active inkcolumn.service'|'cat inkbot.service') return 1 ;;
        daemon-reload) ;;
        'stop inkbot.service'|'restart inkbot.service')
            printf '%s\n' "$1" >> "$work/log"
            [ "$1" = stop ] || [ ! -f "$work/fail-start" ] ;;
        *) printf 'unexpected: %s\n' "$*" >> "$work/log"; return 1 ;;
    esac
}
MOCK
    sed -e '1d' -e '/^check_xovi() {/,/^}/d' -e "s|/home/root|$home|g" \
        -e "s|/run/systemd/system|$work/system|g" tablet/inkbot.sh
} > "$bundle/inkbot.sh"
cat > "$bundle/inkbot-arm64" <<'MOCK'
#!/bin/sh
set -eu
[ "$HOME" = "$work/home" ] || exit 1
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
printf '%s\n' "$1" >> "$work/log"
case "$1" in
    chatgpt-login) printf 'browser prompt\n'; [ ! -f "$work/cancel" ] || exit 2; : > "$work/consent" ;;
    chatgpt-status) [ -f "$work/consent" ] || exit 3; printf 'configured\n' ;;
    chatgpt-logout) rm -f "$work/consent" ;;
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
"$helper" start demo >/dev/null
printf 'INKBOT_FLAGS=-demo\n' | cmp - "$app/mode.env"
absent "$app/chatgpt.env"
ln -s "$work/legacy" "$home/rm-agent"
reject "$helper" login
reject "$helper" configure custom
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
"$helper" logout
calls chatgpt-login chatgpt-status restart chatgpt-status stop chatgpt-logout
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
    "$helper" start "$name" >/dev/null
    "$helper" logout
    [ "$(readlink "$app/mode.env")" = "$app/$name.env" ]
    printf 'INKBOT_FLAGS=-provider %s\n' "$name" | cmp - "$app/mode.env"
    calls "configure-$name" "check-$name" restart chatgpt-logout
done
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
reject "$helper" start custom
rm "$work/fail-start"
calls check-custom restart stop
absent "$unit"; absent "$app/mode.env"; absent "$app/custom.env"

# A live environment cannot override the mode. Logging out leaves Claude alone.
key=$home/.config/inkbot.env
printf 'ANTHROPIC_API_KEY=fixture\nINKBOT_FLAGS=-chatgpt\n' > "$key"
reject "$helper" start live
printf 'ANTHROPIC_API_KEY=fixture\n' > "$key"
"$helper" start live >/dev/null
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
calls restart chatgpt-logout chatgpt-status chatgpt-status restart stop
absent "$unit"; absent "$app/mode.env"; absent "$app/chatgpt.env"

# A colliding Vellum package must not purge the manual install's profile.
: > "$profile/config.json"
: > "$providers/custom.json"
"$bundle/inkbot.sh" stage arm64 "$package"
mv "$package/inkbot.qmd" "$package/inkbot.qmd.in"
chmod 644 "$package/demo.env"
managed=$package/inkbot.sh
reject "$managed" vellum-link
"$managed" vellum-cleanup purge
"$helper" uninstall >/dev/null
[ -f "$profile/config.json" ]; [ -f "$key" ]; [ -f "$providers/custom.json" ]
"$managed" vellum-link
"$helper" start chatgpt >/dev/null
[ "$(readlink "$app/mode.env")" = "$package/chatgpt.env" ]
"$helper" start custom >/dev/null
[ "$(readlink "$app/mode.env")" = "$package/custom.env" ]
"$managed" vellum-cleanup
calls chatgpt-status restart check-custom restart stop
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
echo 'Tablet mode and lifecycle checks passed'
