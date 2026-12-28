#!/usr/bin/env bash
# Maintainer step: pin one completed release archive and embed the tablet
# helper. No build paths, timestamps, network access, keys or local settings.
set -euo pipefail
umask 077
export LC_ALL=C
fail() { printf 'build setup: %s\n' "$*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'usage: bash installer/build.sh ARCHIVE OUTPUT_DIR/inkbot-setup'
source_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd -P)
archive=$1
output=$2
outdir=$(dirname "$output")
[[ -f $archive && -s $archive ]] || fail "Missing release archive: $archive. Supply SETUP_BUNDLE from the verified Nix bundle."
[[ ${output##*/} == inkbot-setup && -d $outdir ]] || fail 'Choose an existing release directory and name the script inkbot-setup.'
for path in "$output" "$outdir/SHA256SUMS"; do
    [[ ! -L $path && ( ! -e $path || -f $path ) && ! $archive -ef $path ]] || fail "Unexpected output: $path"
done
work=$(mktemp -d "$outdir/.inkbot-build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

if command -v sha256sum >/dev/null; then
    hash=(sha256sum)
else
    hash=(shasum -a 256)
fi
digest() {
    local line
    line=$("${hash[@]}") || return 1
    [[ ${line%% *} =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "${line%% *}"
}

# Match the tablet helper's ordered digest list. Read only allowlisted
# regular payloads to stdout; never extract archive members into the host.
shared=(inkbot.sh inkbot.service LICENSE inkbot.qmd
        ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml)
printf 'inkbot-bundle/%s\n' README.md inkbot-{arm64,armv7} inkbot-pdf-{arm64,armv7} "${shared[@]}" |
    sort > "$work/expected"
tar -tzf "$archive" | sort > "$work/actual"
cmp -s "$work/expected" "$work/actual" || fail 'Unexpected bundle layout. Check the release file manifest.'
member_hashes() {
    local name sum
    for name do
        sum=$(tar -xOzf "$archive" "inkbot-bundle/$name" | digest) || fail "Cannot hash $name"
        [[ $sum != e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]] || fail "Empty member: $name"
        printf '%s\n' "$sum"
    done
}
app=$(digest < "$archive")
member_hashes "${shared[@]}" > "$work/shared"
for arch in arm64 armv7; do
    member_hashes "inkbot-$arch" "inkbot-pdf-$arch" > "$work/$arch"
    cat "$work/shared" >> "$work/$arch"
done
arm64=$(digest < "$work/arm64")
armv7=$(digest < "$work/armv7")
awk -v app="$app" -v arm64="$arm64" -v armv7="$armv7" '
    /^__INKBOT_TABLET_SCRIPT__$/ { exit 1 }
    { gsub(/@APP_SHA256@/, app); gsub(/@ARM64_SHA256@/, arm64); gsub(/@ARMV7_SHA256@/, armv7); print }
' "$source_dir/tablet.sh" > "$work/tablet.sh"
for expected in "$app" "$arm64" "$armv7"; do
    grep -Fq "$expected" "$work/tablet.sh" || fail 'Missing tablet release pin.'
done
sh -n "$work/tablet.sh"
helper=$(digest < "$work/tablet.sh")
TABLET="$work/tablet.sh" awk -v app="$app" -v helper="$helper" '
    /^# @EMBED_TABLET@$/ {
        while ((getline line < ENVIRON["TABLET"]) > 0) print line
        count++; next
    }
    { gsub(/@APP_SHA256@/, app); gsub(/@HELPER_SHA256@/, helper); print }
    END { if (count != 1) exit 1 }
' "$source_dir/setup.sh" > "$work/inkbot-setup"
bash -n "$work/inkbot-setup"
script=$(digest < "$work/inkbot-setup")
printf '%s  inkbot-setup\n%s  inkbot-0.13.0.tar.gz\n' "$script" "$app" > "$work/SHA256SUMS"
chmod 755 "$work/inkbot-setup"
chmod 644 "$work/SHA256SUMS"
mv -f "$work/inkbot-setup" "$output"
mv -f "$work/SHA256SUMS" "$outdir/SHA256SUMS"
printf 'Created %s and %s/SHA256SUMS\n' "$output" "$outdir"
