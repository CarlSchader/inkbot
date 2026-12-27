{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.inkbot;
  tablet =
    pkgs.stdenv.hostPlatform.isLinux
    && config.home.username == "root"
    && config.home.homeDirectory == "/home/root";

  # A path *string* on the tablet, not a Nix path, derivation or secret.
  # reNix also exposes the store through its backing mount at ~/nix/store.
  safeKeyFile =
    path:
    path == null
    || (
      !builtins.hasContext path
      && lib.hasPrefix "/" path
      && !lib.hasInfix "/nix/store/" "${path}/"
      && lib.all (s: s != "." && s != ".." && builtins.match "[A-Za-z0-9_.-]+" s != null) (
        lib.splitString "/" (lib.removePrefix "/" path)
      )
    );
  safeModel =
    model:
    !builtins.hasContext model && builtins.match "[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}" model != null;
  share = "${cfg.package}/share/inkbot";

  # The template contains only the *name* of the runtime key file. Only the
  # service launcher ever loads it, not the Nix evaluator or an activation.
  launch =
    # Also enforce these constraints if the file output is evaluated directly.
    assert safeKeyFile cfg.apiKeyFile && safeModel cfg.model;
    pkgs.writeShellScript "inkbot-launch" ''
      set +x
      export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
      binary=${cfg.package}/bin/inkbot
      model=${lib.escapeShellArg cfg.model}
      keyFile=${lib.escapeShellArg (if cfg.apiKeyFile == null then "" else cfg.apiKeyFile)}
      ${builtins.readFile ./launch.sh}
    '';
  controller = pkgs.writeShellScript "inkbotctl" ''
    set +x
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.diffutils
        pkgs.gnugrep
        pkgs.gawk
      ]
    }:/usr/bin:/bin
    ${builtins.readFile ./inkbotctl.sh}
  '';
  service = pkgs.writeText "inkbot-hm.service" ''
    [Unit]
    Description=InkBot Home Manager bridge
    [Service]
    Type=exec
    Environment=HOME=/home/root
    ExecStart=${launch}
    UMask=0077
    LimitCORE=0
    NoNewPrivileges=yes
  '';
  app = pkgs.linkFarm "inkbot-home" {
    ui = "${share}/ui";
    "inkbot.qmd.in" = "${share}/inkbot.qmd";
    "preflight.sh" = "${share}/inkbot.sh";
    inkbotctl = controller;
    "inkbot-hm.service" = service;
    inherit launch;
  };

in
{
  options.programs.inkbot = {
    enable = lib.mkEnableOption "InkBot on a stock reMarkable tablet with XOVI";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix { }";
      description = "InkBot package for the tablet, including share/inkbot.";
    };
    provider = lib.mkOption {
      type = lib.types.enum [ "anthropic" ];
      default = "anthropic";
      description = "Provider for live chat. Only Anthropic is supported.";
    };
    model = lib.mkOption {
      type = lib.types.str;
      default = "claude-sonnet-4-6";
      description = "Anthropic model ID for live chat.";
    };
    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/secrets/anthropic";
      description = "Absolute string path to a root-owned 0400/0600 raw key file on the tablet. Null selects offline demo.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = tablet;
          message = "InkBot requires Linux and root's home at /home/root.";
        }
        {
          assertion = cfg.provider == "anthropic" && !builtins.hasContext cfg.provider;
          message = "InkBot supports the anthropic provider only.";
        }
        {
          assertion = safeModel cfg.model;
          message = "programs.inkbot.model must be a plain model ID.";
        }
        {
          assertion = safeKeyFile cfg.apiKeyFile;
          message = "programs.inkbot.apiKeyFile must be a clean absolute path string outside the Nix store, or null.";
        }
      ];
      home.file.inkbot = {
        source = app;
        force = false;
      };
      # reNix otherwise moves foreign home files aside before linkGeneration.
      home.activation.inkbotCheck = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
        ${app}/inkbotctl check "''${oldGenPath:-}/home-files/inkbot"
      '';
    })
    # Keep this hook while disabled so the last generation can clean up its
    # own runtime state. Don't start the bridge or restart the tablet UI.
    (lib.mkIf tablet {
      home.activation.inkbotCleanup = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
        if [[ -n "''${oldGenPath:-}" ]]; then
          oldInkBot="$oldGenPath/home-files/inkbot"
          if [[ -L "$oldInkBot" && $(readlink "$oldInkBot") == ${builtins.storeDir}/*-inkbot-home \
                && -x "$oldInkBot/inkbotctl" && -f "$oldInkBot/inkbot-hm.service" \
                && ! "$oldInkBot" -ef "$newGenPath/home-files/inkbot" ]]; then
            run "$oldInkBot/inkbotctl" stop
          fi
        fi
      '';
    })
  ];
}
