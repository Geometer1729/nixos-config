{ config, lib, pkgs, ... }:
let
  inherit (config.boot.loader.efi) efiSysMountPoint;
  efiDir = "${efiSysMountPoint}/EFI";
  # The bootloader id nixpkgs' install-grub derives (EFI/NixOS-boot here).
  grubEfi = "${efiDir}/NixOS${lib.replaceStrings [ "/" ] [ "-" ] efiSysMountPoint}/grubx64.efi";
  fallbackEfi = "${efiDir}/BOOT/BOOTX64.EFI";
in
{
  boot = {
    #kernel.sysctl = {
    #  "vm.overcommit_memory" = 2;
    #  "vm.overcommit_ratio" = 100;
    #};
    tmp.cleanOnBoot = true;
    loader = {
      efi.canTouchEfiVariables = true;
      timeout = 1;
      grub = {
        enable = true;
        device = "nodev";
        efiSupport = true;
        configurationLimit = 20;
        # Firmware boots EFI/BOOT/BOOTX64.EFI when it has no NVRAM entry, which
        # a BIOS update or CMOS reset can wipe. Keep that path a copy of this
        # GRUB rather than whatever bootloader last put a file there.
        extraInstallCommands = ''
          if ! ${pkgs.diffutils}/bin/cmp -s ${grubEfi} ${fallbackEfi}; then
            ${pkgs.coreutils}/bin/mkdir -p ${efiDir}/BOOT
            ${pkgs.coreutils}/bin/cp ${grubEfi} ${fallbackEfi}.tmp
            ${pkgs.coreutils}/bin/mv ${fallbackEfi}.tmp ${fallbackEfi}
          fi
        '';
      };
    };
  };


  # Boot faster - optimized dhcpcd configuration
  networking = {
    dhcpcd.enable = true;
    dhcpcd.wait = "background"; # Don't block boot waiting for DHCP
    dhcpcd.extraConfig = ''
      # Fast boot optimizations
      timeout 5         # Wait up to 5 seconds for DHCP (more reliable)
      nodelay          # Don't add random delay
      noipv4ll         # Skip IPv4 link-local address assignment

      # Background IPv6 to speed up IPv4
      ipv6rs

      # Reduce discover attempts
      reboot 0
    '';
  };

  # Prevent services from waiting for network
  systemd.services = {
    # HACK: nixpkgs' reload command (`dhcpcd --rebind`) reads nonexistent
    # /etc/dhcpcd.conf before sending SIGHUP; signal the daemon directly to perform
    # the same rebind without the error.
    # Remove when: nixpkgs' nixos/modules/services/networking/dhcpcd.nix ExecReload
    # passes its generated config (or no longer reads /etc/dhcpcd.conf).
    dhcpcd.serviceConfig.ExecReload = lib.mkForce "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
    NetworkManager-wait-online.enable = false;
    systemd-networkd-wait-online.enable = false;
  };

  # Additional boot speed optimizations
  services.journald.settings.Journal = {
    # Reduce journal flush time
    SyncIntervalSec = lib.mkDefault "60";
    RateLimitBurst = 10000;
  };

}
