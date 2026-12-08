{ pkgs, config, ... }:
{
  imports = [ ../password/scripts.nix ];

  scripts.yubikey = {
    directory = ./.;
    extras = with pkgs; [ gnupg usbutils ];
  };

  # Enable smartcard daemon for YubiKey GPG support
  services = {
    pcscd.enable = true;
    udev.packages = [ pkgs.yubikey-personalization ];
  };

  # Enable U2F for PAM authentication
  security.pam = {
    u2f = {
      enable = true;
      settings = {
        cue = true;
        authFile = "/home/${config.mainUser}/.config/Yubico/u2f_keys";
      };
    };
  };

  # GPG support for YubiKey
  programs.gnupg.agent = {
    enable = true;
    pinentryPackage = config.scripts.pinentry.packages.pinentry;
  };

  # Add udev rules for YubiKey
  services.udev.extraRules = ''
    # YubiKey permissions
    SUBSYSTEM=="usb", ATTR{idVendor}=="1050", ATTR{idProduct}=="0407", MODE="0660", GROUP="users"

    # HACK: kill scdaemon when the YubiKey is removed; it keeps its exclusive pcscd
    # lock on the gone card and doesn't see the key when it's plugged back in.
    # Remove when: with this rule removed, `gpg --card-status` works after unplugging and
    # replugging the YubiKey (gnupg 2.4.9 now).
    ACTION=="remove", ENV{ID_VENDOR_ID}=="1050", ENV{ID_MODEL_ID}=="0407", RUN+="${pkgs.gnupg}/bin/gpgconf --kill scdaemon"
  '';
}
