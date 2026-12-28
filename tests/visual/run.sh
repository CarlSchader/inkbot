#!/usr/bin/env bash
# Desktop only. Run against a reviewed source tree, never a tablet or personal data.
# UI_SHA256: (cd "$source" && sha256sum ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml | sha256sum)
set -euo pipefail
umask 077
ulimit -c 0
fail() { echo "visual: $*" >&2; exit 1; }
[[ $# == 3 ]] || fail 'usage: tests/visual/run.sh SOURCE_ROOT UI_SHA256 /absolute/new-output-dir'
[[ $(uname -s) == Linux && $EUID != 0 ]] || fail 'requires non-root Linux with private user and network namespaces'
[[ $2 =~ ^[0-9a-f]{64}$ ]] || fail 'expected the SHA-256 of the reviewed nine-file UI manifest'
here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(realpath -e "$here/../..")
source=$(realpath -e -- "$1")
[[ -d $source/ui && ! -L $source/ui ]] || fail 'expected a real ui directory'
[[ $3 == /* && $3 != */ && ! -e $3 && ! -L $3 ]] || fail 'use a new absolute output directory'
output=$(realpath -e -- "$(dirname -- "$3")")/${3##*/}
[[ $output != "$repo"/* && $output != "$source"/* ]] || fail 'keep captures outside both source trees'
for tool in node unshare ip magick fc-match "${QMLTESTRUNNER:-qmltestrunner}"; do
    command -v "$tool" >/dev/null || fail "missing $tool"
done

# Exclusive output reservation. Never remove or overwrite a previous review.
mkdir -m 700 -- "$output"
work=$(mktemp -d "$output/.render.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir -p source/{ui,tests} home/{cache,run,tmp} frames review
for file in ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml; do
    [[ -f $source/$file && ! -L $source/$file ]] || fail "missing or linked $file"
    cp -P -- "$source/$file" "source/$file"
    [[ -f source/$file && ! -L source/$file ]] || fail "not a regular file: $file"
done
(cd source && LC_ALL=C sha256sum ui/*.qml) >ui.sha256
printf '%s  ui.sha256\n' "$2" | sha256sum --check --status || fail 'UI digest mismatch; nothing executed'
cp "$here/tst_Visual.qml" source/tests/
cp "$here/render.mjs" .

# Never fall back to the host network or an existing bridge. Drop inherited
# proxy, desktop, Node and credential settings and isolate all caches.
env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work/home/tmp" \
    XDG_CACHE_HOME="$work/home/cache" XDG_RUNTIME_DIR="$work/home/run" \
    LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=UTC QT_QPA_PLATFORM=offscreen \
    QT_QUICK_BACKEND=software QSG_RENDER_LOOP=basic QT_SCALE_FACTOR=1 \
    QT_FATAL_WARNINGS=1 QML_DISABLE_DISK_CACHE=1 QML_IMPORT_PATH="${QML_IMPORT_PATH:-}" \
    QML2_IMPORT_PATH="${QML2_IMPORT_PATH:-}" QT_PLUGIN_PATH="${QT_PLUGIN_PATH:-}" \
    ${FONTCONFIG_FILE:+"FONTCONFIG_FILE=$FONTCONFIG_FILE"} QMLTESTRUNNER="${QMLTESTRUNNER:-qmltestrunner}" \
    MAGICK_THREAD_LIMIT=1 MAGICK_MEMORY_LIMIT=160MiB MAGICK_MAP_LIMIT=224MiB \
    timeout 180s unshare -Urn -- bash -ec 'ip link set lo up; exec node render.mjs'
mv -T frames "$output/frames"
mv -T review "$output/review"
mv -T ui.sha256 "$output/ui.sha256"
printf 'Inspect the 36 synthetic frames and labeled sheets in %s\n' "$output"
