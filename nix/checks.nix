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
      ../tests/documents_test.go
      ../tests/streaming_test.go
      ../tests/tst_Chat.qml
      ../tests/tst_Streaming.qml
      ../tests/tst_actions.qml
      ../tests/tst_connections.qml
      (pkgs.lib.fileset.maybeMissing ../tests/tst_custom_profiles.qml)
      (pkgs.lib.fileset.maybeMissing ../tests/tst_drafts.qml)
      (pkgs.lib.fileset.maybeMissing ../tests/tst_export_pdf.qml)
      ../tests/tst_history.qml
      ../tests/tst_context.qml
      (pkgs.lib.fileset.maybeMissing ../tests/tst_library_search.qml)
      (pkgs.lib.fileset.maybeMissing ../tests/tst_semantic_search.qml)
      (pkgs.lib.fileset.maybeMissing ../tests/tst_study.qml)
      ../tests/tst_update.qml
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
        ${pkgs.lib.optionalString pkgs.stdenv.isLinux "QT_FATAL_WARNINGS=1 "}make integration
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
        cmp inkbot-pdf-arm64 ${aarch64}/bin/inkbot-pdf
        cmp inkbot-pdf-armv7 ${armv7}/bin/inkbot-pdf
        test -x inkbot-pdf-arm64 && test -x inkbot-pdf-armv7
        file inkbot-pdf-arm64 | grep -F '/lib/ld-linux-aarch64.so.1'
        file inkbot-pdf-armv7 | grep -F '/lib/ld-linux-armhf.so.3'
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
// pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
  # Only this test uses a host PDFium binary, pinned through nixpkgs. It is
  # not a runtime dependency of the app, dev shell or tablet archive.
  pdf =
    pkgs.runCommand "inkbot-pdf-tests"
      (
        env
        // {
          nativeBuildInputs = [
            pkgs.go
            pkgs.stdenv.cc
          ];
        }
      )
      ''
        export HOME="$TMPDIR" GOCACHE="$TMPDIR/go-cache"
        cp -R ${inkbot.src} source
        chmod -R u+w source
        cd source
        $CC -std=c11 -O2 -Wall -Wextra -Werror \
          -DPDFIUM_LIBRARY='"${pkgs.python3Packages.pypdfium2.PDFIUM_BINARY}"' \
          cmd/inkbot-pdf/main.c -Wl,--no-as-needed -lgcc_s -ldl -lm -o inkbot-pdf
        INKBOT_TEST_PDF_HELPER="$PWD/inkbot-pdf" go test -v -run '^Test(PDF|DocumentMappedPDF|ExportPDF)' ./cmd/inkbot
        touch "$out"
      '';
}
