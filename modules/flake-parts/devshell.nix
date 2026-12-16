{ inputs, ... }:
{
  imports = [
    (inputs.git-hooks + /flake-module.nix)
  ];

  perSystem = { config, lib, pkgs, ... }:
    let
      # Health checks use the host's own nvim, nix, and services, so they check
      # whichever machine runs them.
      # The scripts option outside a system, for scripts the dev shell needs.
      scripts = (lib.evalModules {
        specialArgs = { inherit pkgs; machine.hasGui = false; };
        modules = [
          ../nixos/scripts/module.nix
          ({ config, ... }: {
            scripts.health = {
              directory = ../health;
              overrides.health.extras =
                lib.attrValues (removeAttrs config.scripts.health.packages [ "health" ]);
              overrides.remote-builds-health.runtimeEnv =
                let
                  fleet = import ../../fleet.nix;
                  having = role: toString (lib.attrNames (lib.filterAttrs (_: host: host ? ${role}) fleet));
                in
                {
                  FLEET_HOSTS = toString (lib.attrNames fleet);
                  FLEET_BUILDER = having "builder";
                  FLEET_CACHES = having "cache";
                };
            };
            scripts.nix = {
              directory = ../nixos/nix;
              extras = [ pkgs.python3 ];
            };
          })
        ];
      }).config.scripts;
      health = scripts.health.packages;

      # HACK: nixpkgs has no shuck package, so build it from the shuck input.
      # Remove when: nixpkgs has a shuck package (`pkgs ? shuck`); use it and drop the input.
      shuck = lib.warnIf (pkgs ? shuck) "nixpkgs has shuck: use it in modules/flake-parts/devshell.nix and drop the shuck input" pkgs.rustPlatform.buildRustPackage {
        pname = "shuck";
        version = (fromTOML (builtins.readFile "${inputs.shuck}/Cargo.toml")).workspace.package.version;
        src = inputs.shuck;
        cargoLock.lockFile = "${inputs.shuck}/Cargo.lock";
        cargoBuildFlags = [ "-p" "shuck-cli" ];
        doCheck = false;
      };
    in
    {
      devShells.default = pkgs.mkShell {
        name = "nixos-unified-template-shell";
        meta.description = "Shell environment for modifying this Nix configuration";
        inputsFrom = [
          config.pre-commit.devShell # See ./nix/modules/formatter.nix
        ];
        packages = with pkgs; [
          just
          nixd
          lua-language-server # for nvim config stuff
          bash-language-server
          shellcheck
          shuck
          nodejs_24
          bun
          typescript
          typescript-language-server
          yaml-language-server
          ssh-to-age
        ] ++ lib.attrValues health;

      };

      pre-commit.settings.hooks = {
        actionlint.enable = true;
        deadnix.enable = true;
        nixf-diagnose.enable = true;
        nixpkgs-fmt.enable = true;
        statix.enable = true;
        shuck = {
          enable = true;
          name = "shuck";
          entry = "${shuck}/bin/shuck check";
          files = "\\.zsh$";
        };
        # Every HACK: marker needs a removal condition (AGENTS.md, Hacks).
        hacks = {
          enable = true;
          name = "hacks";
          entry = "${scripts.nix.packages.hacks}/bin/hacks --check";
          pass_filenames = false;
          always_run = true;
        };
      };
    };
}
