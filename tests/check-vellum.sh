#!/bin/sh
# After `make vellum`: tests/check-vellum.sh dist/inkbot-dev.rsa.pub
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
app=home/root/.vellum/share/inkbot
lic=home/root/.vellum/licenses/inkbot
mkdir -p "$work/$app/ui" "$work/$lic"
cp LICENSE tablet/inkbot.sh tablet/inkbot.service "$work/$app/"
cp tablet/inkbot.qmd "$work/$app/inkbot.qmd.in"
for name in ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript Updates; do
    cp "ui/$name.qml" "$work/$app/ui/"
done
printf 'INKBOT_FLAGS=-demo\n' > "$work/$app/demo.env"
cp LICENSE "$work/$lic/"
recipe=packages/inkbot/VELBUILD
commit=$(awk -F'"' '/^_commit=/{print $2}' "$recipe")
version=$(awk -F= '/^pkgver=/{v=$2} /^pkgrel=/{r=$2} END{print v "-r" r}' "$recipe")
zig=$(awk -F= '/^_zig=/{print $2}' "$recipe")
{
    printf 'https://github.com/CarlSchader/inkbot/archive/%s.tar.gz\n' "$commit"
    for host in x86_64 aarch64; do
        printf 'https://ziglang.org/download/%s/zig-%s-linux-%s.tar.xz\n' "$zig" "$host" "$zig"
    done
} > "$work/$lic/SOURCES"

for arch in aarch64 armv7; do
    cp "dist/$arch/inkbot-$version.apk" "$work/package.apk"
    "$engine" run --rm --pull=never --network=none -i -v "$work:/check:ro" \
        ghcr.io/eeems/vbuild-builder:main sh -eu -s "$arch" "$version" <<'CHECK'
arch=$1
version=$2
apk verify --no-network --keys-dir /check/keys /check/package.apk
mkdir /payload
cd /payload
tar --ignore-zeros --warning=no-unknown-keyword -xzf /check/package.apk
app=/home/root/inkbot
base=/home/root/.vellum/share/inkbot
patch=/home/root/xovi/exthome/qt-resource-rebuilder/inkbot.qmd
key=/home/root/.config/inkbot.env
profile=/home/root/.config/inkbot-providers/custom.json
{
    (cd /check && find home)
    printf '%s\n' "${base#/}/inkbot" "${base#/}/inkbot-pdf" .PKGINFO .pre-install .post-install .pre-upgrade .post-upgrade .pre-deinstall
    printf '.SIGN.RSA.%s\n' "$(basename /check/keys/*.rsa.pub)"
} | sort > /expected
find . -mindepth 1 | cut -c3- | sort > /actual
diff -u /expected /actual
[ -z "$(find . ! -type d ! -type f -print)" ]
for f in $(cd /check && find home -type f); do cmp "$f" "/check/$f"; done
for field in 'pkgname = inkbot' "pkgver = $version" 'license = MIT' "arch = $arch"; do
    grep -Fqx "$field" .PKGINFO
done
if grep -q '^replaces =' .PKGINFO; then echo 'Must not replace an existing app' >&2; exit 1; fi
for dep in xovi 'qt-resource-rebuilder>=19' 'qt-resource-rebuilder<20' \
           'remarkable-os>=3.24' 'remarkable-os<3.31' '!rm-agent' '!inkcolumn'; do
    grep -Fqx "depend = $dep" .PKGINFO
done
case $arch in
    armv7) cpu=ARM; loader=/lib/ld-linux-armhf.so.3 ;;
    aarch64) cpu=AArch64; loader=/lib/ld-linux-aarch64.so.1 ;;
esac
for bin in inkbot inkbot-pdf; do
    [ -x ".$base/$bin" ]
    readelf -h ".$base/$bin" | grep -Eq "Machine: +$cpu$"
done
# Static Go bridge; isolated PIE helper loads the tablet's own PDFium at runtime.
if readelf -l ".$base/inkbot" | grep -Eq 'INTERP|DYNAMIC'; then exit 1; fi
readelf -h ".$base/inkbot-pdf" | grep -Eq 'Type: +DYN '
readelf -l ".$base/inkbot-pdf" | grep -Fq "[Requesting program interpreter: $loader]"
if readelf -d ".$base/inkbot-pdf" | grep -Eq 'RPATH|RUNPATH|libpdfium'; then exit 1; fi

# apk may unpack files even when pre-install fails. A failed install and
# subsequent purge must leave a colliding manual install and its key alone.
reject() { if "$@" >/dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ] || { echo "unexpected: $1" >&2; exit 1; }; }
mkdir -p "$app" "$(dirname "$key")" "$(dirname "$patch")"
echo manual > "$app/.inkbot-install"
echo fixture > "$key"
(umask 077; mkdir "$(dirname "$profile")"; echo fixture > "$profile")
reject sh .pre-install
mv home/root/.vellum /home/root/
reject sh .post-install
VELLUM_PURGE=1 sh .pre-deinstall
grep -qx manual "$app/.inkbot-install"
grep -qx fixture "$key"; grep -qx fixture "$profile"
rm "$app/.inkbot-install"; rmdir "$app"
ln -s /unrelated "$patch"
reject sh .pre-install
reject sh .post-install
[ "$(readlink "$patch")" = /unrelated ]
rm "$patch" "$key"

# A legacy install blocks migration. An old key alone is not adopted or purged.
mkdir -p /run/systemd/system
for legacy in rm-agent inkcolumn; do
    echo legacy > "/home/root/.config/$legacy.env"
    for old in "/home/root/$legacy" "/home/root/.vellum/share/$legacy" \
               "${patch%/*}/$legacy.qmd" "/run/systemd/system/$legacy.service"; do
        ln -s /unrelated "$old"
        reject sh .pre-install
        reject sh .post-install
        reject "$base/inkbot.sh" preflight --layout-only
        absent "$app"
        [ "$(readlink "$old")" = /unrelated ]
        rm "$old"
    done
done

sh .pre-install
sh .post-install
[ "$(readlink "$app")" = "$base" ]
[ -x "$app/inkbot" ]
# Managed installs may show update guidance but never gain standalone authority.
absent "$base/.inkbot-install"
absent "$key"
echo fixture > "$key"
reject "$app/inkbot.sh" uninstall
"$app/inkbot.sh" preflight --layout-only
reject "$app/inkbot.sh" preflight  # no tablet or hashtable in this container
absent "$patch"; absent "$base/mode.env"; absent "$base/inkbot.qmd"
absent /run/systemd/system/inkbot.service
(umask 077; printf 'INKBOT_FLAGS=-provider custom\n' > "$base/custom.env")
ln -s "$base/custom.env" "$base/mode.env"
{ printf 'VERSION "3.29.0.120"\n'; cat "$base/inkbot.qmd.in"; } > "$base/inkbot.qmd"
ln -s "$base/inkbot.qmd" "$patch"
sh .pre-upgrade
absent "$app"; absent "$patch"; absent "$base/mode.env"; absent "$base/custom.env"; absent "$base/inkbot.qmd"
sh .post-upgrade
[ "$(readlink "$app")" = "$base" ]
absent "$base/.inkbot-install"
sh .pre-deinstall
absent "$app"; grep -qx fixture "$key"; grep -qx fixture "$profile"
sh .post-install
VELLUM_PURGE=1 sh .pre-deinstall
absent "$app"; absent "$key"; absent "$profile"
for legacy in rm-agent inkcolumn; do grep -qx legacy "/home/root/.config/$legacy.env"; done
echo "$arch: signed manifest, architecture and ownership hooks passed"
CHECK
done
