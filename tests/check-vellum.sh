#!/bin/sh
# After `make vellum`: tests/check-vellum.sh dist/rm-agent-dev.rsa.pub
# Verify a reviewed build; run its archived hooks only inside fresh, offline
# vbuild containers. Do not mount the checkout, engine socket or private keys.
set -eu
if [ "$#" -ne 1 ] || [ ! -f "$1" ] || [ "$(head -n 1 "$1")" != '-----BEGIN PUBLIC KEY-----' ]; then
    echo "usage: $0 signer.rsa.pub" >&2
    exit 2
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/keys"
cp "$1" "$work/keys/"
cd "$(dirname "$0")/.."
engine=${VBUILD_DRIVER:-podman}
if [ -z "${VBUILD_DRIVER:-}" ] && ! command -v podman >/dev/null; then engine=docker; fi

# Compare the signed payload against an explicit allowlist in the source checkout.
app=home/root/.vellum/share/rm-agent
lic=home/root/.vellum/licenses/rm-agent
mkdir -p "$work/$app/ui" "$work/$lic"
cp LICENSE tablet/rm-agent.sh tablet/rm-agent.service "$work/$app/"
cp tablet/rm-agent.qmd "$work/$app/rm-agent.qmd.in"
for name in ChatOverlay InkPad KeyButton PageContext TextKeyboard Transcript; do
    cp "ui/$name.qml" "$work/$app/ui/"
done
printf 'RM_AGENT_FLAGS=-demo\n' > "$work/$app/demo.env"
cp LICENSE "$work/$lic/"
commit=$(awk -F'"' '/^_commit=/{print $2}' packages/rm-agent/VELBUILD)
printf 'https://github.com/CarlSchader/rm-agent/archive/%s.tar.gz\n' "$commit" > "$work/$lic/SOURCES"

for arch in aarch64 armv7; do
    cp "dist/$arch/rm-agent-0.1.0-r0.apk" "$work/package.apk"
    "$engine" run --rm --pull=never --network=none -i -v "$work:/check:ro" \
        ghcr.io/eeems/vbuild-builder:main sh -eu -s "$arch" <<'CHECK'
arch=$1
apk verify --no-network --keys-dir /check/keys /check/package.apk
mkdir /payload
cd /payload
tar --ignore-zeros --warning=no-unknown-keyword -xzf /check/package.apk
app=/home/root/rm-agent
base=/home/root/.vellum/share/rm-agent
patch=/home/root/xovi/exthome/qt-resource-rebuilder/rm-agent.qmd
key=/home/root/.config/rm-agent.env
{
    (cd /check && find home)
    printf '%s\n' "${base#/}/rm-agent" .PKGINFO .pre-install .post-install .pre-upgrade .post-upgrade .pre-deinstall
    printf '.SIGN.RSA.%s\n' "$(basename /check/keys/*.rsa.pub)"
} | sort > /expected
find . -mindepth 1 | cut -c3- | sort > /actual
diff -u /expected /actual
[ -z "$(find . ! -type d ! -type f -print)" ]
for f in $(cd /check && find home -type f); do cmp "$f" "/check/$f"; done
for field in 'pkgname = rm-agent' 'pkgver = 0.1.0-r0' 'license = MIT' "arch = $arch"; do
    grep -Fqx "$field" .PKGINFO
done
for dep in xovi 'qt-resource-rebuilder>=19' 'qt-resource-rebuilder<20' 'remarkable-os>=3.24' 'remarkable-os<3.31'; do
    grep -Fqx "depend = $dep" .PKGINFO
done
case $arch in armv7) cpu=ARM ;; aarch64) cpu=AArch64 ;; esac
readelf -h ".$base/rm-agent" | grep -Eq "Machine: +$cpu$"
if readelf -l ".$base/rm-agent" | grep -Eq 'INTERP|DYNAMIC'; then exit 1; fi

# apk may unpack files even when pre-install fails. A failed install and
# subsequent purge must leave a colliding manual install and its key alone.
reject() { if "$@" >/dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ] || { echo "unexpected: $1" >&2; exit 1; }; }
mkdir -p "$app" "$(dirname "$key")" "$(dirname "$patch")"
echo manual > "$app/marker"
echo fixture > "$key"
reject sh .pre-install
mv home/root/.vellum /home/root/
reject sh .post-install
VELLUM_PURGE=1 sh .pre-deinstall
grep -qx manual "$app/marker"
grep -qx fixture "$key"
rm "$app/marker"; rmdir "$app"
ln -s /unrelated "$patch"
reject sh .pre-install
reject sh .post-install
[ "$(readlink "$patch")" = /unrelated ]
rm "$patch"

sh .pre-install
sh .post-install
[ "$(readlink "$app")" = "$base" ]
[ -x "$app/rm-agent" ]
reject "$app/rm-agent.sh" uninstall
absent "$patch"; absent "$base/mode.env"; absent "$base/rm-agent.qmd"
absent /run/systemd/system/rm-agent.service
ln -s "$base/demo.env" "$base/mode.env"
{ printf 'VERSION "3.29.0.120"\n'; cat "$base/rm-agent.qmd.in"; } > "$base/rm-agent.qmd"
ln -s "$base/rm-agent.qmd" "$patch"
sh .pre-upgrade
absent "$app"; absent "$patch"; absent "$base/mode.env"; absent "$base/rm-agent.qmd"
sh .post-upgrade
[ "$(readlink "$app")" = "$base" ]
sh .pre-deinstall
absent "$app"; grep -qx fixture "$key"
sh .post-install
VELLUM_PURGE=1 sh .pre-deinstall
absent "$app"; absent "$key"
echo "$arch: signed manifest, architecture and ownership hooks passed"
CHECK
done
