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
mkdir -p "$bundle" "$work/system" "$home/xovi/exthome/qt-resource-rebuilder" "$profile" "$home/.vellum/share"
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
stat() { command stat -c '0:%a' "$3"; }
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
[ "$HOME" = "$work/home" ] && [ "$#" = 1 ] || exit 1
printf '%s\n' "$1" >> "$work/log"
case "$1" in
    chatgpt-login) printf 'browser prompt\n'; [ ! -f "$work/cancel" ] || exit 2; : > "$work/consent" ;;
    chatgpt-status) [ -f "$work/consent" ] || exit 3; printf 'configured\n' ;;
    chatgpt-logout) rm -f "$work/consent" ;;
    *) exit 1 ;;
esac
MOCK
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
"$bundle/inkbot.sh" stage arm64 "$package"
mv "$package/inkbot.qmd" "$package/inkbot.qmd.in"
chmod 644 "$package/demo.env"
managed=$package/inkbot.sh
reject "$managed" vellum-link
"$managed" vellum-cleanup purge
"$helper" uninstall >/dev/null
[ -f "$profile/config.json" ]; [ -f "$key" ]
"$managed" vellum-link
"$helper" start chatgpt >/dev/null
[ "$(readlink "$app/mode.env")" = "$package/chatgpt.env" ]
"$managed" vellum-cleanup
calls chatgpt-status restart stop
absent "$app"; absent "$package/chatgpt.env"; [ -f "$profile/config.json" ]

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
absent "$profile/config.json"; [ -f "$profile/keep" ]
calls
echo 'Tablet mode and lifecycle checks passed'
