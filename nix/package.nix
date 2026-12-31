{
  lib,
  stdenvNoCC,
  buildPackages,
  tabletTarget ? null,
}:
let
  # Always run the build machine's compiler, including under pkgsCross.
  native = buildPackages.buildPackages;
  inherit (native) go;
  target = if tabletTarget == null then stdenvNoCC.hostPlatform.go else tabletTarget;
  tablet =
    target.GOOS == "linux"
    && builtins.elem target.GOARCH [
      "arm"
      "arm64"
    ];
  helperArch = if target.GOARCH == "arm" then "armv7" else "arm64";

  # Nixpkgs patches Go's stdlib to look up zoneinfo, MIME and network data in
  # the store. Use the matching upstream sources, filling in the compiler,
  # generated files and tools from the binary cache. No binary rewriting.
  goRoot = native.runCommand "inkbot-goroot-${go.version}" { } ''
    mkdir "$out"
    tar -xzf ${go.src} --strip-components=1 -C "$out" go/src
    cp -rsn ${go}/share/go/. "$out/"
  '';
  ui = [
    ../ui/ChatOverlay.qml
    ../ui/DocumentAccess.qml
    ../ui/InkPad.qml
    ../ui/KeyButton.qml
    ../ui/PageContext.qml
    ../ui/RmShot.qml
    ../ui/TextKeyboard.qml
    ../ui/Transcript.qml
    ../ui/Updates.qml
  ];
in
stdenvNoCC.mkDerivation {
  pname = "inkbot" + lib.optionalString (tabletTarget != null) "-${target.GOARCH}";
  version = "0.20.0";
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions (
      ui
      ++ [
        ../go.mod
        ../cmd/inkbot-pdf/build.sh
        ../cmd/inkbot-pdf/main.c
        (lib.fileset.fileFilter (file: file.hasExt "go") ../cmd/inkbot)
        ../LICENSE
        ../README.md
        ../tablet/inkbot.sh
        ../tablet/inkbot.service
        ../tablet/inkbot.qmd
      ]
    );
  };
  nativeBuildInputs = [ go ] ++ lib.optional tablet native.zig;
  env = target // {
    GOROOT = goRoot;
    CGO_ENABLED = "0";
    GOTOOLCHAIN = "local";
    GOPROXY = "off";
  };
  buildPhase = ''
    runHook preBuild
    export GOCACHE="$TMPDIR/go-cache" GOPATH="$TMPDIR/go"
    go build -buildvcs=false -trimpath -ldflags='-s -w' -o inkbot ./cmd/inkbot
    ${lib.optionalString tablet ''
      export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-global" ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"
      sh cmd/inkbot-pdf/build.sh ${helperArch} inkbot-pdf
    ''}
    runHook postBuild
  '';
  doCheck = tabletTarget == null && stdenvNoCC.buildPlatform.canExecute stdenvNoCC.hostPlatform;
  __darwinAllowLocalNetworking = true;
  checkPhase = ''
    runHook preCheck
    go test ./...
    runHook postCheck
  '';
  installPhase = ''
    runHook preInstall
    share="$out/share/inkbot"
    install -Dm755 inkbot "$out/bin/inkbot"
    ${lib.optionalString tablet ''install -m755 inkbot-pdf "$out/bin/inkbot-pdf"''}
    install -Dm755 tablet/inkbot.sh "$share/inkbot.sh"
    install -m644 tablet/inkbot.qmd tablet/inkbot.service LICENSE README.md "$share/"
    install -d "$share/ui"
    install -m644 ui/*.qml "$share/ui/"
    runHook postInstall
  '';
  # Preserve the stock tablet's /bin/sh and the stripped target binary.
  dontFixup = true;
  allowedReferences = [ ];
  passthru = { inherit goRoot; };
  meta = {
    description = "InkBot — AI chat for reMarkable";
    homepage = "https://github.com/CarlSchader/inkbot";
    license = lib.licenses.mit;
    mainProgram = "inkbot";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
