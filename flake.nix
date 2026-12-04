{
  description = "inner-loop: self-hosted inner loop for coding agents";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (import nixpkgs { inherit system; }));

      haskellPackage =
        pkgs:
        (pkgs.haskell.lib.overrideCabal (pkgs.haskellPackages.callCabal2nix "inner-loop-api" ./backend { })
          (drv: {
            doCheck = false;
          })
        ).overrideAttrs
          (old: {
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
              pkgs.zlib.dev
              pkgs.zstd
              pkgs.xz
              pkgs.bzip2
            ];
            buildInputs = (old.buildInputs or [ ]) ++ [
              pkgs.zlib
              pkgs.zstd
              pkgs.xz
              pkgs.bzip2
            ];
          });
    in
    {
      packages = forAllSystems (
        pkgs:
        {
          default = haskellPackage pkgs;
          inner-loop-api = haskellPackage pkgs;
        }
        // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          nixos-test = import ./nix/tests/module.nix {
            inherit pkgs;
            package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          };
          container-test = import ./nix/tests/container.nix {
            inherit pkgs;
            rootfs = self.packages.${pkgs.stdenv.hostPlatform.system}.container-rootfs;
          };
          container-system =
            self.nixosConfigurations.${pkgs.stdenv.hostPlatform.system}.config.system.build.toplevel;
          container-rootfs = pkgs.runCommand "inner-loop-container-rootfs" { } ''
            mkdir -p $out/nix/store $out/run/host/incoming $out/tmp $out/var $out/workspace $out/usr $out/sys $out/proc $out/dev
            cp -a ${
              self.nixosConfigurations.${pkgs.stdenv.hostPlatform.system}.config.system.build.toplevel
            }/. $out/
            rm -rf $out/etc
            mkdir -p $out/etc
            cp -a ${
              self.nixosConfigurations.${pkgs.stdenv.hostPlatform.system}.config.system.build.toplevel
            }/etc/. $out/etc/
            grep -q '^task:' $out/etc/passwd || echo 'task:x:1000:1000::/workspace:/bin/sh' >> $out/etc/passwd
            grep -q '^task:' $out/etc/group || echo 'task:x:1000:' >> $out/etc/group
          '';
        }
      );

      nixosModules.default = import ./nix/module.nix;

      nixosConfigurations = nixpkgs.lib.genAttrs [ "aarch64-linux" "x86_64-linux" ] (
        system:
        nixpkgs.lib.nixosSystem {
          modules = [ ./nix/container-system.nix ];
          specialArgs = { inherit system; };
        }
      );

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            actionlint
            cabal-install
            curl
            ghc
            git
            jq
            nodejs_22
            sqlite
            tlaplus
            zlib
            zlib.dev
            zstd
            xz
            bzip2
          ];
          LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
            pkgs.zstd
            pkgs.xz
            pkgs.bzip2
          ];
        };
      });

      checks = forAllSystems (pkgs: {
        haskell = haskellPackage pkgs;

        tla =
          pkgs.runCommand "inner-loop-tla"
            {
              nativeBuildInputs = [
                pkgs.nodejs_22
                pkgs.tlaplus
              ];
            }
            ''
              cp -r ${self} source
              cd source
              export HOME=$TMPDIR
              bash scripts/check-tla.sh specs/TaskStateMachine.small.cfg
              bash scripts/check-container-helper-tla.sh
              bash scripts/check-tla-mutations.sh
              touch $out
            '';
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
