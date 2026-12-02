{ config, flake, machine, pkgs, lib, ... }:
let
  # 26.05 ships nh 4.4.2. deploy needs >= 4.5.0 for
  # --continue-on-activation-failure (see deploy.sh). Use the release
  # branch's nh again once it has >= 4.5.1 (NixOS 26.11).
  inherit (import flake.inputs.nixpkgs-unstable {
    system = pkgs.stdenv.hostPlatform.system;
  }) nh;
in
{
  scripts.system = {
    directory = ./.;
    extras = with pkgs; [
      expect
      zsh
      tailscale
      iproute2
      nixos-rebuild
    ] ++ [ nh ] ++ lib.optional (config.scripts ? hyprland) config.scripts.hyprland.packages.scratchPad;
  };

  home.packages = [ nh ] ++ (with pkgs; [
    # System utilities
    home-manager
    openssh
    dust # disk usage tool
    nix-du # makes a graph of the nix store dependencies
    graphviz # renders graphs (like the nix-du ones)
    sops # needed to edit sops-nix secrets

    # Monitoring and status tools
    htop
    fastfetch
    lsof # list open files

    # Interactive tools, independent of individual scripts' runtime dependencies.
    coreutils
    curl
    fzf
    gh
    git
    jq
    libnotify
    pipewire
    pulseaudioFull
    python3
    systemd
  ]) ++ lib.optionals machine.hasGui (with pkgs; [
    wl-clipboard
    radeontop
  ]);

  # System monitoring configuration
  programs.btop = {
    enable = true;
    settings = {
      proc_sorting = "memory";
      show_swap = true;
      disks_filter = "/persist";
    };
  };

  # Session variables
  home.sessionVariables = {
    NH_FLAKE = "${config.home.homeDirectory}/conf";
  };
}
