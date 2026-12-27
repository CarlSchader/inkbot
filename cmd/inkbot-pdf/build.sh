#!/bin/sh
# Target the stock tablet's glibc loader, including when building on NixOS.
# This small executable links PDFium at runtime; the library is not shipped.
set -eu
out=$2
case "$1" in
    arm64|aarch64) set -- -target aarch64-linux-gnu.2.28 ;;
    armv7) set -- -target arm-linux-gnueabihf.2.28 -mcpu=cortex_a9 ;;
    *) echo 'expected armv7 or arm64' >&2; exit 2 ;;
esac
exec "${ZIG:-zig}" cc "$@" -std=c11 -O2 -Wall -Wextra -Werror -s \
    -fPIE -pie -fstack-protector-strong -Wl,-z,relro,-z,now \
    "$(dirname "$0")/main.c" -ldl -lm -o "$out"
