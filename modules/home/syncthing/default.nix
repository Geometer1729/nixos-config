{ lib, config, osConfig, ... }:
let
  # Every fleet machine's Syncthing, reached by name over the tailnet (fleet.nix).
  devices = builtins.mapAttrs
    (name: host: {
      id = host.syncthing;
      addresses = [ "tcp://${name}:22000" ];
    })
    (import ../../../fleet.nix);

  # Remove current machine from device list
  otherDevices = lib.filterAttrs (name: _: name != osConfig.networking.hostName) devices;

  syncedFolder = path: {
    inherit path;
    type = lib.mkDefault "sendreceive";
    devices = builtins.attrNames otherDevices;
    ignorePerms = false;
    # Watch for changes to sync quickly
    fsWatcherEnabled = true;
    # Keep deleted/overwritten files around so a bad merge is recoverable
    versioning = {
      type = "staggered";
      params.maxAge = toString (90 * 24 * 60 * 60);
    };
  };
in
{
  services.syncthing = {
    enable = true;

    settings = {
      devices = otherDevices;
      folders = {
        documents = syncedFolder "${config.home.homeDirectory}/Documents";
        pictures = syncedFolder "${config.home.homeDirectory}/Pictures";
        memes = syncedFolder "${config.home.homeDirectory}/memes";
        pass = {
          path = "${config.home.homeDirectory}/password-store";
          devices = builtins.attrNames otherDevices;
          ignorePerms = false;
          # Watch for changes to sync quickly
          fsWatcherEnabled = true;
        };
      };

      options = {
        # Connect directly to the explicit tailnet peers above.
        localAnnounceEnabled = false;
        globalAnnounceEnabled = false;
        natEnabled = false;
        relaysEnabled = false;
      };
    };
  };

  # Syncthing reads this from the folder root; it is never synced itself.
  home.file."Documents/.stignore".text = ''
    // Git repos. Syncthing has no notion of merging divergent history, and
    // .git never converges byte-for-byte even when the working trees agree,
    // so it would manufacture conflicts forever. These travel over git.
    /P1-wiki
    /Spivak
    /paragore/paragore_vimwiki

    // direnv caches are symlinks into this machine's nix store, which are
    // dangling anywhere else.
    .direnv
  '';
}
