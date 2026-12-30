{
  description = "Brian's nixos config";

  inputs = {
    # Principle inputs (updated by `nix run .#update`)
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    nix-darwin.url = "github:LnL7/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    flake-parts.url = "github:hercules-ci/flake-parts";
    nixos-unified.url = "github:srid/nixos-unified";

    # Nix modules and package sets
    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
    nixvim.url = "github:nix-community/nixvim/nixos-26.11";
    nixvim.inputs.nixpkgs.follows = "nixpkgs";
    nixvim.inputs.flake-parts.follows = "flake-parts";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    impermanence.url = "github:nix-community/impermanence";
    impermanence.inputs.nixpkgs.follows = "nixpkgs";
    impermanence.inputs.home-manager.follows = "home-manager";
    stylix.url = "github:danth/stylix/release-26.11";
    stylix.inputs.nixpkgs.follows = "nixpkgs";
    stylix.inputs.flake-parts.follows = "flake-parts";
    stylix.inputs.nur.follows = "nur";
    # HACK: Stylix still pins tinted-tmux before tmux 3.8 theme colour support,
    # leaving popups and menus opaque grey. Follow upstream until Stylix catches up.
    # Upstream: tinted-theming/tinted-tmux#32
    # Remove when: Stylix's flake.lock pins tinted-tmux at or after the merge
    # of #32 (d75ac4e); then drop this input and the follows.
    tinted-tmux = {
      url = "github:tinted-theming/tinted-tmux";
      flake = false;
    };
    stylix.inputs.tinted-tmux.follows = "tinted-tmux";
    sops-nix.url = "github:mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
    nur.url = "github:nix-community/NUR";
    nur.inputs.nixpkgs.follows = "nixpkgs";
    nur.inputs.flake-parts.follows = "flake-parts";
    homeassistant-smartrent.url = "github:ZacheryThomas/homeassistant-smartrent";
    homeassistant-smartrent.flake = false;
    git-hooks.url = "github:cachix/git-hooks.nix";
    git-hooks.inputs.nixpkgs.follows = "nixpkgs";
    shuck.url = "github:ewhauser/shuck";
    shuck.flake = false;
    claude-code.url = "github:sadjow/claude-code-nix";
    claude-code.inputs.nixpkgs.follows = "nixpkgs";
    # `production` carries every release; `dev` is ahead of it. Hex's glibc must not be
    # older than the system's, or it finds no Vulkan adapter, so it follows nixpkgs.
    hex.url = "github:anomalyco/hex/production";
    hex.inputs.nixpkgs.follows = "nixpkgs";
    hex.inputs.home-manager.follows = "home-manager";

    # Custom source pins used by local modules.
    # These are flake inputs so `nix flake update` can move them intentionally.
    telescope-vimwiki-nvim.url = "github:ElPiloto/telescope-vimwiki.nvim";
    telescope-vimwiki-nvim.flake = false;
    nvim-luaref.url = "github:milisims/nvim-luaref";
    nvim-luaref.flake = false;
    ocaml-nvim.url = "github:andreypopp/ocaml.nvim";
    ocaml-nvim.flake = false;
    recover-vim.url = "github:chrisbra/Recover.vim";
    recover-vim.flake = false;
    zsh-nix-shell.url = "github:chisui/zsh-nix-shell";
    zsh-nix-shell.flake = false;
    # npm packages, pinned to exact (immutable) tarballs: a lock of a dist-tag URL breaks once the tag
    # moves and the locked copy isn't in the store. `# npm: <tag>` names the tag `flake-repin`
    # (run by `just update` and `flake-update`) moves each pin to.
    opencode-npm.url = "tarball+https://registry.npmjs.org/@opencode/cli-linux-x64/-/cli-linux-x64-2.5.1.tgz"; # npm: latest
    opencode-npm.flake = false;
    browse-npm.url = "tarball+https://registry.npmjs.org/@opencode/browse-linux-x64/-/browse-linux-x64-0.4.0.tgz"; # npm: latest
    browse-npm.flake = false;
    opencode-mobile-notifications-npm.url = "tarball+https://registry.npmjs.org/opencode-mobile-notifications/-/opencode-mobile-notifications-0.1.2.tgz"; # npm: latest
    opencode-mobile-notifications-npm.flake = false;
    opencode-vim-plugin-npm.url = "tarball+https://registry.npmjs.org/@leohenon/opencode-vim-plugin/-/opencode-vim-plugin-0.2.0.tgz"; # npm: latest
    opencode-vim-plugin-npm.flake = false;
    # Kokoro 1.0 for sherpa-onnx from its Hugging Face mirror, locked by commit: the
    # GitHub release asset (tts-models/kokoro-multi-lang-v1_0.tar.bz2) is re-uploaded
    # under the same URL, which a lock can't fetch again once it moves.
    kokoro.url = "git+https://huggingface.co/csukuangfj/kokoro-multi-lang-v1_0?ref=main&lfs=1";
    kokoro.flake = false;
    claude-icon.url = "file+https://uxwing.com/wp-content/themes/uxwing/download/brands-and-social-media/claude-ai-icon.svg";
    claude-icon.flake = false;
    # The pf1 release's system.json; `# gitlab: latest` has `flake-repin` move it to the newest release.
    pf1-system.url = "file+https://gitlab.com/foundryvtt_pathfinder1e/foundryvtt-pathfinder1/-/releases/v11.11/downloads/system.json"; # gitlab: latest
    pf1-system.flake = false;

    # Work
    linearis.url = "github:linearis-oss/linearis";
    linearis.flake = false;
    # Keep the published artifact aligned with the source input; the mutable
    # `next` tag can move ahead before the repository version is bumped.
    linearis-npm.url = "file+https://registry.npmjs.org/linearis/2026.9.0-next.3";
    linearis-npm.flake = false;

    # taskopen master: 2.0.3 needs pcre v1, which nixpkgs 26.11 removed. Part of the
    # overlays/taskopen hack; its marker says when both go.
    taskopen.url = "git+https://codeberg.org/jschlatow/taskopen";
    taskopen.flake = false;
  };

  # Wired using https://nixos-unified.org/autowiring.html
  outputs = inputs:
    inputs.nixos-unified.lib.mkFlake
      { inherit inputs; root = ./.; systems = [ "x86_64-linux" ]; }
    // {
      # Pins with nothing to fetch, kept here beside the inputs. `flake-repin` moves them.
      pins = {
        # HACK: held on Foundry v13 (`# docker: 13`) because the pf1 system, which the WOTLK
        # world uses, refuses to load on v14.
        # Upstream: https://gitlab.com/foundryvtt_pathfinder1e/foundryvtt-pathfinder1/-/work_items/5044
        # Remove when: a pf1 release's system.json has compatibility.maximum >= 14
        # (modules/nixos/foundryvtt.nix warns); then follow `# docker: release`, run
        # flake-repin and update pf1 in Foundry.
        #
        # A container image's digest is its pin; Docker Hub only publishes it in metadata that changes
        # on every pull, so it can't be an input.
        foundryvtt-image = "docker.io/felddy/foundryvtt@sha256:41d518782f2fabbec887413c56da8ef8175c22fb5a75fde45382661443a8ae6b"; # docker: 13
      };
    };
}
