{
  pkgs,
  home-manager,
  module,
  package,
}:
let
  # Build actual Home Manager generations. Never activate one in the check.
  home =
    settings:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        module
        {
          home.username = "root";
          home.homeDirectory = "/home/root";
          home.stateVersion = "26.05";
          programs.inkbot = settings;
        }
      ];
    };

  # Fail the check if a missing secret reaches a bridge (even in demo mode).
  # This package has the real tablet files but no network-capable executable.
  probe = pkgs.writeShellScript "inkbot-probe" ''
    if [[ $# == 1 && $1 == -demo && -z ''${ANTHROPIC_API_KEY:-} ]]; then
      echo demo
    else
      echo unexpected
    fi
  '';
  mock = pkgs.runCommand "inkbot-test-package" { } ''
    mkdir -p "$out/bin" "$out/share"
    ln -s ${package}/share/inkbot "$out/share/inkbot"
    ln -s ${probe} "$out/bin/inkbot"
  '';
  enabled = {
    enable = true;
    package = mock;
  };
  disabled = home { };
  demo = home enabled;
  keyPath = "/run/secrets/inkbot-not-provisioned";
  live = home (
    enabled
    // {
      provider = "anthropic";
      model = "claude-haiku-4-5";
      apiKeyFile = keyPath;
    }
  );
  rejects =
    settings: !(builtins.tryEval (home (enabled // settings)).activationPackage.drvPath).success;
in
{
  home-manager =
    assert !disabled.config.programs.inkbot.enable;
    assert disabled.config.programs.inkbot.package.GOOS == "linux";
    assert disabled.config.programs.inkbot.package.GOARCH == pkgs.stdenv.hostPlatform.go.GOARCH;
    assert !demo.config.home.file.inkbot.force;
    assert !(demo.config.systemd.user.services ? inkbot-hm);
    assert demo.config.programs.inkbot.provider == "anthropic";
    assert demo.config.programs.inkbot.model == "claude-sonnet-4-6";
    assert demo.config.programs.inkbot.apiKeyFile == null;
    assert rejects { provider = "unsupported"; };
    assert rejects { model = "bad\nmodel"; };
    assert builtins.all (apiKeyFile: rejects { inherit apiKeyFile; }) [
      "relative/path"
      "/nix/store/unsafe"
      "/home/root/nix/store/unsafe"
      "/run/../tmp/file"
      ./default.nix
      (builtins.appendContext keyPath (builtins.getContext "${package}"))
    ];
    pkgs.runCommand "inkbot-home-manager"
      {
        off = disabled.activationPackage;
        demo = demo.activationPackage;
        live = live.activationPackage;
      }
      ''
        test ! -e "$off/home-files/inkbot"
        for generation in "$demo" "$live"; do
          app="$generation/home-files/inkbot"
          test -x "$app/inkbotctl"
          test -x "$app/launch"
          test -f "$app/ui/ChatOverlay.qml"
          test -f "$app/ui/DocumentAccess.qml"
          test -f "$app/ui/Updates.qml"
          test ! -e "$app/.inkbot-install"
          test ! -L "$app/.inkbot-install"
          grep -Fxq 'Environment=HOME=/home/root' "$app/inkbot-hm.service"
          grep -Fxq "ExecStart=$(readlink -f "$app/launch")" "$app/inkbot-hm.service"
        done
        grep -Fq '${keyPath}' "$live/home-files/inkbot/launch"
        grep -Fq 'claude-haiku-4-5' "$live/home-files/inkbot/launch"
        export ANTHROPIC_API_KEY="inherited-$$"
        test "$("$demo/home-files/inkbot/launch")" = demo
        if "$live/home-files/inkbot/launch" >/dev/null 2>&1; then
          echo 'Live launcher did not require the runtime key file' >&2
          exit 1
        fi
        touch "$out"
      '';
}
