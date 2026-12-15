# Programs I want this to work for
# vit (not really, needs a stylix module)
{ flake, lib, pkgs, ... }:
{
  # Stylix's own pin is hidden by the tinted-tmux follows in flake.nix.
  warnings =
    let
      lock = lib.importJSON (flake.inputs.stylix + "/flake.lock");
    in
    lib.optional ((lock.nodes.tinted-tmux.locked.rev or null) != "5d2c67f61ea7af36f16865ab6d541cdba41dc257")
      "Stylix's tinted-tmux pin changed: drop the override in flake.nix if it includes tinted-theming/tinted-tmux#32";

  # Disable GNOME stylix target for all HM users - not using GNOME
  home-manager.sharedModules = [
    {
      stylix.targets.gnome.enable = false;
      # HACK: Stylix's GTK target picks adw-gtk3, the light variant, and relies on the
      # GNOME portal/target to advertise prefer-dark, which this setup doesn't run.
      # Remove when: Stylix's GTK target sets adw-gtk3-dark (or prefer-dark) itself for polarity = "dark".
      gtk.theme.name = lib.mkForce "adw-gtk3-dark";
      # HACK: adw-gtk3 6.x hard-codes --accent-bg-color to blue instead of following @accent_bg_color.
      # Upstream: lassekongo83/adw-gtk3#336
      # Remove when: nixpkgs' adw-gtk3 (6.5 now) follows @accent_bg_color for --accent-bg-color.
      stylix.targets.gtk.extraCss = ''
        :root { --accent-bg-color: @accent_bg_color; --accent-fg-color: @accent_fg_color; }
      '';
    }
  ];

  stylix = {
    enable = true;
    image = ./grub/sand.jpg;
    targets.grub.useWallpaper = true;
    targets.gnome.enable = false;
    # Use Stylix's supported Qtct/Kvantum theming even when Plasma is enabled.
    targets.qt.platform = lib.mkForce "qtct";
    opacity.terminal = 0.5;
    polarity = "dark";
    base16Scheme =
      let
        # Colors from vim-j
        black = "#000000";
        gray = "#c0c0c0";
        white = "#d7d4cd";
        jbrown = "#FA3B17";
        jgray = "#4e4e4e";
        jgreen = "#58FF1E";
        jdarkgreen = "#5f875f";
        jpurple = "#bd93f9";
        jorange = "#FF8B00";
        jyellow = "#ffff00";

        # Colors from Claude
        soft_cyan = "#5fafaf"; # Muted cyan
        soft_purple = "#af87d7"; # Gentler purple
        dark_purple = "#6b5b95"; # Darker purple for contrast
        darker_gray = "#1a1a1a"; # Slightly lighter background

        # Previous palette candidates, retained for future theme tweaks:
        # darkred = "#800000";
        # darkgreen = "#008000";
        # darkyellow = "#808000";
        # darkblue = "#000080";
        # darkmagenta = "#800080";
        # darkcyan = "#008080";
        # darkgray = "#808080";
        # red = "#a8361b";
        # green = "#00ff00";
        # yellow = "#ffff00";
        # blue = "#0000ff";
        # magenta = "#ff00ff";
        # cyan = "#00ffff";
        # jred = "#ff0000";
        # jblack = "#121212";
        # soft_green = "#87af87";
        # soft_yellow = "#d7d75f";
        # soft_blue = "#5f87d7";
        # soft_red = "#d75f5f";
      in
      # Note terminal.sexy is kinda okay for testing themes
      {
        name = "Joker";

        base00 = black; # Primary Background
        base01 = darker_gray; # Lighter (than black) background

        base02 = jgray;
        # Selection background

        base03 = dark_purple;
        # Comments
        # Unfocused vim tabs
        # Waybar Clock
        # Waybar focused workspace
        # Needs to be light enough to makeout black text
        # Needs to be distinct from 0D for window focus
        # Needs to be distinct from 07 for workspace focus in waybar

        # Foregrounds
        base04 = jpurple; # Dark foreground # Needs to be readable on 01
        base05 = gray; # Default foreground
        base06 = white; # Light foreground

        base07 = dark_purple;
        # Waybar Temperature
        # ~~Waybar unfocused workspace~~
        # Needs to be distinct from 03
        # Tmux unfocused window names, needs to be readable on 04?

        base08 = jbrown; # Red - organge but it works
        base09 = jorange; # Orange - keep the joker orange
        base0A = jyellow; # Yellow - bring back the bright yellow
        base0B = jgreen; # Green - iconic joker green
        base0C = soft_cyan; # Cyan - keep this one softer

        base0D = soft_purple;
        # Focused window border

        base0E = soft_purple; #Normally purple

        base0F = jdarkgreen;
        # Honestly not sure I've seen this anywhere?
      };
    fonts = {
      serif = {
        package = pkgs.nerd-fonts.hack;
        name = "Hack Nerd Font";
      };
      sansSerif = {
        package = pkgs.nerd-fonts.hack;
        name = "Hack Nerd Font";
      };
      monospace = {
        package = pkgs.nerd-fonts.hack;
        name = "Hack Nerd Font Mono";
      };
      emoji = {
        package = pkgs.nerd-fonts.hack;
        name = "Hack Nerd Font";
      };
    };
    cursor = {
      package = pkgs.bibata-cursors;
      name = "Bibata-Modern-Classic";
      size = 24;
    };
  };
}
