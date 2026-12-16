{ flake, config, lib, pkgs, ... }:
let
  # The fleet's binary caches other than this machine's own (fleet.nix).
  caches = lib.filterAttrs (name: host: host ? cache && name != config.networking.hostName)
    (import ../../../fleet.nix);
  cacheUrls = [ "https://cache.nixos.org" ] ++ lib.mapAttrsToList
    (name: host: "http://${name}:5000?priority=${toString host.cache.priority}&retry-attempts=1")
    caches;
in
{
  scripts.nix = {
    directory = ./.;
    extras = [ config.nix.package pkgs.gh pkgs.python3 ];
    overrides.flake-update.extras = [
      config.scripts.nix.packages.flake-changelog
      config.scripts.nix.packages.flake-repin
      config.scripts.nix.packages.nixpkgs-changelog
    ];
  };

  nix = {
    nixPath = [ "nixpkgs=${flake.inputs.nixpkgs}" ];

    package = lib.mkDefault pkgs.nixVersions.latest;
    settings = {
      substituters = cacheUrls;
      trusted-substituters = cacheUrls;
      # Fail fast when a LAN cache is offline instead of stalling every nix command
      connect-timeout = 3;
      # An unreachable cache whose nix-cache-info is still in the disk cache
      # (narinfo-cache-meta-ttl) stays in the list, and without fallback its
      # query error is fatal for every path no earlier cache has, i.e.
      # everything built locally. With it the error is logged and Nix builds.
      fallback = true;
      # A cache that accepts connections but never answers (a crashed
      # nix-serve worker) stalled builds for the default 300 s. This counts
      # time without data, not total download time.
      stalled-download-timeout = 30;
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      ] ++ lib.mapAttrsToList (_: host: host.cache.publicKey) caches;
      warn-dirty = false;
      accept-flake-config = true;
      log-lines = 25;
      auto-optimise-store = false;
      experimental-features = [ "nix-command" "flakes" "recursive-nix" ];
      trusted-users = [ "root" config.mainUser ];
      keep-outputs = true;
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 21d";
    };
  };

  # Builds and substitutions yield the CPU and disk to everything else. cgroup
  # weights only compete between siblings, so the daemon gets its own top-level
  # slice rather than a low weight inside system.slice. IOWeight also covers the
  # daemon's deferred writeback, and only BFQ enforces it.
  systemd.slices.background.sliceConfig = {
    CPUWeight = "idle";
    IOWeight = 10;
  };
  systemd.services.nix-daemon.serviceConfig.Slice = "background.slice";

  boot.kernelModules = [ "bfq" ];
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="nvme[0-9]*n[0-9]*|sd[a-z]*", ATTR{queue/scheduler}="bfq"
  '';

  # Throttle heavy writers early instead of letting gigabytes of dirty pages
  # build up and stall every fsync when they flush.
  boot.kernel.sysctl = {
    "vm.dirty_background_bytes" = 64 * 1024 * 1024;
    "vm.dirty_bytes" = 256 * 1024 * 1024;
  };
}
