# shellcheck shell=bash
# home-manager.nix supplies binary, model and keyFile.
set -eu
: "${binary:?}" "${model:?}" "${keyFile?}"
unset key ANTHROPIC_API_KEY ANTHROPIC_MODEL
export LC_ALL=C
badKey() {
    echo 'InkBot needs a nonempty, single-line raw key file owned by root (0400 or 0600) outside the Nix store.' >&2
    exit 1
}

if [[ -n $keyFile ]]; then
    # Validate and read the same open file. Never source user input as shell
    # code, pass the key in argv or include it in diagnostics.
    [[ -f $keyFile && ! -L $keyFile ]] || badKey
    exec 3< "$keyFile" || badKey
    target=$(readlink -e /proc/self/fd/3) || badKey
    [[ $target != */nix/store/* ]] || badKey
    IFS=: read -r owner mode size < <(stat -Lc '%u:%a:%s' /proc/self/fd/3) || badKey
    [[ $owner == 0 && ( $mode == 400 || $mode == 600 ) && $size -gt 0 && $size -le 4096 ]] || badKey
    newline=0
    if IFS= read -r key <&3; then newline=1; fi
    exec 3<&-
    [[ $key =~ ^[a-zA-Z0-9_./+-]+=*$ && $size -eq $((${#key} + newline)) ]] || badKey
fi

# Check before changing any links; systemd then checks again at exec time.
if [[ ${1-} == --check ]]; then exit 0; fi
if [[ -z $keyFile ]]; then exec "$binary" -demo; fi
export ANTHROPIC_API_KEY="$key" ANTHROPIC_MODEL="$model"
exec "$binary"
