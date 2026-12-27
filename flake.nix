{
  description = "InkBot — AI chat for reMarkable";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      eachSystem = f: lib.genAttrs systems (system: f system nixpkgs.legacyPackages.${system});
      module = import ./nix/home-manager.nix;
      environment = pkgs: package: {
        GOROOT = package.goRoot;
        GOTOOLCHAIN = "local";
        CGO_ENABLED = "0";
        QML_IMPORT_PATH = "${pkgs.qt6.qtdeclarative}/${pkgs.qt6.qtbase.qtQmlPrefix}";
        QT_PLUGIN_PATH = "${pkgs.qt6.qtbase}/${pkgs.qt6.qtbase.qtPluginPrefix}";
        FONTCONFIG_FILE = pkgs.makeFontsConf {
          fontDirectories = [ pkgs.dejavu_fonts.minimal ];
          includes = [ ];
        };
      };
    in
    {
      homeModules.default = module;
      homeManagerModules.default = module;

      packages = eachSystem (
        _: pkgs:
        let
          inkbot = pkgs.callPackage ./nix/package.nix { };
          tablet =
            target:
            pkgs.callPackage ./nix/package.nix {
              tabletTarget = target // {
                GOOS = "linux";
              };
            };
          armv7 = tablet {
            GOARCH = "arm";
            GOARM = "7";
          };
          aarch64 = tablet { GOARCH = "arm64"; };
        in
        {
          inherit inkbot armv7 aarch64;
          default = inkbot;
          bundle = pkgs.runCommand "inkbot-bundle-${inkbot.version}" { allowedReferences = [ ]; } ''
            set -o pipefail
            mkdir "$out"
            cp -R ${aarch64}/share/inkbot inkbot-bundle
            chmod u+w inkbot-bundle
            cp ${aarch64}/bin/inkbot inkbot-bundle/inkbot-arm64
            cp ${armv7}/bin/inkbot inkbot-bundle/inkbot-armv7
            cp ${aarch64}/bin/inkbot-pdf inkbot-bundle/inkbot-pdf-arm64
            cp ${armv7}/bin/inkbot-pdf inkbot-bundle/inkbot-pdf-armv7
            find inkbot-bundle -type f -print0 | LC_ALL=C sort -z |
              tar --null --files-from=- --format=ustar --mtime=@1 --owner=0 --group=0 \
                --numeric-owner --mode='u+rwX,go+rX,go-w' -cf - |
              gzip -n > "$out/inkbot.tar.gz"
          '';
        }
      );

      apps = eachSystem (
        system: _: {
          default = {
            type = "app";
            program = lib.getExe self.packages.${system}.inkbot;
            meta.description = self.packages.${system}.inkbot.meta.description;
          };
        }
      );

      devShells = eachSystem (
        system: pkgs: {
          default = pkgs.mkShellNoCC (
            (environment pkgs self.packages.${system}.inkbot)
            // {
              packages = with pkgs; [
                go
                zig
                gnumake
                gnutar
                gzip
                qt6.qtdeclarative.out
                shellcheck
                nixfmt
              ];
            }
          );
        }
      );

      checks = eachSystem (
        system: pkgs:
        let
          packages = self.packages.${system};
          package = packages.inkbot;
        in
        import ./nix/checks.nix {
          inherit pkgs packages;
          env = environment pkgs package;
        }
        // lib.optionalAttrs pkgs.stdenv.isLinux (
          import ./nix/tests {
            inherit
              pkgs
              home-manager
              module
              package
              ;
          }
        )
      );
    };
}
