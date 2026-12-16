{ flake
, config
, pkgs
, ...
}:
let
  # HACK: nixpkgs has no linearis, so it is built here from its npm tarball
  # (linearis-npm) and the source repository's lockfile, without devDependencies.
  # Remove when: nixpkgs has a linearis package (pkgs ? linearis); then drop the
  # linearis and linearis-npm inputs too.
  linearisSource = flake.inputs.linearis;
  linearisPackage = builtins.fromJSON (builtins.readFile "${linearisSource}/package.json");
  linearisLock = builtins.fromJSON (builtins.readFile "${linearisSource}/package-lock.json");
  linearisNpm = builtins.fromJSON (builtins.readFile flake.inputs.linearis-npm);
  linearisRuntimePackage = removeAttrs linearisPackage [ "devDependencies" ];
  linearisRuntimePackages = pkgs.lib.filterAttrs
    (
      _: dependency: !(dependency.dev or false)
    )
    linearisLock.packages;
  linearisRuntimeLock = linearisLock // {
    packages = linearisRuntimePackages // {
      "" = removeAttrs linearisRuntimePackages."" [ "devDependencies" ];
    };
  };

  linearis =
    assert linearisPackage.version == linearisNpm.version;
    pkgs.buildNpmPackage {
      pname = "linearis";
      inherit (linearisPackage) version;
      src = pkgs.fetchurl {
        url = linearisNpm.dist.tarball;
        hash = linearisNpm.dist.integrity;
      };
      sourceRoot = "package";

      npmDeps = pkgs.importNpmLock {
        npmRoot = linearisSource;
        package = linearisRuntimePackage;
        packageLock = linearisRuntimeLock;
      };
      npmConfigHook = pkgs.importNpmLock.npmConfigHook;
      npmFlags = [ "--ignore-scripts" ];
      npmInstallFlags = [ "--ignore-scripts" ];
      dontNpmBuild = true; # npm publishes pre-built JavaScript.

      nodejs = pkgs.nodejs_22;
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postFixup = ''
        wrapProgram $out/bin/linearis \
          --run 'if [ -z "''${LINEAR_API_TOKEN:-}" ] && [ -r /run/secrets/linear_api_key ]; then export LINEAR_API_TOKEN="$(< /run/secrets/linear_api_key)"; fi'
      '';
    };
in
{
  warnings = pkgs.lib.optional (pkgs ? linearis)
    "nixpkgs has linearis: use it in modules/home/work and drop the linearis and linearis-npm inputs";

  scripts.work = {
    directory = ./.;
    extras = [
      linearis
      config.scripts.opencode-launch.packages.opencode-start
      config.programs.rofi.package
    ];
  };
  # Linear tickets get their worktree and session through opencode-start.
  scripts.opencode-launch.extras = [ linearis ];

  home.packages = with pkgs; [
    linearis
    # brave-xdg-open inherits Slack's environment, so links land in Work.
    (slack.overrideAttrs (old: {
      postFixup = (old.postFixup or "") + ''
        wrapProgram $out/bin/slack --set BRAVE_CONTAINER Work
      '';
    }))
    google-chrome
  ];

  programs.zsh.initContent = ''
    if [ -f /run/secrets/linear_api_key ]; then
      LINEAR_API_TOKEN="$(< /run/secrets/linear_api_key)"
      export LINEAR_API_TOKEN
    fi
  '';

  # grim-monolith dev shells decrypt agenix secrets with ~/.ssh/id_agenix.
  home.file.".ssh/id_agenix".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.ssh/id_ed25519";

  programs.ssh.settings =
    let
      me = {
        IdentityFile = "${config.home.homeDirectory}/.ssh/id_ed25519";
      };
    in
    {
      firefly = me // {
        HostName = "35.197.253.212";
        # TECH has readonly on firefly since geosurge-ai/darksteel-forge#1599 (root is ADMIN-only).
        User = "readonly";
      };
      vault = me // {
        HostName = "vault.geosurge.ai";
        User = "doma";
      };
      geomancer = me // {
        HostName = "geomancer.geosurge.ai";
        User = "operator";
      };
    };
}
