{
  pkgs,
  packages,
  env,
}:
let
  inherit (packages)
    inkbot
    armv7
    aarch64
    bundle
    ;
  integrationFiles = pkgs.lib.fileset.toSource {
    root = ../.;
    fileset = pkgs.lib.fileset.unions [
      ../Makefile
      ../tests/integration.sh
      ../tests/tst_Chat.qml
      (pkgs.lib.fileset.fileFilter (file: file.hasExt "qml") ../ui/tests)
    ];
  };
in
{
  # The native build runs the Go tests, including the mock Claude endpoint.
  go = inkbot;

  ui =
    pkgs.runCommand "inkbot-ui-tests"
      (
        env
        // {
          nativeBuildInputs = [
            pkgs.go
            pkgs.gnumake
            pkgs.qt6.qtdeclarative.out
          ];
          __darwinAllowLocalNetworking = true;
        }
      )
      ''
        export HOME="$TMPDIR/home" XDG_RUNTIME_DIR="$TMPDIR/runtime" LC_ALL=C.UTF-8
        mkdir -m700 "$HOME" "$XDG_RUNTIME_DIR" source
        cd source
        cp -R ${inkbot.src}/. .
        chmod -R u+w .
        cp -R ${integrationFiles}/. .
        chmod -R u+w tests
        patchShebangs tests/integration.sh
        make integration
        touch "$out"
      '';

  bundle =
    pkgs.runCommand "inkbot-bundle-tests"
      {
        nativeBuildInputs = [
          pkgs.file
          pkgs.gnumake
        ];
      }
      ''
        archive=${bundle}/inkbot.tar.gz
        make -f ${../Makefile} --eval='manifest:;@printf "%s\n" $(addprefix inkbot-bundle/,$(FILES))' manifest | sort > expected
        tar -tzf "$archive" | sort > actual
        diff -u expected actual
        tar -xzf "$archive"
        cd inkbot-bundle
        cmp inkbot-arm64 ${aarch64}/bin/inkbot
        cmp inkbot-armv7 ${armv7}/bin/inkbot
        file inkbot-arm64 | grep -E 'ELF 64-bit.*aarch64.*statically linked'
        file inkbot-armv7 | grep -E 'ELF 32-bit.*ARM, EABI5.*statically linked'
        test "$(head -n1 inkbot.sh)" = '#!/bin/sh'
        test -x inkbot.sh
        for binary in inkbot-arm64 inkbot-armv7; do
          test -x "$binary"
          grep -aq '/etc/ssl/certs/ca-certificates.crt' "$binary"
        done
        if grep -arq /nix/store/ .; then
          echo 'Unexpected Nix store path in tablet bundle' >&2
          exit 1
        fi
        touch "$out"
      '';
}
