# Hex local voice dictation (https://anoma.ly/hex). Hyprland binds its push-to-talk key.
{ flake, config, ... }:
{
  home-manager.users.${config.mainUser} = { config, pkgs, ... }: {
    imports = [ flake.inputs.hex.homeManagerModules.hex ];
    programs.hex = {
      enable = true;
      # Hex from its flake (overlays/hex), not nixpkgs' unrelated hex viewer.
      package = pkgs.hex;
      autostart = true;
      settings = {
        # Meetings (Labs on Linux): records calls locally, You (mic) and Them (system
        # audio). OpenCode reads them through `hex mcp` (modules/home/opencode).
        "meetings.enabled" = true;
        # Each meeting's Markdown transcript goes into the VimWiki.
        "meetings.output_folder" = "${config.home.homeDirectory}/Documents/vw/work/meetings";
        # Expiry also trashes an unedited exported transcript, so keep meetings for good
        # and expire only their audio.
        "meetings.retention" = "forever";
        "meetings.audio_retention" = "week";
      };
    };

    scripts.hex = {
      directory = ./.;
      extras = [ config.programs.hex.package config.programs.taskwarrior.package ]
        ++ (with pkgs; [ hyprland playerctl socat tmux wl-clipboard wtype ]);
    };
  };

  environment.persistence."/persist/system".users.${config.mainUser}.directories = [
    # Settings, History, logs, and the downloaded speech models.
    ".local/share/hex"
  ];
}
