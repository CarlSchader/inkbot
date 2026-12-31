#!/usr/bin/env bash
# Unprivileged staging helper for disposable real Paper Pure (Tatsu) OS 3.27.1.0
# + open-source ppemu shims + XOVI + InkBot offline demo KVM testing.
#
# Zero sudo, zero Docker/Podman, zero host mounts, zero retained firmware.
# All outputs are written inside a fresh private 0700 work directory supplied by
# the caller and MUST be removed unconditionally on teardown.
set -euo pipefail
umask 077

die() { echo "tatsu-stage: $*" >&2; exit 1; }
usage() {
  die 'usage: tatsu_stage.sh WORK_DIR INKBOT_TAR_GZ [--swu PATH]'
}

(( $# == 2 || $# == 4 )) || usage
WORK=$(realpath -e "$1")
INKBOT_TAR=$(realpath -e "$2")
SWU_LOCAL=""
if (( $# == 4 )); then
  [[ $3 == --swu ]] || usage
  SWU_LOCAL=$(realpath -e "$4")
fi

[[ $EUID != 0 ]] || die 'refusing to run as root/sudo'
[[ -d $WORK && ! -L $WORK && -O $WORK && $(stat -c %a "$WORK") == 700 ]] ||
  die 'WORK_DIR must be an owned 0700 private directory (mktemp -d)'
[[ -f $INKBOT_TAR && ! -L $INKBOT_TAR ]] || die 'INKBOT_TAR_GZ must be a regular file'

SRC_DIR=$(cd "$(dirname "$0")" && pwd -P)

# Pinned public metadata (codexctl 223a3236c7, XOVI v19-23052026, paper-pure d650c714f6)
CODEXCTL_URL="https://raw.githubusercontent.com/Jayy001/codexctl/223a3236c7/data/version-ids.json"
TATSU_VER="3.27.1.0"
TATSU_KEY_SHA="7f77934c86f157a887e942ee64b1916ea957dba2bc970fb1696501d3bdc2ce78"
XOVI_URL="https://github.com/asivery/rm-xovi-extensions/releases/download/v19-23052026/xovi-aarch64.tar.gz"
XOVI_SHA="32d64d1262ddc984e3235c7d0340a398fe6d5b3efa6a979865f5977b32630d27"
PPEMU_URL="https://codeload.github.com/renxida/paper-pure/tar.gz/d650c714f6"
PPEMU_SHA="3b596de75d3c991c9b88f33a1746c50934219cfc70758deab0b70997daf37f8a"

fetch() {
  local url=$1 dst=$2 sha=$3
  curl -q --proto '=https' --proto-redir '=https' -fsSL --max-time "${4:-300}" "$url" -o "$dst.part" || return 1
  if [[ -n $sha ]]; then
    printf '%s  %s\n' "$sha" "$dst.part" | sha256sum -c --status || die "checksum mismatch: $dst"
  fi
  mv "$dst.part" "$dst"
}

mkdir -p "$WORK"/{dl,fw,src,build,zig-cache,seed-tree/opt/rmemu}

fetch "$CODEXCTL_URL" "$WORK/dl/version-ids.json" "" 60
read -r SWU_NAME SWU_SHA < <(jq -r --arg v "$TATSU_VER" '.remarkableppure[$v] | @tsv' "$WORK/dl/version-ids.json")
[[ -n $SWU_NAME && $SWU_SHA =~ ^[0-9a-f]{64}$ ]] || die "missing remarkableppure $TATSU_VER in index"

if [[ -n $SWU_LOCAL ]]; then
  [[ -f $SWU_LOCAL && ! -L $SWU_LOCAL ]] || die '--swu must be a regular file'
  cp -- "$SWU_LOCAL" "$WORK/dl/$SWU_NAME"
  printf '%s  %s\n' "$SWU_SHA" "$WORK/dl/$SWU_NAME" | sha256sum -c --status || die 'local SWU checksum mismatch'
else
  fetched=0
  while read -r mirror; do
    if fetch "${mirror/REPLACE_ID/$SWU_NAME}" "$WORK/dl/$SWU_NAME" "$SWU_SHA" 600; then
      fetched=1
      break
    fi
  done < <(jq -r '.["external-provider-urls"][] | select(contains("REPLACE_ID"))' "$WORK/dl/version-ids.json")
  (( fetched == 1 )) || die 'no public mirror succeeded; supply --swu PATH'
fi

fetch "$XOVI_URL" "$WORK/dl/xovi-aarch64.tar.gz" "$XOVI_SHA" 180
fetch "$PPEMU_URL" "$WORK/dl/paper-pure.tar.gz" "$PPEMU_SHA" 180

# Offline cryptographic verification of Tatsu SWU -> raw read-only ext4
(cd "$WORK/fw" && cpio -id --quiet < "$WORK/dl/$SWU_NAME")
IMG_GZ=("$WORK"/fw/*.ext4.verity.gz)
(( ${#IMG_GZ[@]} == 1 )) || die 'expected exactly one .ext4.verity.gz member'
gzip -dc "${IMG_GZ[0]}" > "$WORK/fw/tatsu-rootfs.ext4"

debugfs -R 'cat /usr/share/swupdate/swupdate-payload-key-pub.pem' "$WORK/fw/tatsu-rootfs.ext4" 2>/dev/null > "$WORK/fw/key.pem"
KEY_SHA=$(sha256sum "$WORK/fw/key.pem" | awk '{print $1}')
[[ $KEY_SHA == "$TATSU_KEY_SHA" ]] || die "unexpected swupdate pubkey sha256: $KEY_SHA"

nix shell nixpkgs#openssl -c openssl dgst -sha256 -verify "$WORK/fw/key.pem" \
  -signature "$WORK/fw/sw-description.sig" "$WORK/fw/sw-description" >/dev/null ||
  die 'sw-description.sig verification failed'

WANT_GZ=$(grep -A4 "filename = \"$(basename "${IMG_GZ[0]}")\"" "$WORK/fw/sw-description" |
  sed -nE 's/.*sha256 = "([0-9a-f]{64})".*/\1/p' | head -1)
HAVE_GZ=$(sha256sum "${IMG_GZ[0]}" | awk '{print $1}')
[[ -n $WANT_GZ && $WANT_GZ == "$HAVE_GZ" ]] || die 'rootfs .ext4.verity.gz sha256 mismatch vs sw-description'

rm -f "$WORK/dl/$SWU_NAME" "${IMG_GZ[0]}" "$WORK/fw/key.pem"
chmod 0600 "$WORK/fw/tatsu-rootfs.ext4"

# Cross-compile open-source ppemu shims for aarch64-linux-gnu.2.39 using pure Nix headers + zig cc
tar -xzf "$WORK/dl/paper-pure.tar.gz" -C "$WORK/src" --strip-components=1

HDR=$(nix-build --no-out-link -E '
let pkgs = import <nixpkgs> {};
in pkgs.symlinkJoin {
  name = "ppemu-headers";
  paths = [ pkgs.libdrm.dev pkgs.zlib.dev pkgs.p11-kit.dev pkgs.openssl.dev ];
}')
CROSS_LIBS=$(nix-build --no-out-link -E '
let pkgs = import <nixpkgs> {};
    c = pkgs.pkgsCross.aarch64-multiplatform;
in pkgs.symlinkJoin {
  name = "ppemu-cross-libs";
  paths = [ c.zlib.out c.openssl.out ];
}')

ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache" ZIG_LOCAL_CACHE_DIR="$WORK/zig-cache" \
  nix shell nixpkgs#zig -c sh -ec "
    zig cc -target aarch64-linux-gnu.2.39 -O2 -Wall -shared -fPIC \
      -I'$HDR/include' -L'$CROSS_LIBS/lib' \
      -o '$WORK/build/rmemu-shim.so' '$WORK/src/emu/shim'/*.c -ldl -lpthread -lz
    zig cc -target aarch64-linux-gnu.2.39 -O2 -Wall -shared -fPIC \
      -I'$HDR/include' -I'$HDR/include/p11-kit-1' -L'$CROSS_LIBS/lib' \
      -o '$WORK/build/rmemu-pkcs11.so' '$WORK/src/emu/shim/pkcs11'/*.c -lcrypto
  "

# Assemble disposable unprivileged read-only ext4 seed disk (zero sudo, zero mount)
SEED="$WORK/seed-tree"
cp "$WORK/build/rmemu-shim.so" "$WORK/build/rmemu-pkcs11.so" "$SEED/opt/rmemu/"
cp -a "$WORK/src/emu/docker/root" "$SEED/opt/rmemu/root"
cp "$WORK/dl/xovi-aarch64.tar.gz" "$SEED/xovi-aarch64.tar.gz"
cp "$INKBOT_TAR" "$SEED/inkbot.tar.gz"
cp "$SRC_DIR/guest/tatsu_boot.sh" "$SEED/tatsu_boot.sh"
chmod -R a+rX "$SEED"
chmod 0755 "$SEED/tatsu_boot.sh" "$SEED/opt/rmemu/rmemu-shim.so" "$SEED/opt/rmemu/rmemu-pkcs11.so"

rm -f "$WORK/fw/tatsu-seed.ext4"
truncate -s 32M "$WORK/fw/tatsu-seed.ext4"
nix shell nixpkgs#e2fsprogs -c mke2fs -q -t ext4 -d "$SEED" -L pure-seed "$WORK/fw/tatsu-seed.ext4"
chmod 0600 "$WORK/fw/tatsu-seed.ext4"
rm -rf "$SEED" "$WORK/src" "$WORK/zig-cache"

echo "tatsu-stage: verified rootfs=$WORK/fw/tatsu-rootfs.ext4 seed=$WORK/fw/tatsu-seed.ext4"
