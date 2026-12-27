#!/bin/sh
# Run from any directory with Go and Qt 6's qmltestrunner on PATH.
# Reserve 127.0.0.1:47831 for this test. Never run against a live Claude bridge.
set -eu
cd "$(dirname "$0")/.."
unset ANTHROPIC_API_KEY ANTHROPIC_MODEL GOARCH GOOS GOARM
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY

work=$(mktemp -d "${TMPDIR:-/tmp}/inkcolumn-test.XXXXXX")
runner=
bridge=
cleanup() {
    for pid in $runner $bridge; do
        kill "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    done
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

CGO_ENABLED=0 GOTOOLCHAIN=local GOPROXY=off "${GO:-go}" build -buildvcs=false -o "$work/inkcolumn" ./cmd/inkcolumn

# The first Send intentionally fails. Start the real demo server only once
# Qt has observed that failure, so Retry uses the same live UI and draft.
mkfifo "$work/log"
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_LOGGING_RULES='qml.info=true' \
    "${QMLTESTRUNNER:-qmltestrunner}" -input tests/tst_Chat.qml >"$work/log" 2>&1 &
runner=$!
while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
        *'INKCOLUMN_TEST_START_DEMO')
            "$work/inkcolumn" -demo </dev/null &
            bridge=$!
            ;;
    esac
done <"$work/log"
status=0
wait "$runner" || status=$?
runner=
[ "$status" -eq 0 ] || exit "$status"
[ -n "$bridge" ] || { echo 'Demo handshake missing' >&2; exit 1; }
