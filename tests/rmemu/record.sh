#!/usr/bin/env bash
# Run from the trusted Linux workstation, never in the emulator.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
bin=$here/../../dist/record-host
usage() {
    echo 'usage: record.sh {build | login [--host USER@HOST REMOTE_CHECKOUT] | status | logout | rehearse NEW.mp4 COMMAND... | chatgpt NEW.mp4 COMMAND...}' >&2
    exit 1
}
case ${1-} in
    build)
        cd "$here/../.."
        mkdir -p "$bin"
        CGO_ENABLED=0 go build -trimpath -o "$bin/inkbot" ./cmd/inkbot
        "${CC:-cc}" -O2 "-DPDFIUM_LIBRARY=\"${PDFIUM_LIBRARY:-/usr/lib/libpdfium.so}\"" \
            cmd/inkbot-pdf/main.c -o "$bin/inkbot-pdf" -ldl -lm ;;
    login|status|logout)
        # Run on the browser computer. OpenAI requires the callback at
        # 127.0.0.1 on that computer, not at the recorder's network address.
        if [[ $1 == login && ${2-} == --host ]]; then
            [[ $# == 4 && $3 =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ && $3 != 0.0.0.0 ]] || usage
            # OpenSSH passes the command through the remote login shell.
            [[ $4 =~ ^/?[a-zA-Z0-9_.][a-zA-Z0-9_./-]*$ ]] || usage
            # Do not inherit extra LocalForward/RemoteForward directives.
            exec ssh -F /dev/null -T -o ControlMaster=no -o ControlPath=none -o ExitOnForwardFailure=yes \
                -o ForwardAgent=no -o ForwardX11=no -L 127.0.0.1:47832:127.0.0.1:47832 \
                "$3" "$4/tests/rmemu/record.sh login"
        fi
        [[ $# == 1 ]] || usage
        export HOME=$HOME/.local/share/inkbot-recording
        mkdir -p "$HOME/.config"
        exec "$bin/inkbot" "chatgpt-$1" ;;
    rehearse|chatgpt)
        mode=$1
        shift
        exec node "$here/record/host.mjs" "$mode" "$bin/inkbot" "$@" ;;
    *) usage ;;
esac
